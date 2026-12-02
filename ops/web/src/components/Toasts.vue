<script setup>
// 全局浮动通知宿主：渲染 store.js 维护的短暂 Toast 队列。

import { state } from '../store.js';
</script>

<template>
  <div class="toast-host">
    <div v-for="item in state.toasts" :key="item.id" class="toast" :class="item.kind">{{ item.message }}</div>
  </div>
</template>
