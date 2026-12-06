"""解码 OpenCV 图像，兼容 Windows 非 ASCII 路径。"""

from __future__ import annotations

import numpy as np


def load_bgr(path: str) -> np.ndarray | None:
    """读取图片为 BGR ndarray；文件为空或解码失败返回 None。"""
    import cv2

    # 先读字节再解码，绕过 cv2.imread 对 Windows 非 ASCII 路径的限制。
    buffer = np.fromfile(path, dtype=np.uint8)
    if buffer.size == 0:
        return None
    return cv2.imdecode(buffer, cv2.IMREAD_COLOR)
