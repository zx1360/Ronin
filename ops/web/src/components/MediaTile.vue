<script setup>
// 媒体/漫画网格缩略卡片：支持选中态、懒加载与图片加载失败回退占位。

import { ref, watch } from 'vue';

const props = defineProps({
  src: { type: String, default: '' },
  caption: { type: String, default: '' },
  selected: { type: Boolean, default: false },
  missingText: { type: String, default: '无缩略图' },
  imgHeight: { type: String, default: '' },
});
defineEmits(['click']);

const broken = ref(false);
watch(() => props.src, () => { broken.value = false; });
</script>

<template>
  <div class="media-tile" :class="{ selected }" @click="$emit('click')">
    <img
      v-if="src && !broken"
      :src="src"
      loading="lazy"
      alt=""
      :style="imgHeight ? { height: imgHeight } : undefined"
      @error="broken = true"
    />
    <div v-else class="thumb-missing" :style="imgHeight ? { height: imgHeight } : undefined">
      {{ missingText }}
    </div>
    <div class="meta" v-if="$slots.default || caption">
      <slot>{{ caption }}</slot>
    </div>
  </div>
</template>
