"""依赖探测：报告 python 包与模型文件是否就位。

刻意只使用 importlib.util.find_spec / importlib.metadata，
不真正导入 onnxruntime、opencv 等重模块，因此探测本身是亚秒级的。
"""

from __future__ import annotations

import importlib.metadata
import importlib.util
from typing import Any

from .paths import (
    BUFFALO_DET_FILE,
    BUFFALO_REC_FILE,
    SIGLIP_TEXT_FILE,
    SIGLIP_TOKENIZER_FILE,
    SIGLIP_VISION_FILE,
    buffalo_dir,
    siglip_dir,
)

# Go 侧按这些 key 判断各能力是否可用（见 backend/internal/service/ai/status.go）
PACKAGE_KEYS = [
    ("onnxruntime", "onnxruntime"),
    ("numpy", "numpy"),
    ("PIL", "Pillow"),
    ("tokenizers", "tokenizers"),
    ("cv2", "opencv-python"),
    ("rapidocr", "rapidocr"),
]

# onnxruntime 有多个发行版（CPU / directml / gpu），模块名相同而 dist 名不同，
# 按此顺序取第一个已安装的版本号，避免探针结果只回退显示为 "installed"。
ORT_DISTRIBUTIONS = ["onnxruntime-directml", "onnxruntime-gpu", "onnxruntime"]

SIGLIP_MODELS = {
    "siglip_vision": SIGLIP_VISION_FILE,
    "siglip_text": SIGLIP_TEXT_FILE,
    "siglip_tokenizer": SIGLIP_TOKENIZER_FILE,
}


def _package_version(dist_name: str) -> str:
    try:
        return importlib.metadata.version(dist_name)
    except importlib.metadata.PackageNotFoundError:
        return "installed"
    except Exception:
        return "unknown"


def _onnxruntime_version() -> str:
    for dist_name in ORT_DISTRIBUTIONS:
        try:
            return importlib.metadata.version(dist_name)
        except importlib.metadata.PackageNotFoundError:
            continue
        except Exception:
            return "unknown"
    return "installed"


def collect_packages() -> dict[str, str]:
    packages: dict[str, str] = {}
    for module_name, dist_name in PACKAGE_KEYS:
        if importlib.util.find_spec(module_name) is None:
            continue
        packages[module_name] = (
            _onnxruntime_version() if module_name == "onnxruntime"
            else _package_version(dist_name)
        )
    return packages


def collect_models() -> dict[str, bool]:
    models: dict[str, bool] = {}
    directory = siglip_dir()
    for key, filename in SIGLIP_MODELS.items():
        models[key] = (directory / filename).is_file()

    buffalo = buffalo_dir()
    models["face_buffalo_l"] = (
        (buffalo / BUFFALO_DET_FILE).is_file() and (buffalo / BUFFALO_REC_FILE).is_file()
    )
    return models


def run_probe() -> dict[str, Any]:
    return {
        "ok": True,
        "packages": collect_packages(),
        "models": collect_models(),
    }
