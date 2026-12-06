// Northstar 全局响应式状态：本机引导信息、界面偏好、Hash 路由、Toast 通知与二次确认弹窗。

import { reactive } from 'vue';
import { api, setApiKey } from './api.js';

let leaveGuard;
/** 注册当前活动页面的路由离开守卫，返回注销函数。 */
export function setLeaveGuard(guard) {
  leaveGuard = guard;
  return () => { if (leaveGuard === guard) leaveGuard = undefined; };
}
/** 返回当前守卫的判定，可能为异步结果，缺省允许离开。 */
export const canLeave = () => (leaveGuard ? leaveGuard() : true);

/** 供页面共享的响应式状态，包含引导信息、偏好与界面状态。 */
export const state = reactive({
  ready: false,
  connecting: false,
  bootError: '',
  apiKey: '',
  settings: {
    auto_refresh_seconds: 10,
    ai_refresh_seconds: 3,
    log_line_limit: 800,
    confirm_destructive: true,
  },
  settingsPath: '',
  service: { port: '' },
  paths: { staticDir: '', galleryDir: '', galleryMedia: '', opsWebDir: '', dbFile: '' },
  cli: {
    gallery: { path: '', available: false, message: '' },
    comix: { available: false, message: '', root: '' },
  },
  deps: { ffmpeg: false, ffprobe: false },
  route: parseRoute(),
  toasts: [],
  dialog: null,
});

/** 从当前 Hash 读取路由路径，空路径落到工作台。 */
export function parseRoute() {
  const raw = window.location.hash.replace(/^#/, '');
  const path = raw.split('?')[0].trim();
  // `/logs` 路由统一重定向到任务中心，兼容已有书签与任务日志直链。
  return path === '/logs' ? '/tasks' : path || '/dashboard';
}

/** 读取当前 Hash 路由的查询参数。 */
export const routeQuery = () => new URLSearchParams(window.location.hash.split('?')[1]);

/** 通过更新 Hash 发起导航，支持附带查询参数。 */
export function navigate(path) {
  if (window.location.hash === `#${path}`) return;
  window.location.hash = path;
}

/** 合并本机引导信息，并跳过并发引导请求。 */
export async function bootstrap() {
  if (state.connecting) return;
  state.connecting = true;
  try {
    const data = await api.get('/API/ops/local/bootstrap');
    state.apiKey = data.apiKey || '';
    setApiKey(state.apiKey);
    state.settingsPath = data.settingsPath || '';
    Object.assign(state.settings, data.settings || {});
    Object.assign(state.service, data.service || {});
    Object.assign(state.paths, data.paths || {});
    Object.assign(state.cli, data.cli || {});
    Object.assign(state.deps, data.deps || {});
    state.ready = true;
    state.bootError = '';
  } catch (error) {
    state.bootError = `无法连接 Monarch 本机接口：${error.message}`;
    // 首次就绪前由引导界面展示 bootError，就绪后的失败才弹出通知。
    if (state.ready) toast(state.bootError, 'error');
  } finally {
    state.connecting = false;
  }
}

/** 保存偏好（局部更新），成功后同步内存镜像；可传入组件级 useApi() 以支持卸载取消。 */
export async function saveSettings(update, client = api) {
  const data = await client.put('/API/ops/local/settings', update);
  Object.assign(state.settings, data?.data?.settings || {});
  return state.settings;
}

/** 添加自动消失的通知，错误提示保留更久。 */
export function toast(message, kind = 'info') {
  const id = Date.now() + Math.random();
  state.toasts.push({ id, message: String(message), kind });
  setTimeout(() => {
    const index = state.toasts.findIndex((item) => item.id === id);
    if (index >= 0) state.toasts.splice(index, 1);
  }, kind === 'error' ? 8000 : 3500);
}

/**
 * 二次确认。返回 Promise<boolean>。
 * `force: true`（如未保存离开拦截）不受 confirm_destructive 开关跳过。
 */
export function confirmAction(message, { title = '请确认', danger = false, force = false } = {}) {
  if (!force && !state.settings.confirm_destructive) return Promise.resolve(true);
  // 新弹窗接管前先以 false 结束旧确认，让原调用方终止操作。
  if (state.dialog) resolveDialog(false);
  return new Promise((resolve) => {
    state.dialog = { title, message, danger, resolve };
  });
}

/** 关闭当前确认弹窗并将判定交还等待方。 */
export function resolveDialog(ok) {
  const dialog = state.dialog;
  state.dialog = null;
  if (dialog) dialog.resolve(ok);
}
