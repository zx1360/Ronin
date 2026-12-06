// 跨来源（媒体库 gallery 与漫画 comix）任务接口路径、拉取与结果状态摘要工具。

const TASK_STATUS_TEXT = {
  queued: '排队中',
  running: '运行中',
  finished: '已完成',
  failed: '失败',
  killed: '已中断',
};

/** 将进程状态转为中文文案，未识别的非空值原样显示。 */
function taskStatusText(status) {
  return TASK_STATUS_TEXT[status] || status || '未知';
}

/** 将进程状态映射为徽标样式，未知状态使用默认样式。 */
function taskStatusKind(status) {
  if (status === 'queued') return 'warning';
  if (status === 'running') return 'info';
  if (status === 'finished') return 'success';
  if (status === 'failed') return 'error';
  if (status === 'killed') return 'warning';
  return '';
}

/** 各任务来源的显示名称与列表接口。 */
export const taskSources = {
  gallery: { label: '媒体库', path: '/API/ops/local/tasks' },
  comix: { label: '漫画', path: '/API/comix/tasks' },
};

/** 按任务来源生成详情路径，并编码任务 ID。 */
export function taskPath(source, id) {
  return `${taskSources[source].path}/${encodeURIComponent(id)}`;
}

/** 拉取指定来源的任务列表，缺少有效列表时返回空数组。 */
export async function fetchTasks(api, source, signal) {
  const response = await api.get(taskSources[source].path, { signal });
  return Array.isArray(response?.data?.tasks) ? response.data.tasks : [];
}

const isBusinessError = (task) => !!(task?.result && task.result.ok === false);

function firstLine(text) {
  const str = String(text);
  const index = str.indexOf('\n');
  const line = index >= 0 ? str.slice(0, index) : str;
  return line.length > 160 ? `${line.slice(0, 160)}…` : line;
}

/** 判断任务是否以进程失败、被中断或 CLI 业务错误收尾。 */
export function taskFailure(task) {
  if (!task) return false;
  const exitCode = task.exit_code;
  return (
    task.status === 'failed'
    || task.status === 'killed'
    || isBusinessError(task)
    || (exitCode !== null && exitCode !== undefined && exitCode !== 0)
  );
}

/** 提取任务失败原因（优先 CLI 业务错误，其次进程错误与 stderr 首行）。 */
export function taskFailureReason(task) {
  if (!task) return '';
  const result = task.result || {};
  if (typeof result.error === 'string' && result.error) return result.error;
  if (typeof task.error === 'string' && task.error) return task.error;
  if (typeof result.stderr === 'string' && result.stderr) return firstLine(result.stderr);
  return '';
}

/** 展示用任务状态文案：区分进程完成但返回 `result.ok === false` 的业务错误。 */
export function taskDisplayStatusText(task) {
  if (!task) return '未知';
  if (isBusinessError(task) && task.status === 'finished') return '业务错误';
  return taskStatusText(task.status);
}

/** 返回任务徽标样式，已完成的 CLI 业务错误仍标为 error。 */
export function taskDisplayStatusKind(task) {
  if (!task) return '';
  if (isBusinessError(task) && task.status === 'finished') return 'error';
  return taskStatusKind(task.status);
}

function updateCheckSummary(reports) {
  const parts = [];
  const details = [];
  let newCount = 0;
  let errorCount = 0;
  for (const report of reports) {
    if (!report || typeof report !== 'object') continue;
    if (Array.isArray(report.new_chapters)) newCount += report.new_chapters.length;
    const name = report.title || report.comic_id || '';
    if (typeof report.error === 'string' && report.error) {
      errorCount += 1;
      details.push(`${name}: 站点不可达`);
      continue;
    }
    if (typeof report.message === 'string' && report.message) details.push(`${name}: ${report.message}`);
  }
  parts.push(`检查 ${reports.length} 部`);
  parts.push(newCount > 0 ? `新增 ${newCount} 章` : '无新章节');
  if (errorCount > 0) parts.push(`${errorCount} 部站点不可达`);
  if (details.length) parts.push(details.join('；'));
  return parts;
}

function downloadSummary(data, prefix) {
  const parts = [];
  const { downloaded, failed } = data;
  if (Array.isArray(downloaded) && downloaded.length) {
    parts.push(`${prefix}下载成功 ${downloaded.length} 章`);
  }
  if (Array.isArray(failed) && failed.length) {
    parts.push(`${prefix}失败 ${failed.length} 章（已重试一轮）`);
    const first = failed[0];
    if (first && typeof first === 'object' && typeof first.error === 'string' && first.error) {
      parts.push(`示例: ${firstLine(first.error)}`);
    }
  }
  if (Array.isArray(downloaded) && !downloaded.length && (!Array.isArray(failed) || !failed.length)) {
    parts.push('无待下载章节');
  }
  if (typeof data.message === 'string' && data.message) parts.push(data.message);
  return parts;
}

/** 将结构化任务结果（comix 追更/下载/清理或业务错误）浓缩为单行中文摘要。 */
export function taskSummary(task) {
  const result = task?.result;
  if (!result || typeof result !== 'object') return '';
  const { data } = result;
  if (result.ok === true && data && typeof data === 'object') {
    const parts = [];
    if (typeof data.title === 'string' && data.title) parts.push(data.title);
    if (Array.isArray(data.reports)) parts.push(...updateCheckSummary(data.reports));
    if (data.download && typeof data.download === 'object') {
      parts.push(...downloadSummary(data.download, '新章节'));
    }
    if (Array.isArray(data.downloaded) || Array.isArray(data.failed)) {
      parts.push(...downloadSummary(data, ''));
    }
    if (data.recovered_tasks !== undefined || data.removed_temp_dirs !== undefined) {
      parts.push(`回收任务 ${data.recovered_tasks || 0} · 清理临时目录 ${data.removed_temp_dirs || 0}`);
    }
    if (data.already_exists === true) parts.push('已登记过，复用现有记录');
    return parts.length ? parts.join(' · ') : '完成';
  }
  if (result.ok === false) {
    const reason = taskFailureReason(task);
    return reason ? `业务错误: ${reason}` : '业务错误（无错误详情，可展开日志查看）';
  }
  return '';
}
