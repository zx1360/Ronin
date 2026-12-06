<script setup>
// 心情下拉选择器：v-model 绑定跨端情绪枚举值，空选项映射为 null。

import { moods } from '../user-data/use-user-data.js';

defineProps({ modelValue: { type: String, default: null } });
defineEmits(['update:modelValue']);
</script>

<template>
  <select aria-label="心情" :value="modelValue || ''" @change="$emit('update:modelValue', $event.target.value || null)">
    <option value="">不记录心情</option>
    <option v-for="m in moods" :key="m.value" :value="m.value">{{ m.label }}</option>
  </select>
</template>
