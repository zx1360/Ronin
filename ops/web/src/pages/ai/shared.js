// AI 各子页共享的数值/状态格式化、画廊资源 URL、本机目录定位与分页多选逻辑。

import { computed, ref } from 'vue';
import { api, assetUrl } from '../../api.js';
import { useLatest } from '../../composables.js';
import { useSelection } from '../../selection.js';
import { state, toast } from '../../store.js';
import { progressPercent } from '../../utils.js';

export { progressPercent };

export function capabilityLabel(capabilities, name) {
  const found = (capabilities || []).find((item) => item?.capability === name);
  return found?.label || name || '';
}

export function num(value) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
}

export function doneCount(done, total) {
  const all = num(total);
  const value = num(done);
  return all > 0 ? Math.min(value, all) : value;
}

export function baseName(filePath) {
  const parts = String(filePath || '').split(/[/\\]/).filter(Boolean);
  return parts.length ? parts[parts.length - 1] : '';
}

/** 取媒体展示名：优先文件名，缺路径时退回媒体 ID 前 8 位。 */
export function mediaDisplayName(item) {
  return baseName(item?.file_path) || String(item?.media_id || item?.id || '').slice(0, 8);
}

export const JOB_STATUS_TEXT = {
  pending: '待处理',
  running: '执行中',
  done: '已完成',
  failed: '失败',
};

export const jobStatusText = (status) => JOB_STATUS_TEXT[status] || status || '未知';

export function jobStatusKind(status) {
  if (status === 'running') return 'info';
  if (status === 'done') return 'success';
  if (status === 'failed') return 'error';
  return '';
}

/** 请求本机打开媒体所在目录；页面组件应传入 useApi() 客户端，以便卸载时中止请求。 */
export async function revealMedia(filePath, client = api) {
  const relative = String(filePath || '').replace(/\\/g, '/').replace(/^\/+/, '');
  if (!relative) {
    toast('该记录没有文件路径，无法定位', 'error');
    return;
  }
  const root = String(state.paths.galleryMedia || '').replace(/[/\\]+$/, '');
  const body = root
    ? { path: root + '\\' + relative.replace(/\//g, '\\') }
    : { rel_path: /^media\//i.test(relative) ? relative : 'Media/' + relative };
  try {
    await client.post('/API/ops/local/reveal', body, { timeoutMs: 15000 });
  } catch (err) {
    if (client.signal?.aborted || err?.name === 'AbortError') return;
    toast('打开所在目录失败: ' + err.message, 'error');
  }
}

export function galleryAssetUrl(mediaId, type = 'thumb') {
  return mediaId ? assetUrl(`/API/gallery/${encodeURIComponent(mediaId)}/${encodeURIComponent(type)}`) : '';
}

export function thumbUrl(mediaId) {
  return galleryAssetUrl(mediaId, 'thumb');
}

/** 带后发先至取消、翻页追加、选区裁剪与显式 reset 的媒体列表分页组合式函数。 */
export function useMediaPages(api, fetchPage) {
  const request = useLatest();
  const selection = useSelection();
  const items = ref([]);
  const total = ref(0);
  const loading = ref(false);
  const loaded = ref(false);
  const error = ref('');
  const hasMore = computed(() => items.value.length < total.value);
  const ids = () => items.value.map((item) => item.id);

  const reset = () => {
    request.cancel();
    items.value = [];
    total.value = 0;
    loading.value = false;
    loaded.value = false;
    error.value = '';
    selection.clear();
  };

  const load = async (more = false) => {
    if (api.signal.aborted || (more && (loading.value || !hasMore.value))) return;
    const { signal } = request.next();
    loaded.value = true;
    loading.value = true;
    error.value = '';
    try {
      const page = await fetchPage(more ? items.value.length : 0, signal);
      if (api.signal.aborted || signal.aborted) return;
      items.value = more ? items.value.concat(page.items) : page.items;
      total.value = num(page.total);
      selection.retain(ids());
    } catch (err) {
      if (!api.signal.aborted && !signal.aborted) error.value = err.message;
    } finally {
      if (!signal.aborted) loading.value = false;
    }
  };

  return {
    ...selection, items, total, loading, loaded, error, hasMore, load, reset,
    selectAll: () => selection.selectAll(ids()),
  };
}
