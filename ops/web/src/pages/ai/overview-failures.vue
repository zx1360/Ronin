<script setup>
import { ref, computed, onMounted } from 'vue';
import { useSelection } from '../../selection.js';
import { useApi } from '../../api.js';
import { useLatest } from '../../composables.js';
import { toast, confirmAction } from '../../store.js';
import Placeholder from '../../components/Placeholder.vue';
import MediaTile from '../../components/MediaTile.vue';
import { formatTime } from '../../utils.js';
import { baseName, num, revealMedia, thumbUrl } from './shared.js';

const FAILURE_PAGE_SIZE = 60;

const props = defineProps({
  capability: { type: String, required: true },
  label: { type: String, required: true },
  busy: { type: Boolean, default: false },
  run: { type: Function, required: true },
});
defineEmits(['close']);

const api = useApi();
const req = useLatest();
const failures = ref([]);
const failureTotal = ref(0);
const failureError = ref('');
const failureLoading = ref(false);
const {
  selected: failureSelected, toggle: toggleFailure, isSelected: isFailureSelected,
  selectAll: select, clear: clearFailureSelection, retain,
} = useSelection();

const failureHasMore = computed(() => failures.value.length < failureTotal.value);

const loadFailures = async (more) => {
  if (api.signal.aborted) return;
  if (more && (failureLoading.value || !failureHasMore.value)) return;
  const controller = req.next();
  failureLoading.value = true;
  failureError.value = '';
  const offset = more ? failures.value.length : 0;
  try {
    const data = await api.get(
      `/API/ai/failures?capability=${encodeURIComponent(props.capability)}&limit=${FAILURE_PAGE_SIZE}&offset=${offset}`,
      { signal: controller.signal },
    );
    if (controller.signal.aborted) return;
    const page = (Array.isArray(data?.failures) ? data.failures : []).map((item) => ({
      mediaId: item.media_id || '',
      name: baseName(item.file_path) || String(item.media_id || '').slice(0, 8),
      filePath: item.file_path || '',
      attempts: num(item.attempts),
      lastError: item.last_error || '',
      updated: formatTime(item.updated_at, false),
      thumb: item.thumb_path ? thumbUrl(item.media_id) : '',
      isDeleted: item.is_deleted === true,
    }));
    failures.value = more ? failures.value.concat(page) : page;
    failureTotal.value = num(data?.total);
    retain(failures.value.map((item) => item.mediaId));
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return;
    failureError.value = err.message;
  } finally {
    if (!controller.signal.aborted) failureLoading.value = false;
  }
};

const selectAllFailures = () => select(failures.value.map((item) => item.mediaId));

const softDeleteFailures = async (ids) => {
  if (!ids.length) return;
  const ok = await confirmAction(
    `将把选中的 ${ids.length} 个文件标记为软删除（只改数据库标记，磁盘文件仍在，可在「已删除」页恢复）。`,
    { title: '确认标记软删除', danger: true },
  );
  if (!ok || api.signal.aborted) return;
  await props.run('', async () => {
    await api.patch('/API/gallery/media', { media_ids: ids, is_deleted: true });
    toast(`已标记软删除 ${ids.length} 个文件`, 'success');
    clearFailureSelection();
    await loadFailures(false);
  });
};

onMounted(() => loadFailures(false));
</script>

<template>
  <div>
    <div class="row between">
      <span class="small muted">
        处理失败的媒体清单（{{ label }}）· 每批最多 {{ FAILURE_PAGE_SIZE }} 条 ·
        已加载 {{ failures.length }} / 共 {{ failureTotal }} 项
      </span>
      <span class="row">
        <button class="ghost sm" :disabled="failureLoading" @click="loadFailures(false)">刷新</button>
        <button class="ghost sm" @click="$emit('close')">关闭</button>
      </span>
    </div>

    <Placeholder v-if="failureError" :error="'获取 /API/ai/failures 失败: ' + failureError" />
    <Placeholder v-else-if="failureLoading && !failures.length" text="正在读取失败项…" />
    <Placeholder v-else-if="!failures.length" text="没有失败项" />
    <template v-else>
      <div class="row" style="margin: 6px 0">
        <button class="ghost sm" :disabled="busy || failureLoading" @click="selectAllFailures()">
          全选已加载的 {{ failures.length }} 项
        </button>
        <button class="ghost sm" :disabled="busy || failureLoading || !failureSelected.length" @click="clearFailureSelection()">
          取消选择（{{ failureSelected.length }}）
        </button>
        <button class="danger sm" :disabled="busy || failureLoading || !failureSelected.length" @click="softDeleteFailures(failureSelected)">
          标记软删除（{{ failureSelected.length }}）
        </button>
        <span class="grow"></span>
        <button class="ghost sm" v-if="failureHasMore" :disabled="failureLoading" @click="loadFailures(true)">加载更多</button>
      </div>

      <div class="media-grid wide">
        <MediaTile
          v-for="item in failures"
          :key="item.mediaId"
          :src="item.thumb"
          :selected="isFailureSelected(item.mediaId)"
          @click="toggleFailure(item.mediaId)"
        >
          <div :title="item.filePath">{{ item.name }}</div>
          <div class="small muted">{{ item.updated }} · 尝试 {{ item.attempts }} 次</div>
          <div class="small" v-if="item.isDeleted">已标记软删除</div>
          <div class="small clamp-2 warning" :title="item.lastError">{{ item.lastError }}</div>
          <div class="row" style="margin-top: 4px">
            <button class="danger sm" :disabled="busy || failureLoading" @click.stop="softDeleteFailures([item.mediaId])">
              标记软删除
            </button>
            <button class="ghost sm" @click.stop="revealMedia(item.filePath)">打开目录</button>
          </div>
        </MediaTile>
      </div>
    </template>
  </div>
</template>
