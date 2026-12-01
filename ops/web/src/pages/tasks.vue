<script setup>
import { ref, onMounted, onUnmounted } from 'vue';
import { navigate, routeQuery } from '../store.js';
import TaskHistory from './logs.vue';
import GalleryTasks from './gallery-tasks.vue';

const currentTab = () => routeQuery().get('tab') === 'gallery' ? 'gallery' : 'history';
const tab = ref(currentTab());
const form = ref({ mode: 'ingest', concurrency: 10, batch: 160, resizePreview: 0, resizeThumb: 0 });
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
    <GalleryTasks v-else :form="form" />
  </div>
</template>
