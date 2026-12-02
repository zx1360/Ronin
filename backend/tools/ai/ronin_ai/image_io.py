"""OpenCV 图片读取（兼容 Windows 非 ASCII 路径）。

Windows 上 cv2.imread 使用 ANSI 接口打开文件，遇到中文或表情路径会直接返回 None。
face 与 ocr 统一经 load_bgr 走 numpy.fromfile + cv2.imdecode 解码；embed 能力使用
PIL.Image.open 直接读取，不经过本模块。
"""

from __future__ import annotations

import numpy as np


def load_bgr(path: str) -> np.ndarray | None:
    """读取图片为 BGR ndarray；文件为空或解码失败返回 None。"""
    import cv2

    buffer = np.fromfile(path, dtype=np.uint8)
    if buffer.size == 0:
        return None
    return cv2.imdecode(buffer, cv2.IMREAD_COLOR)
