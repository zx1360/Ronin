<script setup>
// AI 媒体检索页：支持多模式文本检索、本地传图以图搜图、相似查找与下方 AI 元数据详情。
// 筛选契约：tag_ids 为人工标签，vlm_tags 为只读 AI 标签，两者独立隔离。

import { ref, computed } from 'vue';
import { useApi } from '../../api.js';
import { useLatest } from '../../composables.js';
import { toast } from '../../store.js';
import Card from '../../components/Card.vue';
import Placeholder from '../../components/Placeholder.vue';
import MediaTile from '../../components/MediaTile.vue';
import { formatBytes, formatTime } from '../../utils.js';
import { mediaDisplayName, num, revealMedia, thumbUrl } from './shared.js';

const MODES = [
  { value: 'auto', label: '智能（语义 + 关键词加权）' },
  { value: 'semantic', label: '语义（向量）' },
  { value: 'keyword', label: '文字（OCR/描述/关键词）' },
  { value: 'filename', label: '文件名' },
];
const MIME_TYPES = [
  { value: '', label: '全部类型' },
  { value: 'image', label: '仅图片' },
  { value: 'video', label: '仅视频' },
];
const MODE_TEXT = { auto: '智能', semantic: '语义', keyword: '文字', filename: '文件名' };
const SOURCE_TEXT = {
  semantic: '语义', keyword: '文字', filename: '文件名', ocr: '文字',
  tag: '标签', person: '人物', caption: '描述', vlm_tag: 'AI标签',
};
const PAGE_SIZE = 60;
const SIMILAR_LIMIT = 40;

defineProps({ aiDisabled: { type: Boolean, default: false } });

const api = useApi();
const searchReq = useLatest();
const detailReq = useLatest();

const query = ref('');
const mode = ref('auto');
const filters = ref({ tagIds: [], vlmTags: [], personIds: [], mimeType: '', from: '', to: '' });
const filtersOpen = ref(false);
const hits = ref([]);
const total = ref(0);
const resultMode = ref('');
const resultSource = ref('');
const nextOffset = ref(0);
const lastPageFull = ref(false);
const searched = ref(false);
const loading = ref(false);
const loadingMore = ref(false);
const uploading = ref(false);
const error = ref('');
const imageName = ref('');
const imageFile = ref(null);
const imageInput = ref(null);
const selectedId = ref('');
const detail = ref(null);
const detailError = ref('');

const tags = ref([]);
const vlmTags = ref([]);
const persons = ref([]);
const filterError = ref('');
const filterLoading = ref(false);
let filtersLoaded = false;

// 展开筛选时才加载选项，部分失败时保留成功结果，下次展开重新请求。
const loadFilters = async () => {
  if (filtersLoaded || filterLoading.value) return;
  filterLoading.value = true;
  const results = await Promise.allSettled([
    api.get('/API/gallery/tags'),
    api.get('/API/ai/tags?limit=500'),
    api.get('/API/ai/persons'),
  ]);
  if (api.signal.aborted) return;
  filterLoading.value = false;
  const [tagResult, vlmResult, personResult] = results;
  tags.value = tagResult.status === 'fulfilled' && Array.isArray(tagResult.value?.tags) ? tagResult.value.tags : [];
  vlmTags.value = vlmResult.status === 'fulfilled' && Array.isArray(vlmResult.value?.tags) ? vlmResult.value.tags : [];
  persons.value = personResult.status === 'fulfilled' && Array.isArray(personResult.value?.persons) ? personResult.value.persons : [];
  const failures = results.filter((item) => item.status === 'rejected');
  filtersLoaded = failures.length === 0;
  filterError.value = failures.length === results.length ? '筛选数据不可用（标签/人物接口均失败）' : '';
};

const tagOptions = computed(() => tags.value.map((tag) => ({
  id: tag.id || '',
  label: tag.full_path || tag.name || tag.id || '',
  count: num(tag.media_count),
})));
const vlmTagOptions = computed(() => vlmTags.value.map((tag) => ({
  id: tag.tag || '',
  label: tag.tag || '',
  count: num(tag.count),
})));
const personOptions = computed(() => persons.value.map((person) => ({
  id: person.id || '',
  label: `${person.name || '未命名'}（${num(person.face_count)} 张）`,
})));

const buildQuery = (withText) => {
  const params = new URLSearchParams({ mode: mode.value || 'auto', limit: PAGE_SIZE });
  const text = query.value.trim();
  if (withText && text) params.set('q', text);
  if (withText && mode.value === 'filename') params.set('filename_only', 'true');
  if (filters.value.tagIds.length) params.set('tag_ids', filters.value.tagIds.join(','));
  if (filters.value.vlmTags.length) params.set('vlm_tags', filters.value.vlmTags.join(','));
  if (filters.value.personIds.length) params.set('person_ids', filters.value.personIds.join(','));
  if (filters.value.mimeType) params.set('mime_type', filters.value.mimeType);
  if (filters.value.from) params.set('from', filters.value.from);
  if (filters.value.to) params.set('to', filters.value.to);
  return params;
};

// 追加时按 ID 合并，返回服务端原始页长供 nextOffset 推进。
const applyResult = (data, append) => {
  const list = Array.isArray(data?.hits) ? data.hits : [];
  if (append) {
    const byId = new Map(hits.value.map((hit) => [hit.id, hit]));
    for (const hit of list) byId.set(hit.id, hit);
    hits.value = [...byId.values()];
  } else {
    hits.value = list;
  }
  total.value = Math.max(num(data?.total), hits.value.length);
  resultMode.value = data?.mode || '';
  lastPageFull.value = list.length >= PAGE_SIZE;
  searched.value = true;
  if (!append) {
    detailReq.cancel();
    selectedId.value = '';
    detail.value = null;
    detailError.value = '';
  }
  return list.length;
};

const failRequest = (err, append) => {
  error.value = err?.message || String(err);
  if (!append) {
    hits.value = [];
    total.value = 0;
    lastPageFull.value = false;
  }
};

// 保存成功请求的参数与图片快照，翻页独立于当前表单输入。
let appliedRequest = null;

const requestResults = async (action, source, offset = 0, append = false) => {
  const controller = searchReq.next();
  loading.value = !append && source !== 'image';
  uploading.value = !append && source === 'image';
  loadingMore.value = append;
  error.value = '';
  try {
    // 翻页追加时锁定首页解析出的 resultMode，防止后端 auto 模式漂移导致结果重复或漏项。
    const data = await action(offset, controller.signal, append ? resultMode.value : '');
    if (controller.signal.aborted) return false;
    if (append && data?.mode !== resultMode.value) {
      throw new Error('检索方式已变化，请重新开始');
    }
    nextOffset.value = num(offset) + applyResult(data, append);
    resultSource.value = source;
    if (!append) {
      appliedRequest = action;
      filtersOpen.value = false;
    }
    return true;
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return false;
    failRequest(err, append);
    return false;
  } finally {
    if (!controller.signal.aborted) {
      loading.value = false;
      uploading.value = false;
      loadingMore.value = false;
    }
  }
};

const pageQuery = (base, offset, fixedMode) => {
  const params = new URLSearchParams(base);
  params.set('offset', offset);
  if (fixedMode && params.get('mode') === 'auto') params.set('mode', fixedMode);
  return params;
};

const search = () => {
  const params = buildQuery(true);
  return requestResults(
    (offset, signal, fixedMode) => api.get('/API/ai/search?' + pageQuery(params, offset, fixedMode), { signal, timeoutMs: 600000 }),
    'search',
  );
};

const runImageSearch = () => {
  const file = imageFile.value;
  if (!file) {
    error.value = '请先选择用于检索的图片';
    return Promise.resolve(false);
  }
  const params = buildQuery(false);
  return requestResults((offset, signal) => {
    const form = new FormData();
    form.append('image', file, file.name);
    return api.post('/API/ai/search/image?' + pageQuery(params, offset), form, { signal, timeoutMs: 600000 });
  }, 'image');
};

const similarTo = async (id) => {
  if (await requestResults(
    (_, signal) => api.get(`/API/ai/similar/${encodeURIComponent(id)}?limit=${SIMILAR_LIMIT}`, { signal, timeoutMs: 600000 }),
    'similar',
  )) toast('已按所选图片查找相似媒体', 'success');
};

const clearResult = () => {
  searchReq.cancel();
  detailReq.cancel();
  appliedRequest = null;
  loading.value = false;
  uploading.value = false;
  loadingMore.value = false;
  hits.value = [];
  total.value = 0;
  resultMode.value = '';
  resultSource.value = '';
  nextOffset.value = 0;
  lastPageFull.value = false;
  searched.value = false;
  error.value = '';
  selectedId.value = '';
  detail.value = null;
  detailError.value = '';
  imageName.value = '';
  imageFile.value = null;
};

const pickImage = () => imageInput.value?.click();

const onImagePicked = async (event) => {
  const file = event.target.files?.[0];
  if (!file) return;
  imageFile.value = file;
  imageName.value = file.name;
  try {
    await runImageSearch();
  } finally {
    event.target.value = '';
  }
};

const pageable = computed(() => resultSource.value === 'search' || resultSource.value === 'image');
const hasMore = computed(() => pageable.value && lastPageFull.value && nextOffset.value < total.value);
const resultModeText = computed(() => MODE_TEXT[resultMode.value] || resultMode.value || '—');
const activeFilterCount = computed(() => (
  filters.value.tagIds.length
  + filters.value.vlmTags.length
  + filters.value.personIds.length
  + (filters.value.mimeType ? 1 : 0)
  + (filters.value.from ? 1 : 0)
  + (filters.value.to ? 1 : 0)
));

const loadMore = () => {
  if (!appliedRequest || !hasMore.value || loading.value || uploading.value || loadingMore.value) return;
  return requestResults(appliedRequest, resultSource.value, nextOffset.value, true);
};

const restart = () => (resultSource.value === 'image' ? runImageSearch() : search());

const toggleFilters = () => {
  filtersOpen.value = !filtersOpen.value;
  if (filtersOpen.value) loadFilters();
};

const hitCards = computed(() => hits.value.map((hit) => {
  const sources = Array.isArray(hit.source) ? hit.source : [];
  const score = num(hit.score);
  return {
    id: hit.id || '',
    filePath: hit.file_path || '',
    name: mediaDisplayName(hit),
    thumb: thumbUrl(hit.id),
    scoreText: score > 0 ? `相关度 ${score.toFixed(3)}` : '',
    sourceText: sources.map((item) => SOURCE_TEXT[item] || item).join('/'),
    isVideo: String(hit.mime_type || '').startsWith('video/'),
    mimeType: hit.mime_type || '',
    size: formatBytes(hit.size_bytes),
    captured: formatTime(hit.captured_at, false),
  };
}));

const selectedHit = computed(() => hitCards.value.find((item) => item.id === selectedId.value) || null);

const selectHit = async (card) => {
  const controller = detailReq.next();
  selectedId.value = card.id;
  detail.value = null;
  detailError.value = '';
  try {
    const data = await api.get(`/API/ai/media/${encodeURIComponent(card.id)}`, { signal: controller.signal });
    if (controller.signal.aborted) return;
    const source = data || {};
    detail.value = {
      phash: source.phash ?? '—',
      ocrText: source.ocr_text || '',
      caption: source.caption || '',
      vlmTags: Array.isArray(source.vlm_tags) ? source.vlm_tags : [],
      hasVector: source.has_vector === true,
      faceCount: Array.isArray(source.faces) ? source.faces.length : 0,
    };
  } catch (err) {
    if (api.signal.aborted || controller.signal.aborted) return;
    detailError.value = err.message;
  }
};
</script>

<template>
  <div>
    <Card title="检索">
      <div class="toolbar">
        <label class="field">
          检索方式
          <select v-model="mode">
            <option v-for="item in MODES" :key="item.value" :value="item.value">{{ item.label }}</option>
          </select>
        </label>
        <label class="field grow">
          关键词
          <input
            v-model="query"
            :placeholder="mode === 'filename' ? '文件名或扩展名，例如：IMG_2024、.mp4' : '用自然语言描述想要的画面，例如：可爱的猫娘、夜景街道'"
            @keyup.enter="search()"
          />
        </label>
        <button class="primary sm" :disabled="loading || uploading" @click="search()">{{ loading ? '检索中…' : '搜索' }}</button>
        <button class="ghost sm" @click="clearResult()">清空</button>
        <button class="ghost sm" :disabled="loading || uploading" @click="pickImage()">
          {{ uploading ? '上传检索中…' : '以图搜图（本地上传）' }}
        </button>
        <button class="ghost sm" @click="toggleFilters()">
          筛选条件<span v-if="activeFilterCount">（已选 {{ activeFilterCount }} 项）</span>{{ filtersOpen ? ' ▲' : ' ▼' }}
        </button>
        <input ref="imageInput" type="file" accept="image/*" style="display: none" @change="onImagePicked" />
      </div>
      <div class="small muted">
        智能模式有文本即走语义检索并把 OCR/描述/关键词命中加权；文字模式只匹配 OCR/描述/AI 关键词；
        文件名模式匹配文件名及扩展名。以图搜图上传的图片只用于本次查询，不落库。
        <span v-if="imageName"> 已选文件：<span class="mono">{{ imageName }}</span></span>
      </div>
      <div class="small warning" v-if="filterError">{{ filterError }}</div>
      <div class="small warning" v-if="aiDisabled">
        AI 处理层已通过 AI_ENABLED=false 关闭，检索接口可能不可用。
      </div>

      <div v-if="filtersOpen" class="mt-md">
        <div v-if="filterLoading" class="small muted">加载筛选条件…</div>
        <div class="grid cols-3">
          <label class="field">
            人工标签（任一命中，可多选）
            <select multiple v-model="filters.tagIds">
              <option v-for="item in tagOptions" :key="item.id" :value="item.id">{{ item.label }}（{{ item.count }}）</option>
            </select>
          </label>
          <label class="field">
            AI 标签（只读，与人工标签隔离）
            <select multiple v-model="filters.vlmTags">
              <option v-for="item in vlmTagOptions" :key="item.id" :value="item.id">{{ item.label }}（{{ item.count }}）</option>
            </select>
          </label>
          <label class="field">
            人物分组
            <select multiple v-model="filters.personIds">
              <option v-for="item in personOptions" :key="item.id" :value="item.id">{{ item.label }}</option>
            </select>
          </label>
          <label class="field">
            媒体类型
            <select v-model="filters.mimeType">
              <option v-for="item in MIME_TYPES" :key="item.value" :value="item.value">{{ item.label }}</option>
            </select>
          </label>
          <label class="field">
            拍摄时间（从）
            <input type="date" v-model="filters.from" />
          </label>
          <label class="field">
            拍摄时间（到）
            <input type="date" v-model="filters.to" />
          </label>
        </div>
        <div class="small muted mt-sm">
          勾选项之间是「任一命中」；改完筛选条件后点「搜索」（或「以图搜图」）生效。
        </div>
      </div>
    </Card>

    <Card v-if="searched" title="结果">
      <template #actions>
        <span class="small muted">命中 {{ total }} 张 · 已显示 {{ hits.length }} 张 · 模式 {{ resultModeText }}</span>
      </template>
      <Placeholder v-if="error && !hitCards.length" :error="'检索失败: ' + error" />
      <Placeholder v-else-if="!hitCards.length" text="没有命中的媒体" />
      <template v-else>
        <div class="small warning" v-if="error">本次请求失败：{{ error }}</div>
        <div class="scroll-panel tall">
          <div class="media-grid wide">
            <MediaTile
              v-for="card in hitCards"
              :key="card.id"
              :src="card.thumb"
              :caption="card.name + (card.scoreText ? ' · ' + card.scoreText : '')"
              :selected="selectedId === card.id"
              @click="selectHit(card)"
            />
          </div>
        </div>
        <div class="pager" v-if="pageable">
          <button class="ghost sm" :disabled="loading || uploading || loadingMore || !hasMore" @click="loadMore()">
            {{ loadingMore ? '加载中…' : (hasMore ? `加载更多（每批 ${PAGE_SIZE} 张）` : '已全部加载') }}
          </button>
          <button class="ghost sm" :disabled="loading || uploading || loadingMore" @click="restart()">重新开始</button>
          <span class="small muted">已显示 {{ hits.length }} / {{ total }}</span>
        </div>
      </template>
    </Card>

    <Card v-else-if="error" title="检索">
      <Placeholder :error="'检索失败: ' + error" />
    </Card>

    <Card v-if="selectedHit" :title="'媒体详情 · ' + selectedHit.name">
      <template #actions>
        <span v-if="selectedHit.isVideo" class="badge primary">视频</span>
        <span v-if="selectedHit.sourceText" class="badge info">{{ selectedHit.sourceText }}</span>
        <button class="ghost sm" :disabled="loading || uploading" @click="similarTo(selectedHit.id)">以图搜图</button>
      </template>

      <div class="grid cols-2">
        <div class="col">
          <img :src="selectedHit.thumb" alt="" style="width: 100%; border-radius: 6px" />
          <div class="row">
            <button class="ghost sm" @click="revealMedia(selectedHit.filePath, api)">打开所在目录</button>
          </div>
        </div>
        <div class="col">
          <div class="small">路径 <span class="mono">{{ selectedHit.filePath || '—' }}</span></div>
          <div class="small">
            类型 <span class="mono">{{ selectedHit.mimeType || '—' }}</span>
            · 体积 {{ selectedHit.size }}
            · 拍摄 {{ selectedHit.captured }}
            · {{ selectedHit.scoreText || '未评分' }}
          </div>

          <Placeholder v-if="detailError" :error="'获取 AI 结果失败: ' + detailError" />
          <Placeholder v-else-if="!detail" text="正在获取 /API/ai/media/:id…" />
          <template v-else>
            <div class="small">
              感知哈希 pHash <span class="mono">{{ detail.phash }}</span>
              · 向量 <span class="mono">{{ detail.hasVector ? '已有' : '无' }}</span>
              · 人脸 <span class="mono">{{ detail.faceCount }}</span> 张
            </div>
            <div class="small">
              AI 标签
              <span v-if="!detail.vlmTags.length" class="muted">（无）</span>
              <span v-for="tag in detail.vlmTags" :key="tag" class="badge primary" style="margin-right: 4px">{{ tag }}</span>
            </div>
            <div class="small">描述</div>
            <div class="small muted pre-wrap">{{ detail.caption || '（无）' }}</div>
            <div class="small">OCR 文字</div>
            <div class="small muted pre-wrap">{{ detail.ocrText || '（无）' }}</div>
          </template>
        </div>
      </div>
    </Card>
  </div>
</template>
