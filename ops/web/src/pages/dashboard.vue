<script setup>
// 工作台页：展示服务状态、数据库连接、本机依赖与存储用量；目录统计尚未就绪时缩短为 1 秒轮询。

import { ref, computed, onMounted } from 'vue';
import { useApi } from '../api.js';
import { state } from '../store.js';
import Card from '../components/Card.vue';
import Placeholder from '../components/Placeholder.vue';
import { usePolling } from '../composables.js';
import { formatBytes, formatTime } from '../utils.js';

const STORAGE_LABELS = {
  static: '静态资源（_static）',
  galleryRoot: '媒体库根目录',
  galleryMedia: '媒体文件（Media）',
  galleryThumbs: '缩略图（Thumbs）',
  galleryPreview: '预览图（Preview）',
  galleryDeleted: '已删除（Deleted）',
};

const api = useApi();
const overview = ref(null);
const error = ref('');
const updatedAt = ref(null);
const loading = ref(false);

// 单航班互斥由 usePolling 保证，loading 仅用于刷新按钮展示态；透传 signal 以便卸载时中止请求。
const load = async (signal) => {
  loading.value = true;
  try {
    overview.value = await api.get('/API/ops/overview', { signal, timeoutMs: 30000 });
    if (signal.aborted) return;
    error.value = '';
    updatedAt.value = new Date().toISOString();
  } catch (err) {
    if (api.signal.aborted || signal.aborted) return;
    error.value = err.message;
  } finally {
    if (!signal.aborted) loading.value = false;
  }
};

const poller = usePolling(load, {
  interval: () => (Object.values(overview.value?.storage || {}).some((row) => row.pending)
    ? 1
    : state.settings.auto_refresh_seconds || 10),
  enabled: () => true,
});

onMounted(() => poller.trigger());

const storageRows = computed(() => {
  const storage = overview.value?.storage || {};
  return Object.keys(STORAGE_LABELS)
    .filter((key) => storage[key])
    .map((key) => ({ key, label: STORAGE_LABELS[key], ...storage[key] }));
});
</script>

<template>
  <div>
    <div class="row between mb-sm">
      <div class="row">
        <span class="muted small" v-if="updatedAt">更新于 {{ formatTime(updatedAt) }}</span>
        <button class="ghost sm" :disabled="loading" @click="poller.trigger()">{{ loading ? '刷新中…' : '刷新' }}</button>
      </div>
    </div>

    <Placeholder v-if="error" :error="'无法获取服务状态：' + error" />

    <template v-if="overview">
      <div class="grid cols-3">
        <Card title="服务">
          <div class="col">
            <div class="row">
              <span class="badge primary">X-API-Key 鉴权</span>
              <span class="muted">端口 {{ overview.service.port }}</span>
            </div>
            <div class="mono muted">{{ overview.service.staticDir }}</div>
            <div class="small error" v-if="overview.service.staticDirError">
              {{ overview.service.staticDirError }}
            </div>
          </div>
        </Card>

        <Card title="数据库">
          <div class="col">
            <span class="badge" :class="overview.database.reachable ? 'success' : 'error'">
              {{ overview.database.reachable ? '可连接' : '不可用' }}
            </span>
            <div class="mono muted">{{ state.paths.dbFile }}</div>
            <div class="small error" v-if="overview.database.error">{{ overview.database.error }}</div>
          </div>
        </Card>

        <Card title="本机依赖">
          <div class="col">
            <div class="row">
              <span class="badge" :class="state.cli.gallery.available ? 'success' : 'error'">
                gallery CLI {{ state.cli.gallery.available ? '就绪' : '不可用' }}
              </span>
              <span class="badge" :class="state.deps.ffmpeg ? 'success' : 'warning'">
                ffmpeg {{ state.deps.ffmpeg ? '就绪' : '缺失' }}
              </span>
              <span class="badge" :class="state.deps.ffprobe ? 'success' : 'warning'">
                ffprobe {{ state.deps.ffprobe ? '就绪' : '缺失' }}
              </span>
            </div>
            <div class="mono muted">{{ state.cli.gallery.path }}</div>
            <div class="small warning" v-if="!state.cli.gallery.available">
              {{ state.cli.gallery.message }}
            </div>
          </div>
        </Card>
      </div>

      <details class="card">
        <summary>存储用量与路径</summary>
        <table class="data">
          <thead>
            <tr><th>目录</th><th>状态</th><th>文件数</th><th>体积</th><th>路径</th></tr>
          </thead>
          <tbody>
            <tr v-for="row in storageRows" :key="row.key">
              <td>{{ row.label }}</td>
              <td>
                <span class="badge" :class="row.pending ? 'warning' : row.exists ? 'success' : 'error'">
                  {{ row.pending ? '统计中…' : row.exists ? '存在' : '不存在' }}
                </span>
                <span class="small error" v-if="row.error"> {{ row.error }}</span>
              </td>
              <td>{{ row.pending ? '—' : row.files }}</td>
              <td>{{ row.pending ? '—' : formatBytes(row.bytes) }}</td>
              <td class="mono muted">{{ row.path }}</td>
            </tr>
          </tbody>
        </table>
      </details>
    </template>
  </div>
</template>
