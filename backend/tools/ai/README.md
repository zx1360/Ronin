# Ronin AI 侧车（tools/ai）

为 Monarch 提供语义向量（SigLIP 2）、人脸检测/识别（buffalo_l）和 OCR（PP-OCR）的 Python 进程，按需启动、空闲退出。

## 安装

```powershell
pwsh -File .\install.ps1
```

重建 `.venv` 而保留已下载模型时用 `pwsh -File .\install.ps1 -Recreate -SkipModels`（未传 `-Python` 时优先使用本目录 `.python\python.exe`）。`-PipIndex` 覆盖清华镜像，`-HfEndpoint` 覆盖 `hf-mirror.com`。Monarch 依次查找 `AI_PYTHON`、本目录 `.venv`、PATH 中的 `python`。

- `models/` 存放 SigLIP 2（`onnx-community/siglip2-base-patch16-224-ONNX`）和 `buffalo_l`（`det_10g.onnx`、`w600k_r50.onnx`）；PP-OCR 随 `rapidocr` wheel 附带。
- 向量模型必须支持中文多语词表（SigLIP 2），不得退回无中文词表的 SigLIP 1。
- `vlm` / `cleanup` 通过 HTTP 调用本机 Ollama（不在本目录）；自拉 `ollama serve` 时需通过 `backend/.env` 的 `OLLAMA_MODELS` 指向真实模型目录。

## NDJSON 通信协议

Go 侧保持 stdin/stdout 复用进程，stderr 转发为日志，关闭 stdin 即退出进程：

```
→ {"v":1,"capability":"embed","count":2,"params":{"device":"auto"}}
→ {"id":"<媒体ID>","path":"<绝对路径>"}
← {"id":"<媒体ID>","ok":true,"result":{...}}
← {"id":"<媒体ID>","ok":false,"error":"RuntimeError: ..."}
```

- `count` 必填，用于界定批次边界；`count = 0` 为预热请求，加载模型后返回 `{"ready":true,"models":[...]}`（失败返回 `{"ready":false,"error":"..."}`）。
- 依赖探测：`.\.venv\Scripts\python.exe -m ronin_ai --probe`（仅走 `find_spec`/`metadata`，不加载模型）。

| capability | 输入 | result |
| --- | --- | --- |
| `embed` / `embed_text` | 图片路径 / 文本 | `{"dim":768,"scale":f,"vec":base64(int8)}` |
| `face` | 图片路径 | `{"faces":[{"bbox":[x1,y1,x2,y2],"det":f,"quality":f,"embedding":base64(float32[512])}]}` |
| `ocr` | 图片路径 | `{"text":"...","lines":[{"text":..,"score":..,"box":[[x,y],..]}]}` |

## 关键约束

- 人脸推理直接在 `onnxruntime` 上实现 SCRFD + ArcFace，不依赖需本地编译的 `insightface` 包。
- 向量使用 Gallery CLI 生成的 256 预览图（经 `PIL.Image.open` 读取）；人脸/OCR 优先使用 Monarch 按需生成的 1024 派生图，经 `image_io.load_bgr` 读取（兼容 Windows 中文路径）。
- `AI_DEVICE=auto` 时 `face` / `ocr` 优先走 DirectML（未支持算子回退 CPU）；`embed` / `embed_text` 固定走 CPU，以保持 `embeddings` 向量空间一致（切换 EP 须重算全库向量）。ONNX 线程数取逻辑核数一半且上限 8。
