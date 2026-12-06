"""计算侧车推理线程数。"""

from __future__ import annotations

import os

MAX_THREADS = 8


def intra_op_threads() -> int:
    """为批处理分配推理线程，给日常使用留出余量。"""
    cores = os.cpu_count() or 4
    return max(1, min(MAX_THREADS, cores // 2))
