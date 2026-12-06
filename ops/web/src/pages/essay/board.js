// 随笔页状态编排：管理在线同步、检索统计、随机回读、IndexedDB 本机草稿防抖落盘、发布冲突检测及标签/留言操作。

import { ref, computed, watch, onMounted, onScopeDispose } from 'vue';
import { useLeaveGuard, useListLimit } from '../../composables.js';
import { confirmAction, toast } from '../../store.js';
import { clone, useUserData } from '../../user-data/use-user-data.js';
import { stamp } from '../../user-data/sync.js';
import { formatLocalDate, pruneFilesByPaths } from '../../utils.js';
import { draftStore } from './drafts.js';
import { descendants, hiddenLabels, isHiddenRoot, labelTree } from './labels.js';

// 仅序列化用户可在编辑器修改的正文/元信息字段，刻意排除 messages（独立追加，publish 时合并最新留言）、
// word_count（保存时派生）与 updated_at（任意元信息变动都会更新），用于精准判别实质冲突与并发编辑。
const editable = (e) => JSON.stringify([e.date, e.title, e.content, e.labels, e.imgs, e.mood]);

export function useEssayBoard() {
  const board = useUserData('essay');
  const { data, save, busy } = board;
  const tab = ref('browse');
  const query = ref('');
  const year = ref('');
  const labelFilter = ref('');
  const sort = ref('descending');
  const showHidden = ref(false);
  const { limit, reset: resetLimit, showMore } = useListLimit(20);
  const detailId = ref('');

  const labels = computed(() => labelTree(data.value.labels));
  const hidden = computed(() => hiddenLabels(data.value.labels));
  const visible = computed(() => data.value.essays.filter((e) => showHidden.value || !e.labels.some((id) => hidden.value.has(id))));
  const years = computed(() => [...new Set(visible.value.map((e) => new Date(e.date).getFullYear().toString()))].sort().reverse());
  const searchIndex = computed(() => new Map(
    visible.value.map((e) => [e.id, [e.title, e.content, ...e.messages.map((m) => m.content)].join('\n').toLocaleLowerCase()]),
  ));
  const filtered = computed(() => {
    const terms = query.value.trim().toLocaleLowerCase().split(/\s+/).filter(Boolean);
    const ids = labelFilter.value ? descendants(data.value.labels, labelFilter.value) : null;
    return visible.value
      .filter((e) => (!year.value || new Date(e.date).getFullYear().toString() === year.value)
        && (!ids || e.labels.some((id) => ids.has(id)))
        && terms.every((term) => searchIndex.value.get(e.id).includes(term)))
      .sort((a, b) => (sort.value === 'ascending' ? 1 : -1) * (Date.parse(a.date) - Date.parse(b.date)));
  });
  const page = computed(() => filtered.value.slice(0, limit.value));
  const detail = computed(() => visible.value.find((e) => e.id === detailId.value));
  watch([query, year, labelFilter, showHidden, sort], resetLimit);

  const pathsById = computed(() => new Map(labels.value.map((label) => [label.id, label.path])));
  const countsById = computed(() => {
    const counts = new Map();
    for (const essay of data.value.essays) {
      for (const id of new Set(essay.labels)) counts.set(id, (counts.get(id) || 0) + 1);
    }
    return counts;
  });
  const labelName = (id) => pathsById.value.get(id) || '已删除标签';
  const labelCount = (id) => countsById.value.get(id) || 0;

  const drafts = ref([]);
  const draftError = ref('');
  const editor = ref(null);
  const original = ref(null);
  const draftStatus = ref('');
  const preview = ref(false);
  const files = ref(new Map());
  const publishing = ref(false);
  let timer;
  // 串行写链：按序排队 IndexedDB 写/删操作，防止慢写入后发先至覆盖更新快照或复活已删草稿。
  let draftWrites = Promise.resolve();
  let disposed = false;
  let pending = false;
  // 编辑版本号：仅当落盘完成的 savedRevision 仍等于当前 revision 时才清除 pending，防抖并发下不误消脏态。
  let revision = 0;
  let editorDirty = false;
  // 打开草稿/原文回填 editor 期间抑制深度 watch，避免未做任何编辑就触发无意义写盘。
  let hydrating = false;

  async function loadDrafts() {
    try {
      drafts.value = (await draftStore('getAll')).sort((a, b) => b.saved_at - a.saved_at);
      draftError.value = '';
    } catch (e) {
      draftError.value = `无法读取本机草稿：${e.message}`;
    }
  }

  function persist() {
    clearTimeout(timer);
    if (!editor.value || !editorDirty) {
      pending = false;
      return draftWrites.then(() => true);
    }
    const essay = clone(editor.value);
    const savedRevision = revision;
    const empty = !original.value && !essay.title.trim() && !essay.content.trim()
      && !essay.imgs.length && !essay.labels.length && !essay.mood;
    const snapshot = {
      id: essay.id,
      essay,
      original: clone(original.value),
      files: [...pruneFilesByPaths(files.value, essay.imgs)],
      saved_at: Date.now(),
    };
    const run = draftWrites.then(() => (empty ? draftStore('delete', essay.id) : draftStore('put', snapshot)));
    draftWrites = run.catch(() => {});
    return run.then(async () => {
      if (revision === savedRevision) {
        pending = false;
        draftStatus.value = empty ? '' : '草稿已存本机';
      }
      if (!disposed) await loadDrafts();
      return true;
    }, (e) => {
      draftStatus.value = `草稿保存失败：${e.message}`;
      return false;
    });
  }

  watch(editor, () => {
    if (!editor.value || hydrating) return;
    editorDirty = true;
    revision++;
    pending = true;
    draftStatus.value = '正在保存草稿…';
    clearTimeout(timer);
    timer = setTimeout(persist, 500);
  }, { deep: true, flush: 'sync' });

  async function openEditor(row = null, draft = null) {
    if (!await persist()) return;
    // 编辑在线随笔时优先恢复同 ID 的本机草稿，包括附件和冲突比对基线。
    if (row && !draft) {
      const existing = drafts.value.find((item) => item.id === row.id);
      if (existing) {
        draft = existing;
        toast('已恢复这篇随笔的本机草稿', 'info');
      }
    }
    hydrating = true;
    try {
      original.value = clone(draft?.original || row);
      files.value = new Map(draft?.files || []);
      editor.value = clone(draft?.essay || row || {
        id: crypto.randomUUID(),
        date: new Date().toISOString(),
        title: '',
        content: '',
        imgs: [],
        labels: [],
        messages: [],
        mood: null,
        word_count: 0,
      });
      editorDirty = !!draft;
      pending = false;
      draftStatus.value = draft ? '草稿已存本机' : '';
      preview.value = false;
    } finally {
      hydrating = false;
    }
  }

  async function closeEditor() {
    if (!await persist()) return;
    clearTimeout(timer);
    pending = false;
    editorDirty = false;
    draftStatus.value = '';
    editor.value = null;
  }

  async function discardDraft(draft) {
    if (!await confirmAction('丢弃这份本机草稿及草稿图片？', { danger: true })) return;
    if (editor.value?.id === draft.id) {
      clearTimeout(timer);
      editor.value = null;
      pending = false;
      editorDirty = false;
      draftStatus.value = '';
    }
    await draftWrites;
    try {
      await draftStore('delete', draft.id);
      await loadDrafts();
    } catch (e) {
      toast(e.message, 'error');
    }
  }

  async function publish() {
    const draft = editor.value;
    if (!draft || publishing.value || busy.value || board.loading.value) return;
    const essay = clone(draft);
    const base = original.value;
    const submitted = editable(essay);
    const attachments = pruneFilesByPaths(files.value, essay.imgs);
    publishing.value = true;
    try {
      if ((!essay.content.trim() && !essay.imgs.length) || !essay.labels.length || essay.labels.length > 4) {
        toast('请填写正文或添加图片，并选择 1 至 4 个标签', 'error');
        return;
      }
      // 发布前先落盘本机草稿再拉取远端最新快照；若编辑已有随笔且远端可编辑字段已变动或被删除，则提前中止并保留草稿。
      if (!await persist()) return;
      await board.refresh();
      if (board.error.value || disposed) return;
      const current = data.value.essays.find((e) => e.id === essay.id);
      if (base && (!current || editable(current) !== editable(base))) {
        toast('原随笔已被另一端修改或删除，草稿已保留，请核对原文；也可另存为新随笔', 'error');
        return;
      }
      essay.title = essay.title.trim();
      essay.content = essay.content.trim();
      essay.word_count = essay.content.length;
      essay.messages = current?.messages || essay.messages;
      essay.updated_at = stamp(current || essay);
      essay.labels_updated_at = essay.updated_at;
      if (await save({ essays: [essay] }, attachments)) {
        if (editor.value === draft) {
          // 比对提交快照与实时草稿：保存期间无新输入则关闭编辑器并清理本机草稿，否则保留新输入并推进 original 基线。
          if (editable(draft) === submitted) {
            clearTimeout(timer);
            pending = false;
            editorDirty = false;
            draftStatus.value = '';
            editor.value = null;
            await draftWrites;
            try {
              await draftStore('delete', essay.id);
              await loadDrafts();
            } catch (e) {
              toast(`随笔已保存，草稿清理失败：${e.message}`, 'warning');
            }
            detailId.value = essay.id;
            tab.value = 'browse';
          } else {
            const committed = data.value.essays.find((e) => e.id === essay.id) || essay;
            original.value = clone(committed);
            hydrating = true;
            try {
              draft.updated_at = committed.updated_at;
              draft.labels_updated_at = committed.labels_updated_at || committed.updated_at;
            } finally {
              hydrating = false;
            }
            await persist();
          }
        }
        toast('随笔已保存', 'success');
      }
    } finally {
      publishing.value = false;
    }
  }

  async function saveAsNew() {
    if (!await persist()) return;
    // 原草稿落盘后生成新 UUID，使后续保存使用独立草稿键。
    editor.value.id = crypto.randomUUID();
    editor.value.date = new Date().toISOString();
    editor.value.messages = [];
    original.value = null;
    editorDirty = true;
    toast('已建立新草稿，原草稿仍保留');
  }

  async function removeEssay(row) {
    const baseCursor = board.snapshotCursor();
    if (!await confirmAction(`删除随笔「${row.title || '无标题'}」？`, { danger: true })) return;
    if (await save({ tombstones: [{ collection: 'essays', id: row.id, updated_at: stamp(row) }] }, undefined, { baseCursor })) {
      detailId.value = '';
      toast('随笔已删除', 'success');
    }
  }

  // 留言输入按随笔 ID 暂存，切换详情时恢复对应的未发送内容。
  const messages = ref(new Map());
  const message = computed({
    get: () => messages.value.get(detailId.value) || '',
    set: (value) => (value ? messages.value.set(detailId.value, value) : messages.value.delete(detailId.value)),
  });
  const hasMessageDrafts = () => [...messages.value.values()].some((value) => value.trim());

  async function appendMessage() {
    const submitted = message.value;
    if (!submitted.trim() || !detail.value || board.loading.value) return;
    const baseCursor = board.snapshotCursor();
    const row = clone(detail.value);
    row.messages.push({ timestamp: new Date().toISOString(), content: submitted.trim() });
    row.updated_at = stamp(row);
    if (await save({ essays: [row] }, undefined, { checkLabels: false, baseCursor })) {
      if (messages.value.get(row.id) === submitted) messages.value.delete(row.id);
      toast('留言已添加', 'success');
    }
  }

  function toggleLabel(id, event) {
    const selected = editor.value.labels;
    if (selected.includes(id)) editor.value.labels = selected.filter((value) => value !== id);
    else if (selected.length < 4) selected.push(id);
    else {
      event.target.checked = false;
      toast('最多选择 4 个标签', 'warning');
    }
  }

  const labelForm = ref(null);
  let labelCursor = 0;
  function editLabel(label = null) {
    labelCursor = board.snapshotCursor();
    labelForm.value = label ? clone(label) : { id: crypto.randomUUID(), name: '', parent_id: null, essay_count: 0 };
  }
  const parentOptions = computed(() => {
    const excluded = descendants(data.value.labels, labelForm.value?.id);
    return labels.value.filter((label) => !excluded.has(label.id));
  });

  async function saveLabel() {
    const row = clone(labelForm.value);
    row.name = row.name.trim();
    row.parent_id ||= null;
    if (!row.name) { toast('标签名称不能为空', 'error'); return; }
    if (data.value.labels.some((l) => l.id !== row.id && l.name === row.name && l.parent_id === row.parent_id)) {
      toast('同级标签已存在', 'error');
      return;
    }
    row.updated_at = stamp(row);
    if (await save({ labels: [row] }, undefined, { baseCursor: labelCursor })) {
      labelForm.value = null;
      toast('标签已保存', 'success');
    }
  }

  async function removeLabel(label) {
    const baseCursor = board.snapshotCursor();
    await loadDrafts();
    const usedInDraft = drafts.value.some((d) => d.essay.labels.includes(label.id))
      || !!editor.value?.labels?.includes(label.id);
    // 草稿读取失败时无法确认引用，禁止删除标签。
    if (
      draftError.value
      || isHiddenRoot(label)
      || data.value.labels.some((l) => l.parent_id === label.id)
      || labelCount(label.id)
      || usedInDraft
    ) {
      toast('只能删除未被随笔或草稿使用、没有子标签的普通标签', 'error');
      return;
    }
    if (!await confirmAction(`删除标签「${label.path}」？`, { danger: true })) return;
    if (await save({ tombstones: [{ collection: 'labels', id: label.id, updated_at: stamp(label) }] }, undefined, { baseCursor })) {
      toast('标签已删除', 'success');
    }
  }

  const stats = computed(() => {
    const rows = filtered.value;
    const counts = new Map();
    const moods = new Map();
    const months = new Map();
    const uniqueDays = new Set();
    let words = 0;
    for (const e of rows) {
      words += e.word_count;
      const d = formatLocalDate(new Date(e.date));
      uniqueDays.add(d);
      for (const id of e.labels) counts.set(id, (counts.get(id) || 0) + 1);
      if (e.mood) moods.set(e.mood, (moods.get(e.mood) || 0) + 1);
      const key = d.slice(0, 7);
      months.set(key, (months.get(key) || 0) + 1);
    }
    const sortedMonths = [...months].sort(([a], [b]) => a.localeCompare(b));
    return {
      count: rows.length,
      words,
      days: uniqueDays.size,
      months: sortedMonths,
      maxMonth: Math.max(1, ...sortedMonths.map((v) => v[1])),
      labels: [...counts].sort((a, b) => b[1] - a[1]),
      moods: [...moods],
    };
  });

  const seen = new Set();
  function reread() {
    const todayStr = formatLocalDate();
    const todaySuffix = todayStr.slice(5);
    const pool = data.value.essays.filter((e) => !e.labels.some((id) => hidden.value.has(id)) && formatLocalDate(new Date(e.date)) < todayStr);
    if (!pool.length) { toast('还没有今天以前可回读的随笔'); return; }
    // 全部回读后开始新一轮，多篇可选时避免立即重读当前篇。
    if (pool.every((e) => seen.has(e.id))) {
      seen.clear();
      if (pool.length > 1) seen.add(detailId.value);
    }
    const available = pool.filter((e) => !seen.has(e.id));
    // 优先从本轮未读随笔中选本地日期 MM-DD 相同的往年篇目。
    const anniversary = available.filter((e) => formatLocalDate(new Date(e.date)).slice(5) === todaySuffix);
    const candidates = anniversary.length ? anniversary : available;
    const picked = candidates[Math.floor(Math.random() * candidates.length)];
    seen.add(picked.id);
    detailId.value = picked.id;
    tab.value = 'browse';
  }

  const hasUnsavedInputs = () => labelForm.value || hasMessageDrafts();
  useLeaveGuard(hasUnsavedInputs, {
    prompt: '当前有未保存的标签或留言，离开将丢弃这些输入。继续吗？',
    onLeave: persist,
    isUnloadDirty: () => pending || hasUnsavedInputs(),
  });
  onMounted(loadDrafts);
  onScopeDispose(() => {
    disposed = true;
    persist();
  });

  return {
    loading: board.loading, error: board.error, refresh: board.refresh,
    busy: computed(() => busy.value || publishing.value),
    tab, query, year, years, labelFilter, sort, showHidden, filtered, page, limit, showMore,
    detailId, detail, labels, labelName, labelCount,
    drafts, draftError, loadDrafts, editor, original, draftStatus, preview, files,
    openEditor, closeEditor, discardDraft, publish, saveAsNew, removeEssay,
    message, appendMessage, toggleLabel, labelForm, editLabel, parentOptions,
    saveLabel, protectedLabel: isHiddenRoot, removeLabel, stats, reread,
  };
}
