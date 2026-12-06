<script setup>
// AI 任务队列页：按能力与状态分页筛选任务、批量重试失败项，并在队列活动时后台轮询。

import { ref, computed, watch, onMounted } from 'vue';
import { useApi } from '../../api.js';
import { state, toast } from '../../store.js';
import Card from '../../components/Card.vue';
import Placeholder from '../../components/Placeholder.vue';
import { useAction, usePolling } from '../../composables.js';
import { formatTime } from '../../utils.js';
import { capabilityLabel, num } from './shared.js';

const JOB_STATUS_TEXT = {
  pending: '待处理',
  running: '执行中',
  done: '已完成',
  failed: '失败',
};

const jobStatusText = (status) => JOB_STATUS_TEXT[status] || status || '未知';

function jobStatusKind(status) {
  if (status === 'running') return 'info';
  if (status === 'done') return 'success';
  if (status === 'failed') return 'error';
  return '';
}

const STATUS_OPTIONS = [
  { value: '', label: '全部' },
  ...Object.entries(JOB_STATUS_TEXT).map(([value, label]) => ({ value, label })),
];
const PAGE_SIZES = [50, 100, 200];
const DEFAULT_PAGE_SIZE = 50;

const props = defineProps({
  capabilities: { type: Array, default: () => [] },
  aiDisabled: { type: Boolean, default: false },
  active: { type: Boolean, default: false },
});
const emit = defineEmits(['refresh']);

const api = useApi();
const { busy: retrying, run: runRetry } = useAction(api);
const jobs = ref([]);
const total = ref(0);
const capability = ref('');
const status = ref('');
const error = ref('');
const loading = ref(false);
const page = ref(1);
const pageSize = ref(DEFAULT_PAGE_SIZE);
// clamping 防止轮询期间总页数缩小触发末页回退递归死循环；
// foreground 区分手动刷新/翻页（显示“加载中”）与后台静默轮询。
let clamping = false;
let foreground = true;

const lastPage = computed(() => {
  const size = num(pageSize.value) || DEFAULT_PAGE_SIZE;
  return Math.max(1, Math.ceil(num(total.value) / size));
});

const rangeText = computed(() => {
  const count = num(total.value);
  return count <= 0 ? '共 0 条' : `共 ${count} 条 · 第 ${page.value}/${lastPage.value} 页`;
});

const load = async (signal) => {
  const show = foreground;
  foreground = false;
  if (show) loading.value = true;
  const size = num(pageSize.value) || DEFAULT_PAGE_SIZE;
  const offset = Math.max(0, page.value - 1) * size;
  const params = new URLSearchParams({ limit: size, offset });
  if (capability.value) params.set('capability', capability.value);
  if (status.value) params.set('status', status.value);
  try {
    const data = await api.get('/API/ai/jobs?' + params, { signal });
    jobs.value = Array.isArray(data?.jobs) ? data.jobs : [];
    total.value = num(data?.total);
    error.value = '';
    // 队列被消费导致总页数缩小时，若当前页越界为空则回退到新末页并单次重拉。
    if (!clamping && !jobs.value.length && page.value > lastPage.value) {
      clamping = true;
      try {
        page.value = lastPage.value;
        await load(signal);
      } finally {
        clamping = false;
      }
    }
  } catch (err) {
    if (api.signal.aborted || signal.aborted) return;
    error.value = err.message;
  } finally {
    if (show) loading.value = false;
  }
};

const poller = usePolling(load, {
  interval: () => state.settings.ai_refresh_seconds || 3,
  enabled: () => props.active && !props.aiDisabled,
});

const reload = () => {
  foreground = true;
  return poller.trigger();
};

onMounted(() => reload());
watch(() => props.active, (next, prev) => {
  if (next && !prev) poller.trigger();
});

const capabilityOptions = computed(() => (props.capabilities || []).map((cap) => ({
  value: cap?.capability || '',
  label: cap?.label || cap?.capability || '',
})));

const rows = computed(() => jobs.value.map((job) => ({
  id: String(job.id),
  capabilityLabel: capabilityLabel(props.capabilities, job.capability),
  statusText: jobStatusText(job.status),
  statusKind: jobStatusKind(job.status),
  mediaId: job.media_id || '',
  mediaShort: String(job.media_id || '').slice(0, 8),
  attempts: num(job.attempts),
  inputSig: job.input_sig || '',
  lastError: job.last_error || '',
  created: formatTime(job.created_at, false),
  updated: formatTime(job.updated_at, false),
})));

const gotoPage = (target) => {
  const next = Math.min(Math.max(1, num(target)), lastPage.value);
  if (next === page.value) return;
  page.value = next;
  reload();
};

const resetAndReload = () => {
  page.value = 1;
  reload();
};

const retryFailed = () => runRetry(async () => {
  const data = await api.post('/API/ai/retry', capability.value ? { capability: capability.value } : {});
  toast(`已重新排队 ${num(data?.retried)} 条失败任务`, 'success');
  await reload();
  emit('refresh');
}, '重试失败');
</script>

<template>
  <div>
    <Card title="任务队列">
      <template #actions>
        <span class="small muted" v-if="loading">加载中…</span>
        <button class="ghost sm" :disabled="retrying" @click="retryFailed()">
          重试失败{{ capability ? '（当前能力）' : '（全部能力）' }}
        </button>
        <button class="ghost sm" :disabled="loading" @click="reload()">刷新</button>
      </template>

      <div class="small warning" v-if="aiDisabled">
        AI 处理层已通过 AI_ENABLED=false 关闭，队列不会有新进展。
      </div>

      <div class="toolbar">
        <label class="field" style="min-width: 200px">
          能力
          <select v-model="capability" @change="resetAndReload()">
            <option value="">全部</option>
            <option v-for="item in capabilityOptions" :key="item.value" :value="item.value">{{ item.label }}</option>
          </select>
        </label>
        <label class="field" style="min-width: 160px">
          状态
          <select v-model="status" @change="resetAndReload()">
            <option v-for="item in STATUS_OPTIONS" :key="item.value" :value="item.value">{{ item.label }}</option>
          </select>
        </label>
        <label class="field" style="min-width: 110px">
          每页
          <select v-model.number="pageSize" @change="resetAndReload()">
            <option v-for="size in PAGE_SIZES" :key="size" :value="size">{{ size }} 条</option>
          </select>
        </label>
        <span class="grow"></span>
        <span class="small muted" style="padding-bottom: 8px">{{ rangeText }}</span>
      </div>

      <Placeholder v-if="error" :error="'获取 /API/ai/jobs 失败: ' + error" />
      <Placeholder v-else-if="!rows.length" text="没有符合条件的任务" />
      <template v-else>
        <table class="data sticky">
          <thead>
            <tr>
              <th>能力</th><th>状态</th><th>媒体</th><th>尝试</th><th>输入指纹</th><th>入队</th><th>最近更新</th><th>最近错误</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="row in rows" :key="row.id">
              <td>{{ row.capabilityLabel }}</td>
              <td><span class="badge" :class="row.statusKind">{{ row.statusText }}</span></td>
              <td class="mono" :title="row.mediaId">{{ row.mediaShort }}</td>
              <td>{{ row.attempts }}</td>
              <td class="mono">{{ row.inputSig || '—' }}</td>
              <td class="small">{{ row.created }}</td>
              <td class="small">{{ row.updated }}</td>
              <td class="small warning">{{ row.lastError }}</td>
            </tr>
          </tbody>
        </table>

        <div class="pager">
          <button class="ghost sm" :disabled="loading || page <= 1" @click="gotoPage(1)">首页</button>
          <button class="ghost sm" :disabled="loading || page <= 1" @click="gotoPage(page - 1)">上一页</button>
          <span class="small muted">{{ rangeText }} · 每页 {{ pageSize }} 条 · 本页 {{ rows.length }} 条</span>
          <button class="ghost sm" :disabled="loading || page >= lastPage" @click="gotoPage(page + 1)">下一页</button>
          <button class="ghost sm" :disabled="loading || page >= lastPage" @click="gotoPage(lastPage)">末页</button>
        </div>
      </template>
    </Card>
  </div>
</template>
