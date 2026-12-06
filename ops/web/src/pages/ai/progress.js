// AI 页面纯状态合并函数（无 Vue 依赖，供 Node 契约单测直接导入）。
// 将轻量 `/API/ai/progress` 轮询结果合入既有诊断快照，保留就绪信息、候选模型与媒体统计。

export function mergeProgress(previous, progress) {
  const queue = new Map((progress.queue || []).map((item) => [item.capability, item]));
  const sidecars = new Map((progress.sidecars || []).map((item) => [item.capability, item]));
  return {
    ...previous, ...progress,
    ollama: { ...previous?.ollama, ...progress.ollama },
    // 冷启动 previous 为 null，能力列表先返回 []，等完整诊断补齐。
    capabilities: (previous?.capabilities || []).map((cap) => {
      const stat = queue.get(cap.capability);
      const sidecar = sidecars.get(cap.capability);
      return {
        ...cap,
        // 待处理量包含已认领且仍在运行的任务。
        pending: (stat?.pending || 0) + (stat?.running || 0),
        failed: stat?.failed || 0,
        done: stat?.done || 0,
        ...(sidecar ? { sidecar: { ...cap.sidecar, ...sidecar } } : {}),
      };
    }),
  };
}
