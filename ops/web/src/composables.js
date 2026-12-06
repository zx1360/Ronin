// 页面共享的离开拦截、请求取消、操作互斥、轮询、分页与多选。

import { computed, ref, onScopeDispose } from 'vue';
import { confirmAction, setLeaveGuard, toast } from './store.js';

/** 注册路由切换与浏览器关闭的未保存拦截（使用 force 弹窗，不受 confirm_destructive 跳过）。 */
export function useLeaveGuard(isDirty, {
  prompt = '当前有未保存的修改，离开将丢弃这些输入。继续吗？',
  onLeave,
  isUnloadDirty = isDirty,
} = {}) {
  const confirmLeave = () => !isDirty() || confirmAction(prompt, { danger: true, force: true });
  const clear = setLeaveGuard(onLeave
    ? async () => await confirmLeave() && onLeave()
    : confirmLeave);
  const warn = (event) => { if (isUnloadDirty()) { event.preventDefault(); event.returnValue = ''; } };
  window.addEventListener('beforeunload', warn);
  onScopeDispose(() => { clear(); window.removeEventListener('beforeunload', warn); });
}

/** 后发先至取消器：每次 next() 自动中断前一次请求，作用域销毁时自动取消。 */
export function useLatest() {
  let controller = null;
  const next = () => {
    controller?.abort();
    return (controller = new AbortController());
  };
  const cancel = () => {
    controller?.abort();
    controller = null;
  };
  onScopeDispose(cancel);
  return { next, cancel };
}

/**
 * 带并发锁与统一错误提示的异步操作包装。
 * 并发跳过、作用域已取消或抛出异常时返回 false；回调返回 undefined 时视为成功返回 true。
 */
export function useAction(api) {
  const busy = ref(false);
  const run = async (fn, errorPrefix = '操作失败') => {
    if (busy.value || api.signal?.aborted) return false;
    busy.value = true;
    try {
      const result = await fn();
      return result === undefined ? true : result;
    } catch (err) {
      if (api.signal?.aborted || err?.name === 'AbortError') return false;
      toast(`${errorPrefix}: ${err?.message || String(err)}`, 'error');
      return false;
    } finally {
      busy.value = false;
    }
  };
  return { busy, run };
}

/**
 * 按条件续期的单航班轮询器：interval 单位为秒（下限 1 秒），标签页隐藏或作用域销毁时停止，
 * 执行中的多次 trigger() 合并为下一轮刷新，并向 callback 传入销毁自动触发的 AbortSignal。
 */
export function usePolling(callback, { interval, enabled }) {
  const controller = new AbortController();
  let timer;
  let pending;
  let refresh = false;

  const run = async () => {
    while (!controller.signal.aborted && refresh) {
      refresh = false;
      try {
        await callback(controller.signal);
      } catch {
        // 页面负责呈现错误，这里吞掉拒绝以继续调度并避免未处理的 Promise 拒绝。
      }
    }
    pending = null;
    if (!controller.signal.aborted && !document.hidden && enabled()) {
      timer = setTimeout(() => {
        if (!document.hidden && enabled()) trigger();
      }, Math.max(1000, interval() * 1000));
    }
  };

  const trigger = () => {
    if (controller.signal.aborted) return;
    clearTimeout(timer);
    refresh = true;
    // 推迟到微任务启动，同步触发只合并为一轮。
    return (pending ??= Promise.resolve().then(run));
  };

  const onVisibility = () => {
    clearTimeout(timer);
    if (!document.hidden && enabled() && !pending) trigger();
  };
  document.addEventListener('visibilitychange', onVisibility);
  onScopeDispose(() => {
    document.removeEventListener('visibilitychange', onVisibility);
    controller.abort();
    clearTimeout(timer);
  });
  return { trigger };
}

/** 管理列表展示上限，按步长展开并可重置到初始值。 */
export function useListLimit(initial, step = initial) {
  const limit = ref(initial);
  const reset = () => { limit.value = initial; };
  const showMore = () => { limit.value += step; };
  return { limit, reset, showMore };
}

/** 按 ID 管理去重多选，可随列表变化保留或移除指定项。 */
export function useSelection() {
  const selected = ref([]);
  const ids = computed(() => new Set(selected.value));
  const isSelected = (id) => ids.value.has(id);
  const toggle = (id) => {
    selected.value = isSelected(id)
      ? selected.value.filter((value) => value !== id) : [...selected.value, id];
  };
  const selectAll = (values) => { selected.value = [...new Set(values)]; };
  const clear = () => { selected.value = []; };
  const retain = (values) => {
    const alive = new Set(values);
    selected.value = selected.value.filter((id) => alive.has(id));
  };
  const remove = (values) => {
    const removed = new Set(values);
    selected.value = selected.value.filter((id) => !removed.has(id));
  };
  return { selected, ids, isSelected, toggle, selectAll, clear, retain, remove };
}
