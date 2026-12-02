// 漫画管理页纯辅助模块：Tab/筛选常量、提交结果格式化、章节区间/最新章数校验与章节状态映射。

import {
  taskDisplayStatusKind,
  taskDisplayStatusText,
  taskFailure,
  taskFailureReason,
  taskSummary,
} from '../../tasks.js';

export { taskSummary };

export const TABS = [
  { value: 'url', label: '网址下载' },
  { value: 'library', label: '漫画库' },
];

export const FILTERS = [
  { value: 'all', label: '全部' },
  { value: 'public', label: '公开' },
  { value: 'hidden', label: '隐藏' },
  { value: 'readed', label: '已读' },
  { value: 'unread', label: '未读' },
  { value: 'pending', label: '未下完' },
  { value: 'failed', label: '有失败章节' },
  { value: 'legacy', label: 'legacy 资源' },
];

export const comixStatusText = taskDisplayStatusText;
export const comixStatusKind = taskDisplayStatusKind;

/** 归一化批量提交返回条目，补齐缺省字段供视图渲染。 */
export function normalizeSubmit(item) {
  const source = item && typeof item === 'object' ? item : {};
  return {
    url: typeof source.url === 'string' ? source.url : '',
    site: typeof source.site === 'string' ? source.site : '',
    taskId: typeof source.task_id === 'string' ? source.task_id : '',
    status: typeof source.status === 'string' ? source.status : '',
    error: typeof source.error === 'string' ? source.error : '',
  };
}

/** 结合实时任务对象生成单条网址提交的展示状态、失败原因与结果摘要。 */
export function submitResultView(item, task) {
  if (!item.taskId) {
    return {
      ...item,
      kind: 'error',
      text: '提交失败',
      reason: item.error || '未知错误（可能是站点不支持或 comix 集成不可用）',
      summary: '',
    };
  }
  if (!task) {
    return { ...item, kind: 'info', text: '已提交，等待任务出现', reason: item.error || '', summary: '' };
  }
  return {
    ...item,
    status: task.status,
    kind: comixStatusKind(task),
    text: comixStatusText(task),
    reason: taskFailure(task) ? taskFailureReason(task) : '',
    summary: taskSummary(task),
  };
}

/** 校验 `--latest` 输入：留空表示不限量，非空须为正整数。 */
export function validateLatest(raw) {
  const text = String(raw || '').trim();
  if (!text) return null;
  if (!/^\d+$/.test(text)) return '请输入正整数（留空表示不限量）';
  if (Number(text) <= 0) return 'N 必须大于 0（留空表示不限量）';
  return null;
}

/** 校验 `--range` 章节区间输入（如 `1-5,8,10-12`），拒绝纯分隔符与倒挂区间。 */
export function validateRange(raw) {
  const text = String(raw || '').trim();
  if (!text) return null;
  let count = 0;
  for (const part of text.split(',')) {
    const segment = part.trim();
    if (!segment) continue;
    const match = /^(\d+)(?:-(\d+))?$/.exec(segment);
    if (!match) return `章节区间格式无效："${segment}"（应形如 1-5,8,10-12）`;
    const start = Number(match[1]);
    if (start <= 0) return `章节号必须为正整数："${segment}"`;
    if (match[2] !== undefined) {
      const end = Number(match[2]);
      if (end <= 0) return `章节号必须为正整数："${segment}"`;
      if (end < start) return `区间结束值小于起始值："${segment}"`;
    }
    count += 1;
  }
  if (count === 0) return '章节区间格式无效（应形如 1-5,8,10-12）';
  return null;
}

const CHAPTER_STATUS = {
  done: ['success', '完成'],
  failed: ['error', '失败'],
  pending: ['', '待下'],
};

export const chapterStatusText = (status) => (CHAPTER_STATUS[status] || ['', status || '未知'])[1];
export const chapterStatusKind = (status) => (CHAPTER_STATUS[status] || [''])[0];
