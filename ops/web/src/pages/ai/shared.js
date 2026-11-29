import { api, assetUrl } from '../../api.js';
import { state, toast } from '../../store.js';

export function capabilityLabel(capabilities, name) {
  const found = (capabilities || []).find((item) => item?.capability === name);
  return found?.label || name || '';
}

export function num(value) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
}

/** 处理进度百分比（分母为媒体总数，避免将尚无产物重复计入）。 */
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

/** 通过本机回环接口在资源管理器中定位媒体文件。 */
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
