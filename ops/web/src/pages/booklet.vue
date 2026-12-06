<script setup>
// 积微 · 打卡页：每日打卡与留言编辑、打卡样式生命周期管理、42 格月历统计与历史检索。

import { ref, computed, watch, onMounted, onUnmounted } from 'vue';
import Card from '../components/Card.vue';
import Placeholder from '../components/Placeholder.vue';
import MoodSelect from '../components/MoodSelect.vue';
import ImagePicker from '../components/ImagePicker.vue';
import { useLeaveGuard, useListLimit } from '../composables.js';
import { confirmAction, toast } from '../store.js';
import { useUserData, clone, imageUrl, moodText } from '../user-data/use-user-data.js';
import { stamp } from '../user-data/sync.js';
import { formatLocalDate, pruneFilesByPaths } from '../utils.js';

function statistics(records) {
  let longest = 0, longestFull = 0, streak = 0, fullStreak = 0, full = 0, previous = '', previousFull = '';
  const complete = (r) => Object.values(r.task_completion).every(Boolean);
  // YYYY-MM-DD 经 Date.parse 统一按 UTC 零点解析，相邻自然日恒差 86400000ms，不受本地夏令时影响。
  const consecutive = (a, b) => Date.parse(b) - Date.parse(a) === 86400000;
  for (const row of [...records].sort((a, b) => a.date.localeCompare(b.date))) {
    streak = consecutive(previous, row.date) ? streak + 1 : 1;
    previous = row.date;
    longest = Math.max(longest, streak);
    if (complete(row)) {
      full++;
      fullStreak = consecutive(previousFull, row.date) ? fullStreak + 1 : 1;
      previousFull = row.date;
      longestFull = Math.max(longestFull, fullStreak);
    }
  }
  return { count: records.length, full, longest, longestFull };
}

const board = useUserData('booklet');
const { data, loading, busy, error, save } = board;
const today = ref(formatLocalDate());
const syncToday = () => {
  const current = formatLocalDate();
  if (today.value !== current) today.value = current;
};
onMounted(() => {
  window.addEventListener('focus', syncToday);
  document.addEventListener('visibilitychange', syncToday);
});
onUnmounted(() => {
  window.removeEventListener('focus', syncToday);
  document.removeEventListener('visibilitychange', syncToday);
});

const tab = ref('today');
const date = ref(today.value);
const form = ref(null);
const dirty = ref(false);
const recordStyle = ref(null);
const recordStyleId = ref(null);
let formCursor = 0;
let styleCursor = 0;
let hasSavedRecord = false;

const styles = computed(() => [...data.value.styles].sort(
  (a, b) => b.start_date.localeCompare(a.start_date)
    || Date.parse(b.updated_at) - Date.parse(a.updated_at)
    || a.id.localeCompare(b.id),
));
const styleForDay = (d, id) => styles.value.find((s) => s.id === id)
  || styles.value.find((s) => s.start_date <= d);

const selectedId = ref('');
const selected = computed(() => styles.value.find((s) => s.id === selectedId.value) || styles.value[0]);
const related = computed(() => data.value.records.filter((r) => r.style_id === selected.value?.id));
const stats = computed(() => statistics(related.value));

function loadRecord() {
  formCursor = board.snapshotCursor();
  const style = styleForDay(date.value, recordStyleId.value);
  recordStyle.value = style ? clone(style) : null;
  const saved = data.value.records.find((r) => r.style_id === style?.id && r.date === date.value);
  hasSavedRecord = !!saved;
  form.value = style
    ? clone(saved || {
        id: crypto.randomUUID(),
        style_id: style.id,
        date: date.value,
        message: '',
        mood: null,
        task_completion: Object.fromEntries(style.tasks.map((t) => [t.id, false])),
      })
    : null;
  dirty.value = false;
}
watch(data, () => { if (!dirty.value) loadRecord(); });

const progress = computed(() => recordStyle.value?.tasks.filter((t) => form.value?.task_completion[t.id]).length || 0);

async function saveRecord() {
  const draft = form.value;
  if (!draft) return;
  const submitted = JSON.stringify(draft);
  const row = JSON.parse(submitted);
  const empty = !row.message.trim() && !row.mood && !Object.values(row.task_completion).some(Boolean);
  if (empty && !hasSavedRecord) {
    dirty.value = false;
    toast('当前没有勾选任务或填写留言', 'warning');
    return;
  }
  row.updated_at = stamp(row);
  // 清空所有勾选与留言视为撤销当日打卡，以 records 墓碑向各端传播删除。
  const payload = empty
    ? { tombstones: [{ collection: 'records', id: row.id, updated_at: row.updated_at }] }
    : { records: [row] };
  if (await save(payload, undefined, { baseCursor: formCursor })) {
    if (form.value === draft) {
      // 提交快照与当前表单一致才重新载入；若保存期间用户继续输入，则保留输入并推进本地时间戳与游标。
      if (JSON.stringify(draft) === submitted) loadRecord();
      else {
        hasSavedRecord = !empty;
        draft.updated_at = row.updated_at;
        formCursor = board.snapshotCursor();
      }
    }
    toast(empty ? '已撤销这一天的打卡' : '打卡已保存', 'success');
  }
}

const creating = ref(false);
const newStyle = ref(null);
const files = new Map();
useLeaveGuard(() => dirty.value || creating.value);

function addTask() {
  if (newStyle.value.tasks.length < 5) {
    newStyle.value.tasks.push({ id: crypto.randomUUID(), title: '', description: '', image: '' });
  }
}

function createStyle() {
  if (creating.value) return;
  if (dirty.value) {
    toast('请先保存打卡或撤销修改，再新建样式', 'warning');
    return;
  }
  syncToday();
  styleCursor = board.snapshotCursor();
  files.clear();
  newStyle.value = {
    id: crypto.randomUUID(),
    start_date: today.value,
    valid_check_in: 0,
    fully_done: 0,
    longest_streak: 0,
    longest_fully_streak: 0,
    tasks: [],
  };
  addTask();
  creating.value = true;
}

async function cancelStyle() {
  const filled = newStyle.value.tasks.some((task) => task.title.trim() || task.description.trim() || task.image);
  if (filled && !await confirmAction('放弃尚未启用的新样式？已填写的内容将丢弃。', { danger: true, force: true })) return;
  creating.value = false;
  newStyle.value = null;
  files.clear();
}

async function saveStyle() {
  if (busy.value || !newStyle.value) return;
  syncToday();
  const draft = newStyle.value;
  draft.start_date = today.value;
  const submitted = JSON.stringify(draft);
  const row = JSON.parse(submitted);
  if (!row.tasks.every((t) => t.title.trim())) {
    toast('请填写每个任务的标题', 'error');
    return;
  }
  // 同一天只允许一套生效样式：将当日已有样式及关联/当日打卡一并写入墓碑，时间戳严格晚于被替换项以满足 LWW。
  const replaced = styles.value.filter((s) => s.start_date === today.value);
  const removed = data.value.records.filter((r) => r.date === today.value || replaced.some((s) => s.id === r.style_id));
  if (
    (replaced.length || removed.length)
    && !await confirmAction(`今天已有 ${replaced.length} 套样式、${removed.length} 条打卡。创建新样式将替换它们，继续吗？`, { danger: true })
  ) return;
  const updated = stamp([...replaced, ...removed].sort((a, b) => Date.parse(b.updated_at) - Date.parse(a.updated_at))[0]);
  row.updated_at = updated;
  const tombstones = [
    ...replaced.map((s) => ({ collection: 'styles', id: s.id, updated_at: updated })),
    ...removed.map((r) => ({ collection: 'records', id: r.id, updated_at: updated })),
  ];
  const attachments = pruneFilesByPaths(files, row.tasks.map((task) => task.image));
  if (await save({ styles: [row], tombstones }, attachments, { baseCursor: styleCursor })) {
    if (newStyle.value === draft) {
      // 若提交期间表单又被修改，不关闭编辑态，重生成 UUID 与基线游标供用户再次提交。
      if (JSON.stringify(draft) === submitted) {
        creating.value = false;
        newStyle.value = null;
        files.clear();
        date.value = today.value;
        recordStyleId.value = null;
        tab.value = 'today';
        loadRecord();
      } else {
        draft.id = crypto.randomUUID();
        styleCursor = board.snapshotCursor();
      }
    }
    toast('新样式已启用', 'success');
  }
}

async function removeStyle() {
  const style = selected.value;
  if (!style) return;
  const baseCursor = board.snapshotCursor();
  const records = related.value;
  if (!await confirmAction(`删除 ${style.start_date} 的样式及其 ${records.length} 条打卡记录？`, { danger: true })) return;
  const latest = [style, ...records].sort((a, b) => Date.parse(b.updated_at) - Date.parse(a.updated_at))[0];
  if (await save({ tombstones: [{ collection: 'styles', id: style.id, updated_at: stamp(latest) }] }, undefined, { baseCursor })) {
    if (!dirty.value) loadRecord();
    toast('样式已删除', 'success');
  }
}

const month = ref(today.value.slice(0, 7));
const taskFilter = ref('');
watch(() => selected.value?.id, () => { taskFilter.value = ''; });
const validMonth = (value) => (/^\d{4}-\d{2}$/.test(value || '') ? value : today.value.slice(0, 7));
// 月历步进与网格均锚定本地正午（T12:00:00），避开夏令时切换日午夜加减天数造成的日期偏移。
function moveMonth(amount) {
  const d = new Date(`${validMonth(month.value)}-01T12:00:00`);
  d.setMonth(d.getMonth() + amount);
  month.value = formatLocalDate(d).slice(0, 7);
}

const calendar = computed(() => {
  const currentMonth = validMonth(month.value);
  const first = new Date(`${currentMonth}-01T12:00:00`);
  // 将周日为 0 的 getDay() 转为周一首列偏移（0=周一…6=周日），固定渲染 6 周 × 7 列 = 42 格。
  const offset = (first.getDay() + 6) % 7;
  const byDate = new Map(related.value.map((record) => [record.date, record]));
  return Array.from({ length: 42 }, (_, i) => {
    const d = new Date(first);
    d.setDate(i - offset + 1);
    const key = formatLocalDate(d);
    const record = byDate.get(key);
    const checked = record && (taskFilter.value ? !!record.task_completion[taskFilter.value] : Object.values(record.task_completion).every(Boolean));
    return { date: key, number: d.getDate(), outside: key.slice(0, 7) !== currentMonth, record, checked };
  });
});

const historyQuery = ref('');
const historyStyle = ref('');
const { limit, reset: resetHistoryLimit, showMore } = useListLimit(30);
const history = computed(() => data.value.records
  .filter((r) => (!historyStyle.value || r.style_id === historyStyle.value)
    && (!historyQuery.value || r.message.toLowerCase().includes(historyQuery.value.toLowerCase())))
  .sort((a, b) => b.date.localeCompare(a.date)));
watch([historyQuery, historyStyle], resetHistoryLimit);
const visibleHistory = computed(() => history.value.slice(0, limit.value));
const styleName = (id) => styles.value.find((s) => s.id === id)?.start_date || '已删除样式';
const doneCount = (r) => Object.values(r.task_completion).filter(Boolean).length;
const historyMeta = (r) => [
  `样式 ${styleName(r.style_id)}`,
  `${doneCount(r)} / ${Object.keys(r.task_completion).length} 项`,
  moodText(r.mood),
].filter(Boolean).join(' · ');

async function openDay(value, styleId = null) {
  syncToday();
  if (!value || value > today.value) return;
  if (value === date.value && styleForDay(value, styleId)?.id === recordStyle.value?.id) {
    recordStyleId.value = styleId;
    tab.value = 'today';
    return;
  }
  if (dirty.value && !await confirmAction('切换日期将丢弃这一天尚未保存的输入，继续吗？', { danger: true, force: true })) return;
  recordStyleId.value = styleId;
  date.value = value;
  tab.value = 'today';
  loadRecord();
}

async function changeDate(event) {
  const input = event.target;
  await openDay(input.value);
  input.value = date.value;
}

const refresh = async () => {
  await board.refresh();
  if (!dirty.value) loadRecord();
};

const syncForStyle = async () => {
  await board.refresh();
  if (!error.value) {
    styleCursor = board.snapshotCursor();
    toast('已同步最新数据，可重新启用样式', 'info');
  }
};

async function discardRecord() {
  if (!dirty.value || !await confirmAction('撤销尚未保存的打卡修改，恢复已保存的内容？', { danger: true, force: true })) return;
  await board.refresh();
  if (!error.value) loadRecord();
}
</script>

<template>
  <div class="user-page">
    <div class="row between user-toolbar">
      <span class="muted">把日常的小事，积成看得见的变化。</span>
      <div class="row" v-if="!creating">
        <button :disabled="loading || busy" @click="refresh">刷新</button>
        <button class="primary" :disabled="loading || busy" @click="createStyle">新建样式</button>
      </div>
      <div class="row" v-else>
        <button :disabled="loading || busy" @click="syncForStyle">刷新基线</button>
      </div>
    </div>
    <Placeholder v-if="error" :error="error" />
    <div class="tabs" v-if="!creating">
      <button :class="{ active: tab === 'today' }" @click="tab = 'today'">每日打卡</button>
      <button :class="{ active: tab === 'overview' }" @click="tab = 'overview'">样式与日历</button>
      <button :class="{ active: tab === 'history' }" @click="tab = 'history'">历史记录</button>
    </div>
    <Placeholder v-if="loading && !styles.length" text="正在加载积微…" />
    <Card v-if="creating" title="新建打卡样式">
      <form class="col" @submit.prevent="saveStyle">
        <p class="muted small">从今天开始生效，保留过去样式和历史记录。每套样式包含 1 至 5 个任务。</p>
        <div v-for="(task, i) in newStyle.tasks" :key="task.id" class="user-task-editor col">
          <div class="row between">
            <strong>任务 {{ i + 1 }}</strong>
            <button type="button" class="sm danger" :disabled="newStyle.tasks.length === 1" @click="newStyle.tasks.splice(i, 1)">移除任务</button>
          </div>
          <label class="field">
            标题
            <input v-model="task.title" required maxlength="120" />
          </label>
          <label class="field">
            说明
            <textarea v-model="task.description" rows="2"></textarea>
          </label>
          <ImagePicker :images="task.image ? [task.image] : []" :files="files" module="booklet" :max="1" @update:images="task.image = $event[0] || ''" @file="files.set($event.name, $event.file)" />
        </div>
        <div class="row">
          <button type="button" :disabled="newStyle.tasks.length >= 5" @click="addTask">添加任务</button>
          <span class="grow"></span>
          <button type="button" :disabled="busy" @click="cancelStyle">取消</button>
          <button class="primary" :disabled="busy">{{ busy ? '保存中…' : '启用样式' }}</button>
        </div>
      </form>
    </Card>
    <template v-else-if="tab === 'today'">
      <Card title="每日打卡">
        <template #actions>
          <input type="date" aria-label="打卡日期" :value="date" :max="today" @change="changeDate" />
          <button class="sm" @click="openDay(today)">今天</button>
        </template>
        <Placeholder v-if="!recordStyle" text="这一天还没有打卡样式。点击「新建样式」开始今天的积微。" />
        <form v-else-if="form" class="col" @submit.prevent="saveRecord" @input="dirty = true" @change="dirty = true">
          <div class="row between">
            <span class="muted small">样式始于 {{ recordStyle.start_date }}</span>
            <strong>{{ progress }} / {{ recordStyle.tasks.length }} 项完成</strong>
          </div>
          <label v-for="task in recordStyle.tasks" :key="task.id" class="user-check-task">
            <input type="checkbox" v-model="form.task_completion[task.id]" />
            <span>
              <strong>{{ task.title }}</strong>
              <span v-if="task.description" class="user-task-description">{{ task.description }}</span>
              <a v-if="task.image" :href="imageUrl(task.image)" target="_blank" rel="noopener" @click.stop>
                <img :src="imageUrl(task.image)" loading="lazy" alt="任务图片" />
              </a>
            </span>
          </label>
          <label class="field">
            这一天的留言
            <textarea v-model="form.message" rows="4" placeholder="记录做了什么、当下的感受…"></textarea>
          </label>
          <div class="row">
            <MoodSelect v-model="form.mood" />
            <span class="grow"></span>
            <span class="small muted" v-if="dirty">有未保存的修改</span>
            <button type="button" :disabled="!dirty || busy || loading" @click="discardRecord">撤销修改</button>
            <button class="primary" :disabled="busy || loading">{{ busy ? '保存中…' : '保存打卡' }}</button>
          </div>
        </form>
      </Card>
    </template>
    <template v-else-if="tab === 'overview'">
      <Card title="样式总览">
        <template #actions>
          <select aria-label="查看样式" v-model="selectedId">
            <option value="">最新样式</option>
            <option v-for="s in styles" :key="s.id" :value="s.id">{{ s.start_date }} · {{ s.tasks.map((t) => t.title).join(' / ') }}</option>
          </select>
        </template>
        <Placeholder v-if="!selected" text="还没有打卡样式" />
        <template v-else>
          <div class="user-stats">
            <div><strong>{{ stats.count }}</strong><span>有效打卡</span></div>
            <div><strong>{{ stats.full }}</strong><span>全部完成</span></div>
            <div><strong>{{ stats.longest }}</strong><span>最长连续天数</span></div>
            <div><strong>{{ stats.longestFull }}</strong><span>最长连续全完成</span></div>
          </div>
          <div class="row">
            <span v-for="task in selected.tasks" :key="task.id" class="badge">{{ task.title }}</span>
            <span class="grow"></span>
            <button class="sm danger" :disabled="busy" @click="removeStyle">删除此样式</button>
          </div>
        </template>
      </Card>
      <Card v-if="selected" title="打卡日历">
        <template #actions>
          <button class="sm" @click="moveMonth(-1)">上月</button>
          <input type="month" aria-label="日历月份" v-model="month" />
          <button class="sm" @click="moveMonth(1)">下月</button>
          <select aria-label="任务筛选" v-model="taskFilter">
            <option value="">全部任务</option>
            <option v-for="t in selected.tasks" :key="t.id" :value="t.id">{{ t.title }}</option>
          </select>
        </template>
        <div class="user-calendar">
          <span v-for="w in ['一', '二', '三', '四', '五', '六', '日']" :key="w" class="muted small">{{ w }}</span>
          <button
            v-for="d in calendar"
            :key="d.date"
            :class="{ outside: d.outside, checked: d.checked, partial: d.record && !d.checked, today: d.date === today }"
            :disabled="d.date > today"
            :title="d.date + (d.record?.message ? ' · ' + d.record.message : '')"
            @click="openDay(d.date, d.record?.style_id)"
          >{{ d.number }}</button>
        </div>
        <p class="small muted">实色表示完成，浅色表示已有记录；点击日期查看或补记。</p>
      </Card>
    </template>
    <Card v-else title="历史记录">
      <template #actions>
        <select aria-label="历史样式筛选" v-model="historyStyle">
          <option value="">全部样式</option>
          <option v-for="s in styles" :key="s.id" :value="s.id">{{ s.start_date }}</option>
        </select>
        <input aria-label="搜索留言" v-model="historyQuery" placeholder="搜索留言" />
      </template>
      <Placeholder v-if="!history.length" text="没有匹配的打卡记录" />
      <div v-for="r in visibleHistory" :key="r.id" class="user-entry">
        <div class="row between">
          <button class="ghost sm" @click="openDay(r.date, r.style_id)">{{ r.date }}</button>
          <span class="muted small">{{ historyMeta(r) }}</span>
        </div>
        <p v-if="r.message" class="user-prose">{{ r.message }}</p>
      </div>
      <button v-if="limit < history.length" @click="showMore">加载更多（{{ history.length - limit }}）</button>
    </Card>
  </div>
</template>
