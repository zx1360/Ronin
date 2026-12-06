<script setup>
// AI 概览页：展示队列与批次进度、各能力启停/补处理/重生成、运行时诊断及 VLM 模型切换。

import { ref, computed } from 'vue';
import { useApi } from '../../api.js';
import { toast, confirmAction } from '../../store.js';
import Card from '../../components/Card.vue';
import Placeholder from '../../components/Placeholder.vue';
import OverviewFailures from './overview-failures.vue';
import OverviewSettings from './overview-settings.vue';
import { formatBytes, progressPercent } from '../../utils.js';
import { capabilityLabel, num } from './shared.js';

function doneCount(done, total) {
  const all = num(total);
  const value = num(done);
  return all > 0 ? Math.min(value, all) : value;
}

const props = defineProps({
  status: { type: Object, default: null },
  capabilities: { type: Array, default: () => [] },
  runtime: { type: Object, default: null },
  error: { type: String, default: '' },
  busy: { type: Boolean, default: false },
  aiDisabled: { type: Boolean, default: false },
  schemaMissing: { type: Boolean, default: false },
  pollError: { type: String, default: '' },
  run: { type: Function, required: true },
  refresh: { type: Function, required: true },
});

const api = useApi();
const failureCap = ref('');

const header = computed(() => {
  const s = props.status || {};
  const enabled = s.enabled === true;
  const started = s.started === true;
  return {
    paused: s.paused === true,
    pending: num(s.pending_total),
    failed: num(s.failed_total),
    stateText: enabled ? (started ? 'AI 处理层运行中' : '已启用但未启动') : '已通过 AI_ENABLED=false 关闭',
    stateKind: enabled && started ? 'success' : 'error',
  };
});

const cards = computed(() => {
  const total = num(props.status?.media_total);
  return (props.capabilities || []).map((source) => {
    const cap = source || {};
    const sidecar = cap.sidecar || null;
    const done = doneCount(cap.done, total);
    return {
      name: cap.capability || '',
      label: cap.label || cap.capability || '',
      description: cap.description || '',
      tier: cap.input_tier || '',
      tierNote: cap.tier_note || '',
      executor: cap.executor || '',
      inputSig: cap.input_sig || '',
      ready: cap.ready === true,
      reason: cap.reason || '',
      stale: num(cap.stale_media),
      done,
      pending: num(cap.pending),
      missing: num(cap.missing_media),
      failed: num(cap.failed),
      total,
      percent: progressPercent(done, total),
      hasSidecar: !!sidecar,
      running: sidecar?.running === true,
      pid: sidecar ? num(sidecar.pid) : 0,
      idleSeconds: sidecar ? num(sidecar.idle_seconds) : 0,
      idleTimeout: sidecar ? num(sidecar.idle_timeout_seconds) : 0,
      probeError: sidecar?.probe_error || '',
      missingModels: Array.isArray(sidecar?.missing_models) ? sidecar.missing_models : [],
      isVlm: cap.capability === 'vlm',
      manual: cap.manual === true,
    };
  });
});

const lastRun = computed(() => {
  const s = props.status?.last_run;
  if (!s) return null;
  const total = num(s.total);
  const processed = num(s.processed);
  return {
    label: capabilityLabel(props.capabilities, s.capability) || s.capability || '',
    running: s.running === true,
    processed,
    failed: num(s.failed),
    total,
    percent: progressPercent(processed, total),
  };
});

const index = computed(() => {
  const s = props.status?.index || {};
  return {
    model: s.model || '',
    vectors: num(s.vectors),
    loaded: s.loaded === true,
    memory: formatBytes(s.memory_estimate_bytes),
  };
});

const cluster = computed(() => {
  const s = props.status?.cluster || {};
  const threshold = num(s.threshold);
  return {
    persons: num(s.persons),
    threshold: threshold > 0 ? threshold.toFixed(2) : '—',
    minGroupFaces: num(s.min_group_faces),
    centroidsLoaded: s.centroids_loaded === true,
  };
});

const ollama = computed(() => {
  const s = props.status?.ollama || {};
  return {
    url: s.url || '',
    model: s.model || '',
    activeModel: s.active_model || '',
    lastSwitch: s.last_switch || '',
    numCtx: num(s.num_ctx),
    reachable: s.reachable === true,
    modelReady: s.model_ready === true,
    error: s.error || '',
    owned: s.owned_server === true,
    pid: num(s.pid),
    idleSeconds: num(s.idle_seconds),
    modelRoot: s.model_root || '',
    modelCount: Array.isArray(s.models) ? s.models.length : 0,
  };
});

const workerText = computed(() => {
  const s = props.status;
  if (!s) return '';
  return `推理设备 ${s.device || '—'} · 批大小 ${num(s.batch_size)} · 批次超时 ${num(s.job_timeout_seconds)}s · 重试上限 ${num(s.max_attempts)}`;
});

const vlmCandidates = computed(() => {
  const cap = (props.capabilities || []).find((item) => item?.capability === 'vlm');
  return (Array.isArray(cap?.executor_candidates) ? cap.executor_candidates : []).map((item) => ({
    model: item.model || '',
    installed: item.installed === true,
    vision: item.vision === true,
    current: item.is_current === true,
  }));
});

const autoCapabilities = computed(() => (
  Array.isArray(props.runtime?.auto_capabilities) ? props.runtime.auto_capabilities.map(String) : []
));
const capabilityOptions = computed(() => (props.capabilities || [])
  .filter((cap) => !cap?.manual)
  .map((cap) => ({ name: cap?.capability || '', label: cap?.label || cap?.capability || '' })));
const configPath = computed(() => props.runtime?.config_path || props.status?.config_path || '');
const inAuto = (name) => autoCapabilities.value.includes(name);

const retryFailed = (card) => props.run(async () => {
  const data = await api.post('/API/ai/retry', { capability: card.name });
  toast(`已重试 ${num(data?.retried)} 条失败任务`, 'success');
});

const enqueueMissing = async (card) => {
  if (card.isVlm) {
    const ok = await confirmAction(
      `将把全库尚无 VLM 标注的 ${card.missing} 张图片加入队列。\n`
      + 'VLM 单张耗时以秒计，全库补处理可能需要数小时至数天，建议先用小批量试用。',
      { title: '确认全库 VLM 标注', danger: false },
    );
    if (!ok) return;
  }
  await props.run(async () => {
    const data = await api.post('/API/ai/enqueue', { capabilities: [card.name], scope: 'missing' });
    toast(`已提交 ${num(data?.enqueued?.[card.name])} 条待处理任务`, 'success');
  });
};

// face 重生成保留已命名人物，全量重生成与向量索引重建均允许请求等待 30 分钟。
const regenerate = async (card) => {
  const faces = card.name === 'face';
  const ok = await confirmAction(
    faces
      ? '将重新检测全库人脸，逐文件更新检测结果，并保留可匹配人脸的归组和人物命名。'
      : `将先清空「${card.label}」的 ${card.done} 条既有结果，再把全部媒体重新排队。\n清空期间这项能力的检索和筛选可能暂时为空。`,
    { title: '确认全量重生成', danger: true },
  );
  if (!ok) return;
  await props.run(async () => {
    const data = await api.post('/API/ai/regenerate', { capability: card.name }, { timeoutMs: 1800000 });
    toast(`已重新排队 ${num(data?.enqueued)} 条`, 'success');
  });
};

const toggleProcess = (card) => props.run(async () => {
  const action = card.running ? 'stop' : 'start';
  await api.post(`/API/ai/process/${encodeURIComponent(card.name)}/${action}`, {}, { timeoutMs: 180000 });
  toast(card.running ? '已释放模型进程' : '模型已就绪', 'success');
});

// /process/vlm/start 与 /process/vlm/stop 管理 VLM 模型的加载和卸载。
const startVlm = () => props.run(async () => {
  await api.post('/API/ai/process/vlm/start', {}, { timeoutMs: 180000 });
  toast('VLM 模型已就绪', 'success');
});

const unloadVlm = () => props.run(async () => {
  await api.post('/API/ai/process/vlm/stop', {}, { timeoutMs: 60000 });
  toast('已请求卸载 VLM 模型', 'success');
});

const togglePause = async () => {
  const paused = !!props.status?.paused;
  if (!paused) {
    const ok = await confirmAction(
      '中断当前批次并暂停认领新任务？\n已完成的产物会保留，未完成的任务留在队列里，随时可以「继续处理」。',
      { title: '确认暂停处理', danger: false },
    );
    if (!ok) return;
  }
  await props.run(async () => {
    if (paused) {
      await api.post('/API/ai/resume');
      toast('已继续处理', 'success');
      return;
    }
    // /API/ai/cancel 同时中断当前批次并暂停认领新任务。
    const data = await api.post('/API/ai/cancel');
    toast(data?.cancelled ? '已中断当前批次并暂停认领' : '处理队列已暂停', 'success');
  });
};

const rebuildIndex = () => props.run(async () => {
  const data = await api.post('/API/ai/index/rebuild', {}, { timeoutMs: 1800000 });
  toast(`向量索引已重建，共 ${num(data?.vectors)} 条`, 'success');
});

const switchVlmModel = (candidate) => {
  if (!candidate.installed || candidate.current) return;
  return props.run(async () => {
    await api.put('/API/ai/settings', { vlm_model: candidate.model });
    toast(`已切换 VLM 标注模型: ${candidate.model}`, 'success');
  });
};

const toggleAuto = (name) => {
  const next = autoCapabilities.value.includes(name)
    ? autoCapabilities.value.filter((item) => item !== name)
    : [...autoCapabilities.value, name];
  return props.run(async () => {
    await api.put('/API/ai/settings', { auto_capabilities: next });
    toast('自动处理能力已更新', 'success');
  });
};
</script>

<template>
  <div>
    <div class="row between">
      <div class="row" v-if="status">
        <span class="badge" :class="header.stateKind">{{ header.stateText }}</span>
        <span class="badge" :class="header.pending > 0 ? 'info' : ''">待处理 {{ header.pending }}</span>
        <span class="badge" :class="header.failed > 0 ? 'error' : ''">失败 {{ header.failed }}</span>
        <span class="badge warning" v-if="header.paused">已暂停</span>
      </div>
      <div class="row">
        <button class="ghost sm" v-if="status && !aiDisabled" :disabled="busy" @click="togglePause()">
          {{ header.paused ? '继续处理' : '暂停处理' }}
        </button>
        <button class="ghost sm" v-if="!aiDisabled" :disabled="busy" @click="refresh()">刷新</button>
      </div>
    </div>

    <div class="small muted" style="margin: 6px 0" v-if="pollError">状态刷新失败：{{ pollError }}</div>
    <Placeholder v-if="error" :error="error" />

    <Placeholder
      v-if="aiDisabled"
      text="AI 处理层已通过 AI_ENABLED=false 关闭：不会处理任何任务，页面也不做轮询。启用请修改服务端 .env 后重启 Monarch。"
    />
    <Placeholder
      v-else-if="schemaMissing"
      error="AI 数据表尚未初始化，请检查服务启动日志后重启 Monarch。"
    />
    <Placeholder v-else-if="!status && !error" text="正在获取 /API/ai/status…" />
    <template v-else-if="status">
      <Card title="当前批次" v-if="lastRun">
        <div class="row between">
          <div class="row">
            <strong>{{ lastRun.label }}</strong>
            <span class="badge" :class="lastRun.running ? 'info' : ''">{{ lastRun.running ? '执行中' : '已结束' }}</span>
            <span class="small muted">本批 {{ lastRun.processed }} / {{ lastRun.total }} · 失败 {{ lastRun.failed }}</span>
          </div>
        </div>
        <div class="progress mt-sm"><div :style="{ width: lastRun.percent + '%' }"></div></div>
      </Card>

      <div class="row between mb-sm">
        <h2 class="section-title" style="margin: 0">处理能力</h2>
        <span class="small muted">
          同一张图按能力分档取源：轻量能力用 256 预览档，人脸/文字/描述用长边 1024 的 AI 派生档（缺失时按需生成并缓存）。
        </span>
      </div>

      <Card v-for="card in cards" :key="card.name" :title="card.label">
        <template #actions>
          <span class="badge" :class="card.ready ? 'success' : 'error'">{{ card.ready ? '就绪' : '未就绪' }}</span>
          <span v-if="card.tier" class="badge primary" :title="card.tierNote">{{ card.tier }}</span>
          <span v-if="card.stale > 0" class="badge warning" title="输入档位或执行者已变更，可按需手动重生成">
            待重排 {{ card.stale }}
          </span>
          <span v-if="card.running" class="badge info">进程运行中 PID {{ card.pid }}</span>
        </template>

        <div class="col">
          <div class="small muted">{{ card.description }}</div>
          <div class="small">
            执行者 <span class="mono">{{ card.executor }}</span>
            <span class="muted" v-if="card.inputSig"> · 指纹 <span class="mono">{{ card.inputSig }}</span></span>
          </div>
          <div class="small warning" v-if="!card.ready && card.reason">{{ card.reason }}</div>
          <div class="small warning" v-if="card.probeError">侧车探测失败：{{ card.probeError }}</div>
          <div class="small warning" v-if="card.missingModels.length">
            缺少模型：{{ card.missingModels.join('、') }}（运行 backend/tools/ai/install.ps1）
          </div>

          <div v-if="!card.manual" class="progress"><div :style="{ width: card.percent + '%' }"></div></div>
          <div class="small muted">
            已处理 {{ card.done }}<span v-if="!card.manual"> / {{ card.total }} · 尚无产物 {{ card.missing }}</span>
            · 排队 {{ card.pending }} · 失败 {{ card.failed }}
            <span v-if="card.idleSeconds > 0"> · 空闲 {{ card.idleSeconds }}s（{{ card.idleTimeout }}s 后自动退出）</span>
          </div>

          <div class="row">
            <button class="ghost sm" v-if="card.hasSidecar" :disabled="busy" @click="toggleProcess(card)">
              {{ card.running ? '释放模型' : '启动模型' }}
            </button>
            <button class="ghost sm" v-if="card.isVlm" :disabled="busy" @click="startVlm()">启动模型</button>
            <button class="ghost sm" v-if="card.isVlm" :disabled="busy" @click="unloadVlm()">卸载 VLM 模型</button>
            <button class="ghost sm" v-if="!card.manual" :disabled="busy || card.missing === 0" @click="enqueueMissing(card)">
              补处理 {{ card.missing }}
            </button>
            <button class="ghost sm" :disabled="busy || card.failed === 0" @click="retryFailed(card)">
              重试失败项 {{ card.failed }}
            </button>
            <button
              class="ghost sm"
              :disabled="busy || (failureCap !== card.name && card.failed === 0)"
              @click="failureCap = failureCap === card.name ? '' : card.name"
            >{{ failureCap === card.name ? '收起失败项' : '查看失败项 ' + card.failed }}</button>
            <button class="danger sm" :disabled="busy" @click="regenerate(card)">全量重生成</button>
          </div>

          <OverviewFailures
            v-if="failureCap === card.name"
            :key="card.name"
            :capability="card.name"
            :label="card.label"
            :busy="busy"
            :run="run"
            @close="failureCap = ''"
          />
        </div>
      </Card>

      <Card title="运行时">
        <template #actions>
          <button class="ghost sm" :disabled="busy" @click="rebuildIndex()">重建向量索引</button>
        </template>
        <table class="data">
          <tbody>
            <tr><th style="width: 160px">向量模型</th><td class="mono">{{ index.model || '—' }}</td></tr>
            <tr>
              <th>向量索引</th>
              <td>
                {{ index.vectors }} 条
                <span class="muted">{{ index.loaded ? `（已载入内存，约 ${index.memory}）` : '（尚未载入）' }}</span>
              </td>
            </tr>
            <tr>
              <th>人物分组</th>
              <td>
                {{ cluster.persons }} 组（阈值 {{ cluster.threshold }}，至少 {{ cluster.minGroupFaces }} 张成组）
                <span class="muted">{{ cluster.centroidsLoaded ? '· 质心已载入' : '· 质心未载入' }}</span>
              </td>
            </tr>
            <tr>
              <th>Ollama</th>
              <td>
                <span v-if="!ollama.reachable" class="warning">
                  不可达（{{ ollama.url || '未配置' }}）{{ ollama.error ? '：' + ollama.error : '' }}
                </span>
                <span v-else>
                  <span class="mono">{{ ollama.model || '—' }}</span>
                  {{ ollama.modelReady ? '已安装' : '未安装' }}
                  · 上下文 {{ ollama.numCtx }}
                  · 已装模型 {{ ollama.modelCount }} 个
                  <span v-if="ollama.owned"> · 自拉服务 PID {{ ollama.pid }}（空闲 {{ ollama.idleSeconds }}s）</span>
                </span>
              </td>
            </tr>
            <tr><th>Ollama 模型目录</th><td class="mono small">{{ ollama.modelRoot || '—' }}</td></tr>
            <tr><th>执行参数</th><td class="small">{{ workerText }}</td></tr>
            <tr><th>配置文件</th><td class="mono">{{ configPath || '（未启用）' }}</td></tr>
          </tbody>
        </table>

        <div class="col mt-md">
          <div class="row">
            <span class="small">VLM 标注模型</span>
            <span class="small muted">{{ ollama.activeModel ? '正在推理：' + ollama.activeModel : '当前空闲' }}</span>
          </div>
          <div class="small warning" v-if="ollama.lastSwitch">最近模型切换：{{ ollama.lastSwitch }}</div>
          <div class="small warning" v-if="!ollama.reachable">
            本机 Ollama 未运行（或没有已安装模型）：模型清单此刻是空的，点上面的「启动模型」由服务端
            按需拉起（模型目录 {{ ollama.modelRoot || '默认' }}）。
          </div>
          <div class="small muted" v-if="!vlmCandidates.length">当前没有可用模型，因此没有可选清单</div>
          <div class="row" v-else>
            <button
              v-for="candidate in vlmCandidates"
              :key="candidate.model"
              class="sm"
              :class="candidate.current ? 'primary' : 'ghost'"
              :disabled="busy || candidate.current || !candidate.installed"
              :title="candidate.model"
              @click="switchVlmModel(candidate)"
            >{{ candidate.model }}{{ !candidate.installed ? '（未安装）' : candidate.vision ? '' : '（非视觉模型）' }}</button>
          </div>
          <div class="small muted">
            候选实时来自本机 Ollama 的已安装模型（ollama pull/rm 后刷新即可，无需改配置）；
            切换模型后已有结果保持原样，需要更新时请手动重新生成。标注必须有视觉能力，只有对话模型时请勿切到它。
          </div>

          <div class="row">
            <span class="small">入库自动处理</span>
            <button
              v-for="option in capabilityOptions"
              :key="option.name"
              class="sm"
              :class="inAuto(option.name) ? 'primary' : 'ghost'"
              :disabled="busy"
              @click="toggleAuto(option.name)"
            >{{ option.label }}</button>
          </div>
          <div class="small muted">选中的能力会在媒体入库后自动排队；未选中的需要手动提交。VLM 标注耗时长，默认不自动执行。</div>
        </div>
      </Card>

      <OverviewSettings :runtime="runtime" @saved="refresh()" />
    </template>
  </div>
</template>
