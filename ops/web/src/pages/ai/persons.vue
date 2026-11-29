<script setup>
import { ref, computed, onMounted } from 'vue';
import { useSelection } from '../../selection.js';
import { useApi } from '../../api.js';
import { useAction, useLatest } from '../../composables.js';
import { toast, confirmAction } from '../../store.js';
import Card from '../../components/Card.vue';
import Placeholder from '../../components/Placeholder.vue';
import MediaTile from '../../components/MediaTile.vue';
import { num, thumbUrl } from './shared.js';

const PAGE_SIZE = 60;
const FACE_PAGE_SIZE = 200;

defineProps({ aiDisabled: { type: Boolean, default: false } });

const api = useApi();
const { busy, run } = useAction(api);
const listReq = useLatest();
const faceReq = useLatest();

const persons = ref([]);
const shown = ref(PAGE_SIZE);
const error = ref('');
const loading = ref(false);
const { selected, ids: selectedIds, toggle, retain } = useSelection();
const mergeTarget = ref('');
const editingId = ref('');
const editName = ref('');
const facesOf = ref('');
const faces = ref([]);
const faceTotal = ref(0);
const faceError = ref('');
const faceLoading = ref(false);
const { selected: faceSelected, toggle: toggleFace, isSelected: isFaceSelected } = useSelection();
const moveTarget = ref('');

const closeFaces = () => {
  faceReq.cancel();
  faceLoading.value = false;
  facesOf.value = '';
  faces.value = [];
  faceTotal.value = 0;
  faceSelected.value = [];
  moveTarget.value = '';
  faceError.value = '';
};

const load = async () => {
  if (api.signal.aborted) return;
  const controller = listReq.next();
  loading.value = true;
  try {
    const data = await api.get('/API/ai/persons', { signal: controller.signal });
    if (controller.signal.aborted) return;
    persons.value = Array.isArray(data?.persons) ? data.persons : [];
    error.value = '';
    retain(persons.value.map((item) => item.id));
    if (!selected.value.includes(mergeTarget.value)) mergeTarget.value = selected.value[0] || '';
    if (facesOf.value && !persons.value.some((item) => item.id === facesOf.value)) closeFaces();
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return;
    error.value = err.message;
  } finally {
    if (!controller.signal.aborted) loading.value = false;
  }
};

onMounted(load);

const cards = computed(() => persons.value.map((person) => ({
  id: person.id || '',
  name: person.name || '',
  displayName: person.name || '未命名',
  faceCount: num(person.face_count),
  caption: `${person.name || '未命名'} · ${num(person.face_count)} 张`,
  thumb: thumbUrl(person.cover_media_id),
})));

const visibleCards = computed(() => cards.value.slice(0, shown.value));
const selectedCards = computed(() => cards.value.filter((item) => selectedIds.value.has(item.id)));
const mergeOptions = computed(() => selectedCards.value.map((item) => ({
  id: item.id,
  label: `${item.displayName}（${item.faceCount} 张）`,
})));
const otherPersons = computed(() => cards.value
  .filter((item) => item.id !== facesOf.value)
  .map((item) => ({ id: item.id, label: `${item.displayName}（${item.faceCount} 张）` })));

const editingCard = computed(() => cards.value.find((item) => item.id === editingId.value) || null);
const facesOwner = computed(() => cards.value.find((item) => item.id === facesOf.value) || null);
const faceHasMore = computed(() => faces.value.length < faceTotal.value);

const faceCards = computed(() => faces.value.map((face) => ({
  id: face.id || '',
  thumb: thumbUrl(face.media_id),
  caption: face.id ? String(face.id).slice(0, 8) : '',
  detail: `质量 ${num(face.quality).toFixed(2)} · 检测 ${num(face.det_score).toFixed(2)}`,
  selected: isFaceSelected(face.id),
})));

const toggleSelect = (id) => {
  toggle(id);
  if (mergeOptions.value.length && mergeOptions.value.every((item) => item.id !== mergeTarget.value)) {
    mergeTarget.value = mergeOptions.value[0].id;
  }
};

const clearSelection = () => {
  selected.value = [];
  mergeTarget.value = '';
};

const startRename = (card) => {
  editingId.value = card.id;
  editName.value = card.name;
};

const cancelRename = () => {
  editingId.value = '';
  editName.value = '';
};

const saveRename = () => {
  const id = editingId.value;
  if (!id) return;
  return run(async () => {
    await api.patch('/API/ai/persons/' + id, { name: editName.value });
    toast('已更新人物名称', 'success');
    cancelRename();
    await load();
  }, '命名失败');
};

const removePerson = async (card) => {
  const ok = await confirmAction(
    `删除「${card.displayName}」分组？\n分组内的人脸会回到未分配状态，媒体文件与标签不受影响。`,
    { title: '确认删除人物分组', danger: true },
  );
  if (!ok) return;
  await run(async () => {
    await api.del('/API/ai/persons/' + card.id);
    toast('已删除分组', 'success');
    if (facesOf.value === card.id) closeFaces();
    await load();
  }, '删除失败');
};

const mergeSelected = () => {
  const sources = selectedCards.value.map((item) => item.id).filter((id) => id !== mergeTarget.value);
  if (!mergeTarget.value || !sources.length) {
    toast('请选择至少两个分组并指定合并目标', 'error');
    return;
  }
  return run(async () => {
    const data = await api.post('/API/ai/persons/merge', {
      source_ids: sources,
      target_id: mergeTarget.value,
    });
    toast(`已合并 ${num(data?.moved_faces)} 张人脸`, 'success');
    clearSelection();
    await load();
  }, '合并失败');
};

const recluster = async (reset) => {
  if (reset) {
    const ok = await confirmAction(
      '重新聚类会清空全部分组：现有人物分组与人工命名都会被删除，随后按人脸特征重新分组。\n如果只是想归并新的人脸，请使用「增量聚类」。',
      { title: '确认清空并重新聚类', danger: true },
    );
    if (!ok) return;
  }
  await run(async () => {
    toast('正在聚类，请稍候…', 'info');
    const data = await api.post('/API/ai/recluster', { reset: !!reset }, { timeoutMs: 1800000 });
    toast(
      `聚类完成：归入 ${num(data?.assigned)} 张，新建 ${num(data?.new_person)} 组，暂未成组 ${num(data?.pending)} 张`,
      'success',
    );
    clearSelection();
    closeFaces();
    await load();
  }, '聚类失败');
};

const loadFaces = async (card, more = false) => {
  if (more && (faceLoading.value || !faceHasMore.value)) return;
  const controller = faceReq.next();
  const offset = more ? faces.value.length : 0;
  if (!more) {
    facesOf.value = card.id;
    faces.value = [];
    faceTotal.value = 0;
    faceSelected.value = [];
    moveTarget.value = '';
  }
  faceError.value = '';
  faceLoading.value = true;
  try {
    const data = await api.get(
      `/API/ai/persons/${card.id}/faces?limit=${FACE_PAGE_SIZE}&offset=${offset}`,
      { signal: controller.signal },
    );
    if (controller.signal.aborted) return;
    const page = Array.isArray(data?.faces) ? data.faces : [];
    faces.value = more ? faces.value.concat(page) : page;
    faceTotal.value = num(data?.total);
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return;
    faceError.value = err.message;
  } finally {
    if (!controller.signal.aborted) faceLoading.value = false;
  }
};

const assignFaces = (personId) => {
  const ids = faceSelected.value.slice();
  if (!ids.length) return;
  return run(async () => {
    await api.post('/API/ai/faces/assign', { face_ids: ids, person_id: personId });
    toast(personId ? '已移动到所选分组' : '已移出分组', 'success');
    faceSelected.value = [];
    const ownerId = facesOf.value;
    await load();
    const owner = cards.value.find((item) => item.id === ownerId);
    if (owner) await loadFaces(owner);
    else closeFaces();
  }, '纠正失败');
};
</script>

<template>
  <div>
    <Card title="人物分组">
      <template #actions>
        <span class="small muted" v-if="loading">加载中…</span>
        <span class="small muted" v-if="cards.length">共 {{ cards.length }} 组</span>
        <button class="ghost sm" :disabled="busy" @click="load()">刷新</button>
        <button class="ghost sm" :disabled="busy" @click="recluster(false)">增量聚类（保留现有人物）</button>
        <button class="danger sm" :disabled="busy" @click="recluster(true)">重新聚类（清空分组）</button>
      </template>

      <div class="small muted">
        点击卡片选中后可将多个分组合并；增量聚类只处理尚未归属的人脸，不影响已命名的人物；重新聚类会清空全部分组。
      </div>
      <div class="small warning" v-if="aiDisabled">
        AI 处理层已通过 AI_ENABLED=false 关闭，分组接口可能不可用。
      </div>

      <div class="row" style="margin: 10px 0" v-if="selectedCards.length >= 2">
        <span class="small">合并到</span>
        <select v-model="mergeTarget" style="min-width: 200px">
          <option v-for="item in mergeOptions" :key="item.id" :value="item.id">{{ item.label }}</option>
        </select>
        <button class="primary sm" :disabled="busy" @click="mergeSelected()">合并所选 {{ selectedCards.length }} 组</button>
        <button class="ghost sm" @click="clearSelection()">取消选择</button>
      </div>

      <div class="row" style="margin: 10px 0" v-if="editingCard">
        <span class="small">命名「{{ editingCard.displayName }}」</span>
        <input v-model="editName" placeholder="例如：家人 / 朋友 / 昵称" style="min-width: 220px" @keyup.enter="saveRename()" />
        <button class="primary sm" :disabled="busy" @click="saveRename()">保存</button>
        <button class="ghost sm" @click="cancelRename()">取消</button>
        <span class="small muted">留空保存即清除名称</span>
      </div>

      <Placeholder v-if="error" :error="'获取 /API/ai/persons 失败: ' + error" />
      <Placeholder v-else-if="!cards.length" text="暂无人物分组：请先处理人脸能力，再执行增量聚类" />
      <div class="media-grid" v-else>
        <div class="col" v-for="card in visibleCards" :key="card.id">
          <MediaTile :src="card.thumb" :caption="card.caption" :selected="selectedIds.has(card.id)" @click="toggleSelect(card.id)" />
          <div class="row">
            <button class="ghost sm" :disabled="busy" @click="startRename(card)">命名</button>
            <button class="ghost sm" :disabled="busy" @click="loadFaces(card)">人脸 {{ card.faceCount }}</button>
            <button class="danger sm" :disabled="busy" @click="removePerson(card)">删除</button>
          </div>
        </div>
      </div>
      <button v-if="!error && visibleCards.length < cards.length" class="ghost sm mt-sm" @click="shown += PAGE_SIZE">
        加载更多（{{ visibleCards.length }} / {{ cards.length }}）
      </button>
    </Card>

    <Card v-if="facesOf" :title="'「' + (facesOwner ? facesOwner.displayName : facesOf) + '」的人脸'">
      <template #actions>
        <span class="small muted" v-if="faceLoading">加载中…</span>
        <span class="small muted">已加载 {{ faceCards.length }} / 共 {{ faceTotal }} 张</span>
        <button class="ghost sm" @click="closeFaces()">关闭</button>
      </template>

      <Placeholder v-if="faceError" :error="'获取人脸失败: ' + faceError" />
      <Placeholder v-else-if="!faceCards.length && !faceLoading" text="该分组暂无已归属的人脸" />
      <template v-else>
        <div class="row mb-sm">
          <span class="small muted">已选 {{ faceSelected.length }} 张</span>
          <button class="ghost sm" :disabled="busy || !faceSelected.length" @click="assignFaces(null)">移出分组</button>
          <span class="small">移到</span>
          <select v-model="moveTarget" style="min-width: 180px">
            <option value="">选择分组…</option>
            <option v-for="item in otherPersons" :key="item.id" :value="item.id">{{ item.label }}</option>
          </select>
          <button
            class="primary sm"
            :disabled="busy || !faceSelected.length || !moveTarget"
            @click="assignFaces(moveTarget)"
          >应用</button>
        </div>
        <div class="media-grid">
          <div class="col" v-for="face in faceCards" :key="face.id">
            <MediaTile :src="face.thumb" :caption="face.caption" :selected="face.selected" @click="toggleFace(face.id)" />
            <div class="small muted">{{ face.detail }}</div>
          </div>
        </div>
        <div class="pager" v-if="faceHasMore && facesOwner">
          <button class="ghost sm" :disabled="faceLoading" @click="loadFaces(facesOwner, true)">
            {{ faceLoading ? '加载中…' : `加载更多（${faceCards.length} / ${faceTotal}）` }}
          </button>
        </div>
      </template>
    </Card>
  </div>
</template>
