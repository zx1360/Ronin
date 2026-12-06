"""Ronin 本地 AI 侧车。

NDJSON 预热请求（count=0）的响应：

    成功  {"ready": true, "models": [...]}
    失败  {"ready": false, "error": "..."}
"""

from __future__ import annotations

__all__ = ["__version__"]

__version__ = "1.0.0"
