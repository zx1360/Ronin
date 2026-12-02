<script setup>
// 已软删除媒体恢复页：分页列出带软删除标记的画廊资产，支持目录定位与批量撤销软删除。

import { computed } from 'vue';
import { useApi } from '../../api.js';
import { useAction } from '../../composables.js';
import { toast } from '../../store.js';
import Card from '../../components/Card.vue';
import Placeholder from '../../components/Placeholder.vue';
import MediaTile from '../../components/MediaTile.vue';
import { formatTime } from '../../utils.js';
import { mediaDisplayName, revealMedia, thumbUrl, useMediaPages } from './shared.js';

const PAGE_SIZE = 60;

defineProps({ aiDisabled: { type: Boolean, default: false } });

const api = useApi();
const { busy, run } = useAction(api);
const {
  items, total, loaded, loading, error, hasMore, load,
  selected, toggle, isSelected, selectAll, clear: clearSelection,
} = useMediaPages(api, async (offset, signal) => {
  const data = await api.get(
    `/API/gallery/media?only_deleted=true&sort_by=captured_at&sort_order=desc&limit=${PAGE_SIZE}&offset=${offset}`,
    { signal },
  );
  const media = Array.isArray(data.media_assets) ? data.media_assets : [];
  return {
    total: data.total,
    items: media.map((item) => ({
      id: item.id || '',
      filePath: item.file_path || '',
      name: mediaDisplayName(item),
      thumb: thumbUrl(item.id),
      captured: formatTime(item.captured_at, false),
      mimeType: item.mime_type || '',
    })),
  };
});

const allSelected = computed(() => items.value.length > 0 && selected.value.length === items.value.length);
const unloadedCount = computed(() => Math.max(0, total.value - items.value.length));
const rangeText = computed(() => `每批 ${PAGE_SIZE} 条 · 已加载 ${items.value.length} / 共 ${total.value} 项`);

const restore = (ids) => {
  if (!ids.length) return;
  return run(async () => {
    const data = await api.patch('/API/gallery/media', { media_ids: ids, is_deleted: false });
    const count = Array.isArray(data?.media_assets) ? data.media_assets.length : ids.length;
    toast(`已取消 ${count} 个文件的软删除标记`, 'success');
    selected.value = selected.value.filter((id) => !ids.includes(id));
    await load(false);
  }, '恢复失败');
};
</script>

<template>
  <div>
    <Card title="已软删除媒体">
      <template #actions>
        <span class="small muted" v-if="loading">加载中…</span>
        <span class="small muted" v-if="loaded">共 {{ total }} 项 · 已选 {{ selected.length }}</span>
      </template>

      <div class="small muted">
        这些文件只有数据库里的软删除标记，磁盘文件仍在。取消标记即恢复；真正删除请走「任务中心」的「媒体库维护 → 执行媒体变更」。
      </div>
      <div class="small warning" v-if="aiDisabled">
        提示：AI 处理层已关闭，但本页只依赖 gallery 接口，仍可正常使用。
      </div>

      <div class="toolbar">
        <button class="ghost sm" :disabled="busy" @click="load(false)">{{ loaded ? '刷新' : '加载已删除媒体' }}</button>
        <template v-if="items.length">
          <button class="ghost sm" v-if="hasMore" :disabled="loading || busy" @click="load(true)">
            加载更多（每批 {{ PAGE_SIZE }} 条）
          </button>
          <button class="ghost sm" :disabled="busy || loading || allSelected" @click="selectAll()">
            全选已加载的 {{ items.length }} 项
          </button>
          <button class="ghost sm" :disabled="busy || loading || !selected.length" @click="clearSelection()">
            取消选择（{{ selected.length }}）
          </button>
          <button class="primary sm" :disabled="busy || loading || !selected.length" @click="restore(selected)">
            取消软删除（{{ selected.length }}）
          </button>
          <span class="grow"></span>
          <span class="small muted" style="padding-bottom: 8px">{{ rangeText }}</span>
        </template>
      </div>

      <Placeholder v-if="error" :error="'获取 /API/gallery/media?only_deleted=true 失败: ' + error" />
      <Placeholder v-else-if="!loaded" text="点击「加载已删除媒体」拉取清单" />
      <Placeholder v-else-if="!items.length && !loading" text="没有被软删除的媒体" />
      <template v-else>
        <div class="small muted mb-sm">
          选择范围仅限已加载的 {{ items.length }} 项<span v-if="unloadedCount">；还有 {{ unloadedCount }} 项未加载，需先「加载更多」才能选中</span>。
        </div>

        <div class="media-grid wide">
          <MediaTile
            v-for="item in items"
            :key="item.id"
            :src="item.thumb"
            :selected="isSelected(item.id)"
            @click="toggle(item.id)"
          >
            <div :title="item.filePath">{{ item.name }}</div>
            <div class="small muted">{{ item.captured }}</div>
            <div class="small muted mono">{{ item.mimeType || '—' }}</div>
            <div class="row" style="margin-top: 4px">
              <button class="ghost sm" :disabled="busy || loading" @click.stop="restore([item.id])">取消软删除</button>
              <button class="ghost sm" @click.stop="revealMedia(item.filePath, api)">打开目录</button>
            </div>
          </MediaTile>
        </div>

        <div class="pager" v-if="hasMore">
          <button class="ghost sm" :disabled="loading || busy" @click="load(true)">
            加载更多（已显示 {{ items.length }} / {{ total }}）
          </button>
          <span class="small muted">{{ rangeText }}</span>
        </div>
      </template>
    </Card>
  </div>
</template>
