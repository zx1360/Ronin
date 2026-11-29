<script setup>
import { moods } from '../user-data/store.js';

defineProps({ modelValue: { type: String, default: null } });
defineEmits(['update:modelValue']);
</script>

<template>
  <select aria-label="心情" :value="modelValue || ''" @change="$emit('update:modelValue', $event.target.value || null)">
    <option value="">不记录心情</option>
    <option v-for="m in moods" :key="m.value" :value="m.value">{{ m.label }}</option>
  </select>
</template>
