"""ONNX Runtime 执行提供者（EP）选择与会话创建。

当前策略：
- face / ocr 在非 cpu 模式下优先启用 DirectML，CPU 兜底；
- embed / embed_text 固定走 CPUExecutionProvider，避免 DirectML 低精度路径导致
  SigLIP 向量空间偏移（切换向量编码 EP 须重算全库 embeddings）。
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

CPU = "CPUExecutionProvider"
DIRECTML = "DmlExecutionProvider"

# 允许使用 GPU 的能力；其余一律 CPU。
GPU_CAPABILITIES = frozenset({"face", "ocr"})


def use_gpu(capability: str, device: str) -> bool:
    """判断指定能力能否按设备配置启用 Windows DirectML（DmlExecutionProvider）。"""
    if (device or "").strip().lower() == "cpu":
        return False
    if capability not in GPU_CAPABILITIES:
        return False
    import onnxruntime as ort

    return DIRECTML in ort.get_available_providers()


def providers_for(capability: str, device: str) -> list[str]:
    """返回该能力的 session provider 列表；CPU 始终兜底，未支持算子自动回退。"""
    return [DIRECTML, CPU] if use_gpu(capability, device) else [CPU]


def create_onnx_session(
    path: Path,
    capability: str,
    device: str,
    *,
    label: str = "ONNX 模型",
) -> Any:
    """按统一线程数、图优化级别与 EP 策略创建 ONNX Runtime InferenceSession。"""
    import onnxruntime as ort

    from .protocol import log
    from .threads import intra_op_threads

    options = ort.SessionOptions()
    options.intra_op_num_threads = intra_op_threads()
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    chosen = providers_for(capability, device)
    log(f"加载 {label}: {path.name}（{chosen[0]}）")
    return ort.InferenceSession(str(path), sess_options=options, providers=chosen)
