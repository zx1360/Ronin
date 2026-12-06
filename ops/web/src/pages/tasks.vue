<script setup>
// 任务中心容器页：通过 URL query 切换「任务与日志」与「媒体库维护」Tab，并在父级保活维护表单。

import { ref, onMounted, onUnmounted } from 'vue';
import { navigate, routeQuery } from '../store.js';
import TaskHistory from './task-history.vue';
import GalleryTasks from './gallery-tasks.vue';

const currentTab = () => routeQuery().get('tab') === 'gallery' ? 'gallery' : 'history';
const tab = ref(currentTab());
// 表单状态提升至父组件，切换回「任务与日志」后仍保留已填参数。
const form = ref({ mode: 'ingest', concurrency: 10, batch: 160, resizePreview: 0, resizeThumb: 0 });
const updateFormField = (field, value) => { form.value[field] = value; };
const syncTab = () => { tab.value = currentTab(); };
const selectTab = (value) => {
  const query = routeQuery();
  if (value === 'gallery') query.set('tab', value); else query.delete('tab');
  navigate('/tasks' + (query.size ? '?' + query : ''));
};
onMounted(() => window.addEventListener('hashchange', syncTab));
onUnmounted(() => window.removeEventListener('hashchange', syncTab));
</script>

<template>
  <div>
    <div class="tabs">
      <button :class="{ active: tab === 'history' }" @click="selectTab('history')">任务与日志</button>
      <button :class="{ active: tab === 'gallery' }" @click="selectTab('gallery')">媒体库维护</button>
    </div>
    <TaskHistory v-if="tab === 'history'" />
    <GalleryTasks v-else :form="form" @update-field="updateFormField" />
  </div>
</template>
