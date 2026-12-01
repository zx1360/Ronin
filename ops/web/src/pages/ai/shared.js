import { computed, ref } from 'vue';
import { api, assetUrl } from '../../api.js';
import { useLatest } from '../../composables.js';
import { useSelection } from '../../selection.js';
import { state, toast } from '../../store.js';

export function capabilityLabel(capabilities, name) {
  const found = (capabilities || []).find((item) => item?.capability === name);
  return found?.label || name || '';
}

export function num(value) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
}

export function progressPercent(done, total) {
  const all = num(total);
  if (all <= 0) return 0;
  return Math.min(100, Math.round((num(done) / all) * 100));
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

export async function revealMedia(filePath) {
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
    await api.post('/API/ops/local/reveal', body, { timeoutMs: 15000 });
  } catch (err) {
    toast('打开所在目录失败: ' + err.message, 'error');
  }
}

export function thumbUrl(mediaId) {
  return mediaId ? assetUrl('/API/gallery/' + mediaId + '/thumb') : '';
}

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

  const load = async (more = false) => {
    if (api.signal.aborted || (more && (loading.value || !hasMore.value))) return;
    const { signal } = request.next();
    loaded.value = true;
    loading.value = true;
    error.value = '';
    try {
      const page = await fetchPage(more ? items.value.length : 0, signal);
      if (signal.aborted) return;
      items.value = more ? items.value.concat(page.items) : page.items;
      total.value = num(page.total);
      selection.retain(ids());
    } catch (err) {
      if (!api.signal.aborted && !signal.aborted) error.value = err.message;
    } finally {
      if (!signal.aborted) loading.value = false;
    }
  };

  return { ...selection, items, total, loading, loaded, error, hasMore, load, selectAll: () => selection.selectAll(ids()) };
}
