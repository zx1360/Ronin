<script setup>
// 空态与错误态统一占位组件：优先展示 error 文本并应用错误样式。

defineProps({
  text: { type: String, default: '暂无数据' },
  error: { type: String, default: '' },
});
</script>

<template>
  <div class="placeholder" :class="{ error: !!error }">{{ error || text }}</div>
</template>
