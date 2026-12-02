<script setup>
// 近重复媒体排查页：按 pHash 汉明距离分组展示变体图片，支持原图预览、目录定位、保留排除与单选软删除。

import { ref, computed } from 'vue';
import { useSelection } from '../../selection.js';
import { useApi } from '../../api.js';
import { useAction, useLatest } from '../../composables.js';
import { toast, confirmAction } from '../../store.js';
import Card from '../../components/Card.vue';
import Placeholder from '../../components/Placeholder.vue';
import MediaTile from '../../components/MediaTile.vue';
import { galleryAssetUrl, mediaDisplayName, num, revealMedia, thumbUrl } from './shared.js';

const PREVIEW_COUNT = 8;
const GROUP_BATCH = 20;

defineProps({ aiDisabled: { type: Boolean, default: false } });

const api = useApi();
const { busy, run } = useAction(api);
const scanReq = useLatest();
const ignoredReq = useLatest();

const loaded = ref(false);
const loading = ref(false);
const error = ref('');
const groups = ref([]);
const expandedKeys = ref(new Set());
const ignoredTotal = ref(0);
const maxDistance = ref(4);
const { selected, toggle, isSelected, retain } = useSelection();
const showIgnored = ref(false);
const ignoredItems = ref([]);
const ignoredError = ref('');
const ignoredLoading = ref(false);
const shownGroups = ref(GROUP_BATCH);

const selectedInGroup = (group) => (group.allItems || group.items || [])
  .filter((item) => isSelected(item.id))
  .map((item) => item.id);

const toggleExpand = (key) => {
  const next = new Set(expandedKeys.value);
  if (next.has(key)) next.delete(key);
  else next.add(key);
  expandedKeys.value = next;
};

const load = async () => {
  const controller = scanReq.next();
  loaded.value = true;
  loading.value = true;
  error.value = '';
  try {
    const distance = Math.min(4, Math.max(1, num(maxDistance.value) || 4));
    const data = await api.get(
      `/API/ai/duplicates?max_distance=${distance}&min_group=2`,
      { signal: controller.signal, timeoutMs: 600000 },
    );
    if (controller.signal.aborted) return;
    const list = Array.isArray(data?.groups) ? data.groups : [];
    groups.value = list.map((group, idx) => {
      const ids = Array.isArray(group.media_ids) ? group.media_ids : [];
      const files = Array.isArray(group.files) ? group.files : [];
      return {
        key: ids[0] || String(idx),
        distance: num(group.distance),
        items: ids.map((id, index) => ({
          id,
          file: files[index] || '',
          name: mediaDisplayName({ file_path: files[index], id }),
          thumb: thumbUrl(id),
        })),
      };
    });
    expandedKeys.value = new Set();
    ignoredTotal.value = num(data?.ignored_total);
    shownGroups.value = GROUP_BATCH;
    retain(groups.value.flatMap((group) => group.items.map((item) => item.id)));
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return;
    error.value = err.message;
    groups.value = [];
    ignoredTotal.value = 0;
  } finally {
    if (!controller.signal.aborted) loading.value = false;
  }
};

const markDeleted = async (ids) => {
  if (!ids.length) return;
  const ok = await confirmAction(
    `把选中的 ${ids.length} 张媒体标记为软删除？\n`
    + '文件仍在磁盘上，可在「已删除」页取消该标记；真正落盘删除请走「任务中心」的「媒体库维护 → 执行媒体变更」。',
    { title: '确认标记软删除', danger: true },
  );
  if (!ok) return;
  await run(async () => {
    // 必须走 /media/selected 而非 /media：仅改显式选中的 ID，禁止连带删除同捆绑组其余成员，
    // 且服务端会校验 duplicate_ignores 保护已“保留”项，触发任一冲突均返回 HTTP 409。
    const data = await api.patch('/API/gallery/media/selected', { media_ids: ids, is_deleted: true });
    const count = Array.isArray(data?.media_assets) ? data.media_assets.length : 0;
    toast(`已标记软删除 ${count} 张（可在「已删除」页取消）`, 'success');
    selected.value = selected.value.filter((id) => !ids.includes(id));
    await load();
  }, '标记失败');
};

const markIgnored = (ids) => {
  if (!ids.length) return;
  return run(async () => {
    const data = await api.post('/API/ai/duplicates/ignore', { media_ids: ids });
    toast(`已保留 ${ids.length} 张（共 ${num(data?.total)} 张）`, 'success');
    selected.value = selected.value.filter((id) => !ids.includes(id));
    await load();
    if (showIgnored.value) await loadIgnored();
  }, '标记失败');
};

const revealSelected = (group) => {
  const list = group.allItems || group.items || [];
  const item = list.find((entry) => isSelected(entry.id) && entry.file);
  if (!item) {
    toast('请先选中一张带路径的媒体', 'error');
    return;
  }
  revealMedia(item.file, api);
};

const loadIgnored = async () => {
  const controller = ignoredReq.next();
  showIgnored.value = true;
  ignoredLoading.value = true;
  ignoredError.value = '';
  try {
    const data = await api.get('/API/ai/duplicates/ignored', { signal: controller.signal, timeoutMs: 600000 });
    if (controller.signal.aborted) return;
    ignoredItems.value = (Array.isArray(data?.media_assets) ? data.media_assets : []).map((item) => ({
      id: item.id || '',
      name: mediaDisplayName(item),
      filePath: item.file_path || '',
      thumb: thumbUrl(item.id),
    }));
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return;
    ignoredError.value = err.message;
    ignoredItems.value = [];
  } finally {
    if (!controller.signal.aborted) ignoredLoading.value = false;
  }
};

const restoreIgnored = (ids) => {
  if (!ids.length) return;
  return run(async () => {
    await api.post('/API/ai/duplicates/unignore', { media_ids: ids });
    toast(`已恢复 ${ids.length} 张的推荐资格`, 'success');
    await load();
    await loadIgnored();
  }, '恢复失败');
};

const groupCards = computed(() => groups.value.map((group, index) => {
  const chosen = selectedInGroup(group);
  const first = group.items.find((item) => item.id === chosen[0]);
  const expanded = expandedKeys.value.has(group.key);
  return {
    key: group.key,
    index: index + 1,
    distance: group.distance,
    count: group.items.length,
    allItems: group.items,
    items: expanded ? group.items : group.items.slice(0, PREVIEW_COUNT),
    hiddenCount: Math.max(0, group.items.length - PREVIEW_COUNT),
    expanded,
    selectedCount: chosen.length,
    preview: first ? galleryAssetUrl(first.id, 'file') : '',
  };
}));

const visibleGroupCards = computed(() => groupCards.value.slice(0, shownGroups.value));
const hiddenGroupCount = computed(() => Math.max(0, groupCards.value.length - visibleGroupCards.value.length));
const ignoredIds = computed(() => ignoredItems.value.map((item) => item.id));
</script>

<template>
  <div>
    <Card title="近重复分组（pHash）">
      <template #actions>
        <span class="small muted" v-if="loading">计算中…</span>
        <span class="small muted" v-if="loaded && !loading">共 {{ groupCards.length }} 组</span>
        <button v-if="ignoredTotal > 0" class="ghost sm" :disabled="busy" @click="loadIgnored()">已保留 {{ ignoredTotal }} 张</button>
        <label class="field" style="min-width: 150px">
          最大差异位数（1-4）
          <input type="number" min="1" max="4" v-model.number="maxDistance" />
        </label>
        <button class="primary sm" :disabled="busy" @click="load()">
          {{ loaded ? '重新计算' : '计算近重复分组' }}
        </button>
      </template>

      <div class="small muted">
        汉明距离不超过设定值的图片会被归为一组，可识别同一张图的缩放、转码、加水印等变体。
        「标记删除」只处理所选文件，可在「已删除」页恢复。「保留」会将所选图片排除在近重复和低价值推荐之外。
      </div>
      <div class="small warning" v-if="aiDisabled">
        AI 处理层已通过 AI_ENABLED=false 关闭，近重复接口可能不可用。
      </div>

      <Placeholder v-if="error" :error="'获取 /API/ai/duplicates 失败: ' + error" />
      <Placeholder v-else-if="!loaded" text="点击「计算近重复分组」开始（全量扫描，需要一些时间）" />
      <Placeholder v-else-if="!groupCards.length" text="未发现近重复图片" />
      <div class="col" v-else style="gap: 12px">
        <div v-for="group in visibleGroupCards" :key="group.key" style="border-top: 1px solid var(--surface-variant); padding-top: 10px">
          <div class="row between">
            <span class="small">
              第 {{ group.index }} 组 · {{ group.count }} 张 · 最大差异 {{ group.distance }} 位
              <span class="muted"> · 组内已选 {{ group.selectedCount }} 张</span>
            </span>
            <span class="row">
              <button v-if="group.hiddenCount" class="ghost sm" @click="toggleExpand(group.key)">
                {{ group.expanded ? '收起' : `展开全部 ${group.count} 张` }}
              </button>
              <a
                v-if="group.preview"
                class="badge primary"
                style="text-decoration: none"
                :href="group.preview"
                target="_blank"
                rel="noopener noreferrer"
              >预览所选</a>
              <button class="ghost sm" :disabled="busy || loading || !group.selectedCount" @click="revealSelected(group)">打开所在目录</button>
              <button class="ghost sm" :disabled="busy || loading || !group.selectedCount" @click="markIgnored(selectedInGroup(group))">保留</button>
              <button class="danger sm" :disabled="busy || loading || !group.selectedCount" @click="markDeleted(selectedInGroup(group))">标记删除</button>
            </span>
          </div>
          <div :class="{ 'scroll-panel': group.expanded }" class="mt-sm">
            <div class="media-grid compact">
              <MediaTile
                v-for="item in group.items"
                :key="item.id"
                :src="item.thumb"
                :caption="item.name"
                :selected="isSelected(item.id)"
                @click="toggle(item.id)"
              />
            </div>
          </div>
        </div>

        <div class="pager" v-if="hiddenGroupCount">
          <button class="ghost sm" :disabled="loading" @click="shownGroups += GROUP_BATCH">
            显示更多分组（还有 {{ hiddenGroupCount }} 组）
          </button>
          <span class="small muted">已显示 {{ visibleGroupCards.length }} / {{ groupCards.length }} 组</span>
        </div>
      </div>
    </Card>

    <Card v-if="showIgnored" title="已保留">
      <template #actions>
        <span class="small muted" v-if="ignoredLoading">加载中…</span>
        <button class="ghost sm" @click="showIgnored = false">关闭</button>
      </template>
      <Placeholder v-if="ignoredError" :error="'获取失败: ' + ignoredError" />
      <Placeholder v-else-if="!ignoredItems.length && !ignoredLoading" text="暂无记录" />
      <template v-else>
        <div class="row">
          <button class="ghost sm" :disabled="busy || ignoredLoading || !ignoredIds.length" @click="restoreIgnored(ignoredIds)">全部恢复</button>
          <span class="small muted">共 {{ ignoredItems.length }} 条</span>
        </div>
        <div class="scroll-panel tall mt-sm">
          <table class="data">
            <tbody>
              <tr v-for="item in ignoredItems" :key="item.id">
                <td style="width: 80px"><img :src="item.thumb" alt="" loading="lazy" style="width: 64px; border-radius: 4px" /></td>
                <td>
                  {{ item.name }}
                  <div class="small muted mono">{{ item.filePath }}</div>
                </td>
                <td class="row">
                  <button class="ghost sm" :disabled="busy || ignoredLoading" @click="restoreIgnored([item.id])">恢复</button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </template>
    </Card>
  </div>
</template>
