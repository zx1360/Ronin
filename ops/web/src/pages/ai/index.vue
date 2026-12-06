<script setup>
// AI 总览与功能页容器：协调 6 个子标签页、状态/配置读取与活动队列轮询。
// 页面进入或手动刷新时拉取完整诊断（/status + /settings），自动轮询仅取轻量 /progress 并合并。

import { ref, computed, watch, onMounted } from 'vue';
import { useApi } from '../../api.js';
import { state } from '../../store.js';
import { useAction, usePolling } from '../../composables.js';
import OverviewTab from './overview.vue';
import JobsTab from './jobs.vue';
import PersonsTab from './persons.vue';
import SearchTab from './search.vue';
import DuplicatesTab from './duplicates.vue';
import DeletedTab from './deleted.vue';
import { mergeProgress } from './progress.js';

const TABS = [
  { key: 'overview', label: '概览' },
  { key: 'jobs', label: '任务' },
  { key: 'persons', label: '人物' },
  { key: 'search', label: '检索' },
  { key: 'duplicates', label: '去重' },
  { key: 'deleted', label: '已删除' },
];

const api = useApi();
const { busy, run: runBusy } = useAction(api);
const tab = ref('overview');
const status = ref(null);
const runtime = ref(null);
const statusError = ref('');
const settingsError = ref('');
const pollError = ref('');
const loading = ref(false);

const disabled = computed(() => !!status.value && status.value.enabled === false);
const schemaMissing = computed(() => !!status.value && status.value.schema_ready === false);
const capabilities = computed(() => status.value?.capabilities || []);

// 暂停仅阻止待处理队列续轮询，运行中的侧车、批次或自管 Ollama 优先保持轮询。
const active = computed(() => {
  const source = status.value;
  if (!source) return false;
  if (source.sidecars?.some((sidecar) => sidecar.running)) return true;
  if (source.capabilities?.some((cap) => cap?.sidecar?.running === true)) return true;
  if (source.last_run?.running === true) return true;
  if (source.ollama?.owned_server === true) return true;
  if (source.paused === true) return false;
  return Number(source.pending_total) > 0;
});

// 合并到同一轮的刷新请求共享两个标记，模型刷新请求保留到 load 取走。
let diagnostics = true;
let refreshModels = false;
const load = async (signal) => {
  const silent = !diagnostics;
  const refreshFlag = refreshModels;
  diagnostics = false;
  refreshModels = false;
  if (api.signal.aborted || signal?.aborted || (silent && disabled.value)) return;
  if (!silent) loading.value = true;

  const [statusResult, settingsResult] = await Promise.allSettled([
    api.get(silent ? '/API/ai/progress' : `/API/ai/status${refreshFlag ? '?refresh=true' : ''}`, { signal }),
    ...(!silent ? [api.get('/API/ai/settings', { signal })] : []),
  ]);
  if (api.signal.aborted || signal?.aborted) return;

  if (statusResult.status === 'fulfilled') {
    status.value = silent ? mergeProgress(status.value, statusResult.value) : statusResult.value;
    pollError.value = '';
    statusError.value = '';
  } else {
    const reason = statusResult.reason;
    const message = reason?.message || '状态接口不可用';
    // 静默轮询收到 HTTP 503 时升级为 statusError，显示状态接口不可用。
    if (reason?.status === 503 || !silent) statusError.value = message;
    else pollError.value = message;
  }

  if (settingsResult?.status === 'fulfilled') {
    runtime.value = settingsResult.value || null;
    settingsError.value = '';
  } else if (settingsResult?.status === 'rejected') {
    settingsError.value = settingsResult.reason.message;
  }
  loading.value = false;
};

const poller = usePolling(load, {
  interval: () => state.settings.ai_refresh_seconds || 3,
  enabled: () => !disabled.value && active.value,
});

const refresh = (models = false) => {
  diagnostics = true;
  refreshModels ||= models;
  return poller.trigger();
};
const reload = () => refresh(true);

// 首屏并行先拉轻量 /progress 尽快渲染计数，待慢诊断 /status 返回后再整体替换。
onMounted(async () => {
  const initialProgress = api.get('/API/ai/progress').then((progress) => {
    if (!api.signal.aborted && !status.value) status.value = mergeProgress(null, progress);
  });
  await Promise.allSettled([initialProgress, poller.trigger()]);
});

watch(active, (value) => {
  if (value && !disabled.value) poller.trigger();
});
// 队列从非空排空到 0 时补拉一次完整诊断，刷新缺失统计与侧车状态。
watch(() => status.value?.pending_total, (next, previous) => {
  if (next === 0 && previous > 0 && !disabled.value) refresh();
});

const run = (action, errorPrefix) => runBusy(async () => {
  const result = await action();
  await refresh();
  return result;
}, errorPrefix);
</script>

<template>
  <div>
    <p class="small muted" v-if="loading">刷新中…</p>

    <div class="tabs">
      <button
        v-for="item in TABS"
        :key="item.key"
        :class="{ active: tab === item.key }"
        @click="tab = item.key"
      >{{ item.label }}</button>
    </div>

    <OverviewTab
      v-if="tab === 'overview'"
      :status="status"
      :capabilities="capabilities"
      :runtime="runtime"
      :error="statusError || settingsError"
      :busy="busy"
      :ai-disabled="disabled"
      :schema-missing="schemaMissing"
      :poll-error="pollError"
      :run="run"
      :refresh="reload"
    />
    <JobsTab
      v-else-if="tab === 'jobs'"
      :capabilities="capabilities"
      :ai-disabled="disabled"
      :active="active"
      @refresh="refresh()"
    />
    <PersonsTab v-else-if="tab === 'persons'" :ai-disabled="disabled" />
    <SearchTab v-else-if="tab === 'search'" :ai-disabled="disabled" />
    <DuplicatesTab v-else-if="tab === 'duplicates'" :ai-disabled="disabled" />
    <DeletedTab v-else :ai-disabled="disabled" />
  </div>
</template>
