// 页面共享 Vue 组合式函数：未保存离开拦截、后发先至取消、操作互斥与可见性感知轮询。

import { ref, onScopeDispose } from 'vue';
import { confirmAction, setLeaveGuard, toast } from './store.js';

/** 注册路由切换与浏览器关闭的未保存拦截（使用 force 弹窗，不受 confirm_destructive 跳过）。 */
export function useLeaveGuard(dirty) {
  const clear = setLeaveGuard(
    () => !dirty() || confirmAction('当前有未保存的修改，离开将丢弃这些输入。继续吗？', { danger: true, force: true }),
  );
  const warn = (event) => { if (dirty()) { event.preventDefault(); event.returnValue = ''; } };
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
        // 请求错误由页面显示。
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
