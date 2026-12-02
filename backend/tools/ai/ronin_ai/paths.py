"""侧车目录解析与模型文件名真源。

所有产物统一放在 tools/ai/ 下，便于整体删除与迁移；本模块的路径函数均为纯只读，
不自动创建目录，保证 `--probe` 无写盘副作用。

目录布局：
    tools/ai/.python/              可选本地基础 Python（未传 -Python 时供 install.ps1 优先选用）
    tools/ai/.venv/                独立虚拟环境（可整个删除回滚）
    tools/ai/models/siglip/        SigLIP 2 双塔 ONNX + 分词器
    tools/ai/models/buffalo_l/     SCRFD / ArcFace 人脸检测与识别模型
"""

from __future__ import annotations

from pathlib import Path

PACKAGE_DIR = Path(__file__).resolve().parent
ROOT_DIR = PACKAGE_DIR.parent

SIGLIP_VISION_FILE = "vision_model_quantized.onnx"
SIGLIP_TEXT_FILE = "text_model_quantized.onnx"
SIGLIP_TOKENIZER_FILE = "tokenizer.json"
SIGLIP_PREPROCESSOR_FILE = "preprocessor_config.json"

BUFFALO_DET_FILE = "det_10g.onnx"
BUFFALO_REC_FILE = "w600k_r50.onnx"


def models_dir() -> Path:
    return ROOT_DIR / "models"


def siglip_dir() -> Path:
    return models_dir() / "siglip"


def buffalo_dir() -> Path:
    return models_dir() / "buffalo_l"
