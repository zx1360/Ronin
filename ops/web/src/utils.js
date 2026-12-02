// 通用格式化、静态路径编码、整数范围校验与任务基础状态映射工具。

/** 格式化字节大小为可读字符串（B / KB / MB / GB / TB）。 */
export function formatBytes(bytes) {
  const value = Number(bytes);
  if (!Number.isFinite(value) || value <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let index = 0;
  let size = value;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index += 1;
  }
  return `${size >= 100 || index === 0 ? Math.round(size) : size.toFixed(1)} ${units[index]}`;
}

/** 将 Date 对象格式化为本地日历日 `YYYY-MM-DD`。 */
export function formatLocalDate(date = new Date()) {
  const pad = (n) => String(n).padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** 时间戳（ISO 字符串 / 毫秒）转为本地时间文本。 */
export function formatTime(value, withSeconds = true) {
  if (!value) return '—';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return '—';
  const pad = (n) => String(n).padStart(2, '0');
  const base = `${formatLocalDate(date)} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
  return withSeconds ? `${base}:${pad(date.getSeconds())}` : base;
}

/** 仅时分秒（日志行用）。 */
export function formatClock(value) {
  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date.getTime())) return '--:--:--';
  const pad = (n) => String(n).padStart(2, '0');
  return `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}

/** 规范化相对静态路径（去前导 `/` 并逐段 URI 编码），用于拼装 `/static/...`。 */
export function encodeStaticPath(rawPath) {
  return String(rawPath || '').replace(/^\/+/, '').split('/').map(encodeURIComponent).join('/');
}

/** 将完成数与总数换算为 0–100 的整数百分比。 */
export function progressPercent(done, total) {
  const d = Number(done);
  const t = Number(total);
  if (!Number.isFinite(t) || t <= 0) return 0;
  if (!Number.isFinite(d) || d <= 0) return 0;
  return Math.min(100, Math.round((d / t) * 100));
}

/**
 * 批量校验整数表单项范围。
 * specs 每项为 `[key, label, min, max]`；全部通过返回 null，首个失败返回中文错误文本。
 */
export function validateIntRanges(form, specs) {
  for (const [key, label, min, max] of specs) {
    const value = Number(form[key]);
    if (!Number.isInteger(value) || value < min || value > max) {
      return `${label}需为 ${min}–${max} 的整数`;
    }
  }
  return null;
}

const TASK_STATUS_TEXT = {
  queued: '排队中',
  running: '运行中',
  finished: '已完成',
  failed: '失败',
  killed: '已中断',
};

/** 报告任务是否仍处于排队或运行活动态。 */
export const taskActive = (status) => status === 'queued' || status === 'running';

export function taskStatusText(status) {
  return TASK_STATUS_TEXT[status] || status || '未知';
}

export function taskStatusKind(status) {
  if (status === 'queued') return 'warning';
  if (status === 'running') return 'info';
  if (status === 'finished') return 'success';
  if (status === 'failed') return 'error';
  if (status === 'killed') return 'warning';
  return '';
}
