"""启动侧车协议循环，或通过 `--probe` 探测依赖。"""

from __future__ import annotations

import sys

from .protocol import main

if __name__ == "__main__":
    sys.exit(main())
