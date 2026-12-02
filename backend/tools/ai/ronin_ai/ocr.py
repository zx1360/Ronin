"""OCR 文字识别（RapidOCR，PP-OCR ONNX 模型）。

返回 {"text": 合并文本, "lines": [...]}。text 为空串表示"已识别但无文字"，
与"尚未处理"（无记录）区分开。
"""

from __future__ import annotations

import functools
from typing import Any

from .protocol import log

# 低于该置信度的识别结果直接丢弃，避免噪声污染检索
MIN_SCORE = 0.5

# 检测网络的输入边长上限，限制单图计算开销。
OCR_DET_SIDE_LIMIT = 320


class OcrEngine:
    """PP-OCR 识别引擎（基于 RapidOCR 懒加载封装）。"""

    def __init__(self) -> None:
        self._engine: Any = None
        self._device: str | None = None

    def ensure_loaded(self, params: dict[str, Any] | None = None) -> None:
        device = str((params or {}).get("device", "auto"))
        if self._engine is not None and self._device == device:
            return
        from rapidocr import RapidOCR

        from .providers import use_gpu as use_gpu_provider
        from .threads import intra_op_threads

        settings: dict[str, Any] = {
            "Det.limit_side_len": OCR_DET_SIDE_LIMIT,
            # 默认 -1 会吃满所有核心，长时间批量识别会明显影响日常使用
            "EngineConfig.onnxruntime.intra_op_num_threads": intra_op_threads(),
        }
        # rapidocr 自己拼 provider 列表：开了 use_dml 仍是 DML 优先、CPU 兜底
        use_gpu = use_gpu_provider("ocr", device)
        if use_gpu:
            settings["EngineConfig.onnxruntime.use_dml"] = True

        log(f"加载 RapidOCR（PP-OCR ONNX，{'DmlExecutionProvider' if use_gpu else 'CPUExecutionProvider'}）")
        self._engine = RapidOCR(params=settings)
        self._device = device

    def loaded_models(self) -> list[str]:
        return ["rapidocr_ppocr"] if self._engine is not None else []

    def recognize(self, path: str) -> dict[str, Any]:
        if self._engine is None:
            raise RuntimeError("OCR 模型尚未加载")

        # 自己读图后传 ndarray：rapidocr 内部用 cv2.imread，中文路径会读成 None
        from .image_io import load_bgr

        image = load_bgr(path)
        if image is None:
            raise ValueError("无法解码图片")

        lines = _normalize(self._engine(image))
        texts = [line["text"] for line in lines if line["text"]]
        return {"text": "\n".join(texts), "lines": lines}


def _normalize(raw: Any) -> list[dict[str, Any]]:
    """解析 rapidocr 3.x 输出对象为标准行列表。"""
    texts, scores, boxes = _extract(raw)
    lines: list[dict[str, Any]] = []
    for index, text in enumerate(texts):
        text = str(text).strip()
        score = _as_float(scores[index]) if index < len(scores) else 0.0
        if not text or score < MIN_SCORE:
            continue
        box = boxes[index] if index < len(boxes) else []
        lines.append({
            "text": text,
            "score": score,
            "box": _as_box(box),
        })
    return lines


def _extract(raw: Any) -> tuple[list[Any], list[Any], list[Any]]:
    """取出 (texts, scores, boxes) 三个序列（显式判 None，避免 numpy 数组布尔求值异常）。"""
    for attr in ("txts", "texts"):
        if hasattr(raw, attr):
            return (
                _as_list(getattr(raw, attr)),
                _as_list(getattr(raw, "scores", None)),
                _as_list(getattr(raw, "boxes", None)),
            )
    return [], [], []


def _as_list(value: Any) -> list[Any]:
    """把 None / ndarray / list 统一成 list。"""
    if value is None:
        return []
    if isinstance(value, list):
        return value
    try:
        return list(value)
    except TypeError:
        return [value]


def _as_float(value: Any) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return 0.0


def _as_box(box: Any) -> list[list[int]]:
    if box is None:
        return []
    try:
        return [[int(x), int(y)] for x, y in box]
    except (TypeError, ValueError):
        return []


@functools.cache
def get_ocr_engine() -> OcrEngine:
    return OcrEngine()
