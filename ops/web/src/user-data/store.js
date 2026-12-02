// 随笔与积微在线编辑状态管理：基于 v2 游标同步拉取、LWW 时间戳推进、受控写入与标签树辅助。

import { ref, onMounted } from 'vue';
import { useApi, assetUrl } from '../api.js';
import { toast } from '../store.js';
import { encodeStaticPath, formatLocalDate } from '../utils.js';
import { applySyncDelta, syncCollections, syncVersion } from './sync.js';

// 跨端契约（Monarch / Torrid / Northstar）内置「隐藏」根标签的固定 UUID，受保护不可编辑或删除。
const HIDDEN_LABEL_ID = '00000000-0000-4000-8000-000000000001';

export const moods = [
  { value: 'happy', label: '🥳 开心' },
  { value: 'calm', label: '😌 平静' },
  { value: 'sad', label: '😢 难过' },
  { value: 'angry', label: '😤 生气' },
  { value: 'tired', label: '😴 疲惫' },
];
export const moodText = (value) => moods.find((m) => m.value === value)?.label || '';
export const clone = (value) => JSON.parse(JSON.stringify(value));
export const day = formatLocalDate;
// LWW 单调递增保障：即使本机时钟落后或同毫秒连续写入，也确保新 updated_at 严格大于旧行。
export const stamp = (row) => new Date(Math.max(Date.now(), Date.parse(row?.updated_at || '') + 1 || 0)).toISOString();
// 仅放行 img_storage/ 下的个人附件相对路径，逐段编码后附加鉴权参数。
export const imageUrl = (path) => {
  const relative = path?.replace(/^\//, '');
  return relative?.startsWith('img_storage/') ? assetUrl(`/static/${encodeStaticPath(relative)}`) : '';
};

export function useUserData(module) {
  const api = useApi();
  const names = syncCollections(module);
  const data = ref(Object.fromEntries(names.map((name) => [name, []])));
  const loading = ref(false);
  const busy = ref(false);
  const error = ref('');
  let cursor = 0;
  let inflightRefresh = null;

  async function pull() {
    let result;
    let after = cursor;
    const path = `/API/user-data/sync/${module}?sync_version=${syncVersion}`;
    try {
      result = await api.get(`${path}&after=${cursor}`);
    } catch (e) {
      // 服务端游标已重置或超出范围时返回 409 invalid_sync_cursor，回退为不带 after 的全量拉取。
      if (!after || e.status !== 409 || e.body?.code !== 'invalid_sync_cursor') throw e;
      after = 0;
      result = await api.get(path);
    }
    if (api.signal.aborted) return;
    const next = applySyncDelta(module, data.value, result, after);
    cursor = next.cursor;
    data.value = next.data;
  }

  function refresh() {
    if (api.signal.aborted || busy.value) return Promise.resolve();
    if (inflightRefresh) return inflightRefresh;
    loading.value = true;
    error.value = '';
    inflightRefresh = pull()
      .catch((e) => {
        if (!api.signal.aborted) error.value = e.message;
      })
      .finally(() => {
        loading.value = false;
        inflightRefresh = null;
      });
    return inflightRefresh;
  }

  async function save(changes, files = new Map(), { checkLabels = true, baseCursor } = {}) {
    if (api.signal.aborted || busy.value) return false;
    // 先等待在途刷新完成，确保未显式传 baseCursor 时能拿到最新游标，且不与 pull 并发写本地状态。
    if (inflightRefresh) await inflightRefresh;
    if (api.signal.aborted || busy.value) return false;
    // base_cursor 供后端做乐观并发检查，另一端已有更新时会以 409 拒绝本次覆盖。
    const effectiveCursor = baseCursor ?? cursor;
    busy.value = true;
    error.value = '';
    try {
      const payload = { sync_version: syncVersion, ...changes, base_cursor: effectiveCursor };
      let body = payload;
      if (files.size) {
        body = new FormData();
        body.append('jsonData', JSON.stringify(payload));
        for (const [name, file] of files) body.append('files', file, name);
      }
      const essays = changes.essays || [];
      // 随笔正文与标签有独立 LWW 时间戳，请求 ?receipt=1 获取逐篇回执；
      // 仅追加留言时传 checkLabels: false，允许在另一端修改标签时仍接受正文/留言更新。
      const response = await api.post(`/API/user-data/edit/${module}${essays.length ? '?receipt=1' : ''}`, body);
      await pull();
      if (api.signal.aborted) return false;
      if (essays.length) {
        const receipts = response?.essay_receipts;
        const results = essays.map((row) => Array.isArray(receipts) && receipts.find((item) => item?.id === row.id));
        if (results.some((item) => typeof item?.content_saved !== 'boolean' || typeof item?.labels_saved !== 'boolean')) {
          throw new Error('服务器未确认随笔合并结果，请更新后端并核对草稿');
        }
        if (results.some((item) => !item.content_saved || (checkLabels && !item.labels_saved))) {
          const contentSaved = results.every((item) => item.content_saved);
          toast(contentSaved ? '正文已保存，标签有冲突，草稿已保留' : '正文有冲突，请核对另一端的版本', 'warning');
          return false;
        }
      }
      // 非随笔集合与墓碑通过回拉后的最新快照核对时间戳/删除状态，确认本次写入未被更新版本胜出覆盖。
      const accepted = names
        .filter((name) => name !== 'essays')
        .every((name) => (changes[name] || []).every((row) => data.value[name].some((current) => current.id === row.id && Date.parse(current.updated_at) === Date.parse(row.updated_at))))
        && (changes.tombstones || []).every((item) => !data.value[item.collection].some((row) => row.id === item.id));
      if (!accepted) toast('另一端已有更新版本，请刷新编辑内容后重试', 'warning');
      return accepted;
    } catch (e) {
      if (api.signal.aborted) return false;
      error.value = e.status === 404 ? '未找到在线编辑接口，请确认 Monarch 版本并重启服务' : e.message;
      toast(error.value, 'error');
      return false;
    } finally {
      busy.value = false;
    }
  }

  onMounted(refresh);
  return { data, loading, busy, error, refresh, save, snapshotCursor: () => cursor };
}

export function labelTree(labels) {
  const byID = new Map(labels.map((l) => [l.id, l]));
  const path = (label) => {
    const names = [];
    const seen = new Set();
    for (let row = label; row && !seen.has(row.id); row = byID.get(row.parent_id)) {
      seen.add(row.id);
      names.unshift(row.name);
    }
    return names.join(' / ');
  };
  return [...labels].map((l) => ({ ...l, path: path(l) })).sort((a, b) => a.path.localeCompare(b.path, 'zh-CN'));
}

export function descendants(labels, root) {
  if (!root) return new Set();
  const children = new Map();
  for (const label of labels) {
    const siblings = children.get(label.parent_id);
    if (siblings) siblings.push(label.id);
    else children.set(label.parent_id, [label.id]);
  }
  const ids = new Set([root]);
  for (const id of ids) {
    for (const child of children.get(id) || []) ids.add(child);
  }
  return ids;
}

export const isHiddenRoot = (label) => label.id === HIDDEN_LABEL_ID || (label.name === '隐藏' && !label.parent_id);

export const hiddenLabels = (labels) => new Set(
  labels.filter(isHiddenRoot).flatMap((l) => [...descendants(labels, l.id)]),
);
