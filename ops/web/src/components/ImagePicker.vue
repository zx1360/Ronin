<script setup>
// 个人数据图片附件选择器：限 JPG/PNG/WebP/GIF，按 img_storage/<module>/<uuid>.<ext> 生成路径并管理本地预览 ObjectURL。

import { watch, onUnmounted } from 'vue';
import { imageUrl } from '../user-data/use-user-data.js';
import { toast } from '../store.js';
import { baseName } from '../utils.js';

const MIME_EXT = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/gif': 'gif',
};

const props = defineProps({
  images: { type: Array, default: () => [] },
  files: { type: Map, default: null },
  module: { type: String, required: true },
  max: { type: Number, default: 12 },
});
const emit = defineEmits(['update:images', 'file']);

// 按 File 实例缓存未上传附件的 ObjectURL，移除附件或组件卸载时回收，避免内存泄漏。
const urls = new Map();
const revokeUnused = () => {
  const active = new Set(props.images.map((path) => props.files?.get(baseName(path))).filter(Boolean));
  for (const [file, url] of urls) {
    if (!active.has(file)) {
      URL.revokeObjectURL(url);
      urls.delete(file);
    }
  }
};

watch(() => props.images, revokeUnused, { deep: true });
onUnmounted(() => {
  for (const url of urls.values()) URL.revokeObjectURL(url);
  urls.clear();
});

const src = (path) => {
  const name = baseName(path);
  const file = props.files?.get(name);
  if (!file) return imageUrl(path);
  if (!urls.has(file)) urls.set(file, URL.createObjectURL(file));
  return urls.get(file);
};

const pick = (event) => {
  const paths = [...props.images];
  for (const file of event.target.files) {
    if (paths.length >= props.max) break;
    const ext = MIME_EXT[file.type];
    if (!ext) {
      toast('请选择 JPG、PNG、WebP 或 GIF 图片', 'error');
      continue;
    }
    const name = `${crypto.randomUUID()}.${ext}`;
    emit('file', { name, file });
    paths.push(`img_storage/${props.module}/${name}`);
  }
  emit('update:images', paths);
  event.target.value = '';
};

const remove = (index) => {
  emit('update:images', props.images.filter((_, n) => n !== index));
};
</script>

<template>
  <div class="col">
    <div class="user-images">
      <figure v-for="(path, i) in images" :key="path">
        <a :href="src(path)" target="_blank" rel="noopener">
          <img :src="src(path)" loading="lazy" alt="附件图片" />
        </a>
        <button type="button" class="sm danger" @click="remove(i)">移除</button>
      </figure>
    </div>
    <label v-if="images.length < max" class="field">
      添加图片
      <input type="file" accept="image/jpeg,image/png,image/webp,image/gif" :multiple="max > 1" @change="pick" />
    </label>
  </div>
</template>
