"""统一解析侧车模型路径，供只读探测和模型加载使用。"""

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
