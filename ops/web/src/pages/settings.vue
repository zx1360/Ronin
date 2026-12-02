<script setup>
// 设置与连接页：维护 Monarch 持有的界面偏好，并展示同源连接信息、掩码 API 密钥、服务端路径与本机依赖状态。

import { ref, computed, onMounted } from 'vue';
import { useApi } from '../api.js';
import { state, saveSettings, toast, bootstrap } from '../store.js';
import { useAction } from '../composables.js';
import { validateIntRanges } from '../utils.js';
import Card from '../components/Card.vue';

const LIMITS = [
  ['auto_refresh_seconds', '工作台刷新间隔', 5, 3600],
  ['ai_refresh_seconds', 'AI 页轮询间隔', 2, 60],
  ['log_line_limit', '任务日志保留行数', 100, 5000],
];

const api = useApi();
const { busy: saving, run: runSave } = useAction(api);
const form = ref({
  auto_refresh_seconds: 10,
  ai_refresh_seconds: 3,
  log_line_limit: 800,
  confirm_destructive: true,
});
const showKey = ref(false);
const origin = window.location.origin;

const syncForm = () => {
  const s = state.settings || {};
  form.value = {
    auto_refresh_seconds: s.auto_refresh_seconds ?? 10,
    ai_refresh_seconds: s.ai_refresh_seconds ?? 3,
    log_line_limit: s.log_line_limit ?? 800,
    confirm_destructive: s.confirm_destructive ?? true,
  };
};
onMounted(syncForm);

const save = async () => {
  const validationError = validateIntRanges(form.value, LIMITS);
  if (validationError) {
    toast(validationError, 'error');
    return;
  }
  await runSave(async () => {
    await saveSettings({
      auto_refresh_seconds: form.value.auto_refresh_seconds,
      ai_refresh_seconds: form.value.ai_refresh_seconds,
      log_line_limit: form.value.log_line_limit,
      confirm_destructive: form.value.confirm_destructive,
    }, api);
    syncForm();
    toast('偏好已保存到服务端', 'success');
  }, '保存失败');
};

const refreshConnection = async () => {
  await bootstrap();
  syncForm();
};

const maskedKey = computed(() => {
  const key = state.apiKey || '';
  if (!key) return '（服务端未启用鉴权）';
  if (showKey.value) return key;
  return `${key.slice(0, 6)}${'*'.repeat(Math.max(4, key.length - 10))}${key.slice(-4)}`;
});
</script>

<template>
  <div>
    <Card title="界面偏好">
      <template #actions>
        <button class="primary sm" :disabled="saving" @click="save()">{{ saving ? '保存中…' : '保存' }}</button>
      </template>
      <div class="grid cols-2">
        <label class="field">
          工作台刷新间隔（秒，5-3600）
          <input type="number" min="5" max="3600" v-model.number="form.auto_refresh_seconds" />
        </label>
        <label class="field">
          AI 页轮询间隔（秒，2-60）
          <input type="number" min="2" max="60" v-model.number="form.ai_refresh_seconds" />
        </label>
        <label class="field">
          任务日志保留行数（100-5000）
          <input type="number" min="100" max="5000" v-model.number="form.log_line_limit" />
        </label>
        <label class="field">
          破坏性操作二次确认
          <span class="row" style="gap: 6px">
            <input type="checkbox" v-model="form.confirm_destructive" />
            <span class="small muted">关闭后中断任务、全量重生成等操作立即执行</span>
          </span>
        </label>
      </div>
      <div class="small muted mt-sm">
        偏好由 Monarch 持有：<span class="mono">{{ state.settingsPath }}</span>
      </div>
    </Card>

    <Card title="连接">
      <template #actions>
        <button class="ghost sm" :disabled="state.connecting" @click="refreshConnection()">
          {{ state.connecting ? '刷新中…' : '刷新连接信息' }}
        </button>
      </template>
      <div class="grid cols-2">
        <div class="col">
          <div class="small muted">服务地址（同源，页面由该服务托管）</div>
          <div class="mono">{{ origin }}</div>
          <div class="small muted">API 密钥（服务端下发，仅本机可见）</div>
          <div class="row">
            <span class="mono">{{ maskedKey }}</span>
            <button class="ghost sm" @click="showKey = !showKey">{{ showKey ? '隐藏' : '显示' }}</button>
          </div>
        </div>
        <div class="col">
          <div class="small muted">运行模式</div>
          <div>
            <span class="badge primary">X-API-Key 鉴权</span>
            <span class="muted"> 端口 {{ state.service.port }}</span>
          </div>
          <div class="small muted">本机能力接口仅回环可用：<span class="mono">/API/ops/local/*</span></div>
        </div>
      </div>
    </Card>

    <Card title="服务端路径">
      <table class="data">
        <tbody>
          <tr><th style="width: 180px">静态资源目录</th><td class="mono">{{ state.paths.staticDir }}</td></tr>
          <tr><th>媒体库根目录</th><td class="mono">{{ state.paths.galleryDir }}</td></tr>
          <tr><th>媒体文件目录</th><td class="mono">{{ state.paths.galleryMedia }}</td></tr>
          <tr><th>数据库文件</th><td class="mono">{{ state.paths.dbFile }}</td></tr>
          <tr><th>网页端目录</th><td class="mono">{{ state.paths.opsWebDir }}</td></tr>
        </tbody>
      </table>
    </Card>

    <Card title="本机组件">
      <table class="data">
        <thead><tr><th>组件</th><th>状态</th><th>说明</th></tr></thead>
        <tbody>
          <tr>
            <td>gallery CLI</td>
            <td><span class="badge" :class="state.cli.gallery.available ? 'success' : 'error'">{{ state.cli.gallery.available ? '就绪' : '不可用' }}</span></td>
            <td class="mono">{{ state.cli.gallery.available ? state.cli.gallery.path : state.cli.gallery.message }}</td>
          </tr>
          <tr>
            <td>comix 爬虫</td>
            <td><span class="badge" :class="state.cli.comix.available ? 'success' : 'error'">{{ state.cli.comix.available ? '就绪' : '不可用' }}</span></td>
            <td class="mono">{{ state.cli.comix.available ? state.cli.comix.root : state.cli.comix.message }}</td>
          </tr>
          <tr>
            <td>ffmpeg</td>
            <td><span class="badge" :class="state.deps.ffmpeg ? 'success' : 'warning'">{{ state.deps.ffmpeg ? '就绪' : '缺失' }}</span></td>
            <td class="small muted">视频处理与取帧（视频剪辑功能依赖）</td>
          </tr>
          <tr>
            <td>ffprobe</td>
            <td><span class="badge" :class="state.deps.ffprobe ? 'success' : 'warning'">{{ state.deps.ffprobe ? '就绪' : '缺失' }}</span></td>
            <td class="small muted">视频时长/分辨率探测</td>
          </tr>
        </tbody>
      </table>
    </Card>
  </div>
</template>
