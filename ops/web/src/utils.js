// 通用格式化、文件路径、整数校验与任务活动状态。

const pad = (n) => String(n).padStart(2, '0');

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
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** 时间戳（ISO 字符串 / 毫秒）转为本地时间文本。 */
export function formatTime(value, withSeconds = true) {
  if (!value) return '—';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return '—';
  const base = `${formatLocalDate(date)} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
  return withSeconds ? `${base}:${pad(date.getSeconds())}` : base;
}

/** 仅时分秒（日志行用）。 */
export function formatClock(value) {
  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date.getTime())) return '--:--:--';
  return `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}

/** 规范化相对静态路径（去前导 `/` 并逐段 URI 编码），用于拼装 `/static/...`。 */
export function encodeStaticPath(rawPath) {
  return String(rawPath || '').replace(/^\/+/, '').split('/').map(encodeURIComponent).join('/');
}

/** 取路径最后一个非空段，兼容正斜杠和反斜杠。 */
export function baseName(path) {
  const parts = String(path || '').split(/[/\\]/).filter(Boolean);
  return parts.length ? parts[parts.length - 1] : '';
}

/** 按路径末段筛出仍被引用的文件，返回新 Map。 */
export function pruneFilesByPaths(files, paths) {
  const names = new Set(paths.map(baseName));
  return new Map([...files].filter(([name]) => names.has(name)));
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

/** 报告任务是否仍处于排队或运行活动态。 */
export const taskActive = (status) => status === 'queued' || status === 'running';
