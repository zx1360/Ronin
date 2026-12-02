<script setup>
// 全局二次确认模态宿主：消费 store.js 中的 dialog 状态，点击遮罩等效于取消。

import { state, resolveDialog } from '../store.js';
</script>

<template>
  <div class="modal-mask" v-if="state.dialog" @click.self="resolveDialog(false)">
    <div class="modal">
      <h3>{{ state.dialog.title }}</h3>
      <p class="pre-wrap" style="margin: 0 0 4px">{{ state.dialog.message }}</p>
      <div class="modal-actions">
        <button @click="resolveDialog(false)">取消</button>
        <button :class="state.dialog.danger ? 'danger' : 'primary'" @click="resolveDialog(true)">
          确认
        </button>
      </div>
    </div>
  </div>
</template>
