<script setup>
// 任务与日志子视图（作为 /tasks「任务与日志」Tab 子视图使用）：聚合媒体库与漫画任务、日志流过滤与取消/中断控制。

import { ref, computed, onMounted, onUnmounted, nextTick } from 'vue';
import { useApi } from '../api.js';
import { state, toast, confirmAction, navigate, routeQuery } from '../store.js';
import Card from '../components/Card.vue';
import Placeholder from '../components/Placeholder.vue';
import { useAction, useLatest, usePolling } from '../composables.js';
import {
  fetchTasks,
  taskDisplayStatusKind,
  taskDisplayStatusText,
  taskPath,
  taskSources,
  taskSummary,
} from '../tasks.js';
import { formatClock, formatTime, taskActive } from '../utils.js';

const api = useApi();
const { busy: stopping, run: runStop } = useAction(api);
const detailReq = useLatest();
const tasks = ref([]);
const routeTask = () => routeQuery().get('task') || '';
const selectedKey = ref(routeTask());
const detail = ref(null);
const keyword = ref('');
const autoScroll = ref(true);
const listError = ref('');
const detailError = ref('');
const viewRef = ref(null);
const outputRef = ref(null);

const selected = computed(() => tasks.value.find((item) => item.key === selectedKey.value) || null);
const summary = computed(() => taskSummary(detail.value));

// 并发拉取各任务源：单个来源失败时保留该来源上次快照并上报错误，避免冲掉另一来源列表。
const collect = async (signal) => {
  const sources = Object.keys(taskSources);
  const results = await Promise.allSettled(sources.map((source) => fetchTasks(api, source, signal)));
  if (signal.aborted) return;

  const errors = [];
  tasks.value = results.flatMap((result, index) => {
    const source = sources[index];
    if (result.status === 'fulfilled') {
      return result.value.map((task) => ({ ...task, source, key: `${source}:${task.id}` }));
    }
    errors.push(`${taskSources[source].label}: ${result.reason.message}`);
    return tasks.value.filter((task) => task.source === source);
  }).sort((a, b) => Date.parse(b.started_at) - Date.parse(a.started_at));
  listError.value = errors.join('；');
  if (!selectedKey.value && tasks.value.length) {
    setSelection(tasks.value[0].key);
    history.replaceState(null, '', '#/tasks?task=' + encodeURIComponent(selectedKey.value));
  }
};

const loadDetail = async () => {
  const task = selected.value;
  detailError.value = '';
  if (!task) {
    detail.value = null;
    return;
  }
  const { signal } = detailReq.next();
  try {
    const data = await api.get(taskPath(task.source, task.id), { signal });
    if (signal.aborted) return;
    detail.value = data?.data || null;
  } catch (err) {
    if (api.signal.aborted || signal.aborted) return;
    detailError.value = err.message;
  }
  if (autoScroll.value) {
    await nextTick();
    if (viewRef.value) viewRef.value.scrollTop = viewRef.value.scrollHeight;
  }
};

const runningSelected = computed(() => taskActive(selected.value?.status));
const activeCount = computed(() => tasks.value.filter((item) => taskActive(item.status)).length);
const { trigger: refresh } = usePolling(async (signal) => {
  await collect(signal);
  if (!signal.aborted) await loadDetail();
}, { interval: () => 2, enabled: () => activeCount.value > 0 });

const setSelection = (key) => {
  detailReq.cancel();
  selectedKey.value = key;
  detail.value = null;
  detailError.value = '';
};
const syncSelection = () => {
  const key = routeTask();
  if (key !== selectedKey.value) {
    setSelection(key);
    refresh();
  }
};
onMounted(() => { refresh(); window.addEventListener('hashchange', syncSelection); });
onUnmounted(() => window.removeEventListener('hashchange', syncSelection));

const selectTask = async (key) => {
  setSelection(key);
  navigate('/tasks?task=' + encodeURIComponent(key));
  await refresh();
  await nextTick();
  if (key !== selectedKey.value) return;
  outputRef.value?.scrollIntoView({
    behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth',
    block: 'nearest',
  });
};

const stop = async () => {
  const task = selected.value;
  if (!task || !await confirmAction(`取消或中断「${task.name}」？`, { danger: true })) return;
  await runStop(async () => {
    await api.post(`${taskPath(task.source, task.id)}/stop`);
    await refresh();
    toast('已发送取消或中断请求', 'success');
  });
};

const lines = computed(() => {
  const logs = detail.value?.logs || [];
  const limit = state.settings.log_line_limit || 800;
  const sliced = logs.length > limit ? logs.slice(logs.length - limit) : logs;
  const word = keyword.value.trim().toLowerCase();
  if (!word) return sliced;
  return sliced.filter((item) => (item.text || '').toLowerCase().includes(word));
});

const commandText = computed(() => selected.value?.command || '—');
const rawLineCount = computed(() => (detail.value?.logs || []).length);

const copyAll = async () => {
  const text = lines.value
    .map((item) => `[${formatClock(item.time)}][${item.stream}] ${item.text}`)
    .join('\n');
  try {
    await navigator.clipboard.writeText(text);
    toast('日志已复制到剪贴板', 'success');
  } catch (err) {
    if (api.signal.aborted) return;
    toast(`复制失败: ${err.message}`, 'error');
  }
};
</script>

<template>
  <div>
    <Card title="媒体与漫画任务">
      <template #actions>
        <span class="muted small">{{ activeCount ? activeCount + ' 项正在运行或排队' : '当前没有活动任务' }}</span>
        <button class="ghost sm" @click="refresh()">刷新任务</button>
      </template>
      <p class="small muted">任务与日志在服务重启后清空；媒体和漫画库中的数据会保留。AI 的持久处理队列在「AI 与检索」管理。</p>
      <Placeholder v-if="listError" :error="listError" />
      <div v-if="!tasks.length && !listError" class="placeholder">
        <p>还没有任务。可以导入媒体，或选择漫画开始下载。</p>
        <div class="row" style="justify-content: center">
          <button @click="navigate('/tasks?tab=gallery')">媒体库维护</button>
          <button class="ghost" @click="navigate('/comix')">漫画管理</button>
        </div>
      </div>
      <div class="task-list" v-if="tasks.length">
        <table class="data">
          <thead><tr><th>来源</th><th>任务</th><th>状态</th><th>提交时间</th><th></th></tr></thead>
          <tbody>
            <tr v-for="task in tasks" :key="task.key" :class="{ 'selected-row': selectedKey === task.key }">
              <td>{{ taskSources[task.source].label }}</td>
              <td>{{ task.name }}</td>
              <td><span class="badge" :class="taskDisplayStatusKind(task)">{{ taskDisplayStatusText(task) }}</span></td>
              <td>{{ formatTime(task.started_at) }}</td>
              <td><button class="ghost sm" @click="selectTask(task.key)">查看结果与日志</button></td>
            </tr>
          </tbody>
        </table>
      </div>
    </Card>
    <div v-if="selected" class="task-output" ref="outputRef">
      <Card :title="selected.name">
        <template #actions>
          <span class="badge" :class="taskDisplayStatusKind(detail || selected)">{{ taskDisplayStatusText(detail || selected) }}</span>
          <button class="ghost sm" :disabled="!lines.length" @click="copyAll()">复制</button>
          <button class="danger sm" v-if="runningSelected" :disabled="stopping" @click="stop()">
            {{ selected.status === 'queued' ? '取消排队' : '中断任务' }}
          </button>
        </template>

        <p v-if="summary" class="small">{{ summary }}</p>
        <p v-if="detail && detail.error" class="placeholder error">{{ detail.error }}</p>
        <p v-if="selected && selected.status === 'queued'" class="muted small">
          {{ selected.source === 'comix' ? '正在等待前面的漫画写任务结束；尚未启动子进程，可随时取消排队。' : '任务正在排队等待执行；尚未启动子进程，可随时取消排队。' }}
        </p>
        <div class="row mb-md">
          <label class="field grow" style="min-width: 200px">
            关键字过滤
            <input v-model="keyword" placeholder="只显示包含该关键字的行" />
          </label>
          <label class="row small muted" style="gap: 6px; padding-top: 16px">
            <input type="checkbox" v-model="autoScroll" /> 自动滚动到底部
          </label>
        </div>

        <details class="small muted mb-md">
          <summary>执行信息</summary>
          <div class="mono">{{ commandText }}</div>
        </details>
        <span v-if="keyword" class="badge warning" style="margin-left: 8px">
          过滤后 {{ lines.length }} 行（原 {{ rawLineCount }} 行）
        </span>
        <Placeholder v-if="detailError" :error="'获取任务日志失败: ' + detailError" />
        <Placeholder v-else-if="!detail" text="正在加载任务结果…" />
        <Placeholder v-else-if="!lines.length" :text="keyword ? '没有匹配的日志' : '暂无日志'" />
        <div v-else class="log-view" ref="viewRef" style="max-height: 360px">
          <div v-for="(item, index) in lines" :key="index" :class="item.stream">
            [{{ formatClock(item.time) }}][{{ item.stream }}] {{ item.text }}
          </div>
        </div>
      </Card>
    </div>
    <Placeholder v-else-if="selectedKey && tasks.length" text="该任务已不可用，请在列表中重新选择。服务重启会清空任务历史。" />
  </div>
</template>
