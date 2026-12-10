# LiveSubtitle

专为 Apple Silicon Mac 打造的轻量级原生实时字幕与离线翻译悬浮条。

支持系统、指定应用和麦克风音频，适合观影追剧、外语学习与跨国会议。

## 核心亮点

- **纯音频捕获**：优先使用 Core Audio Process Tap 采集系统或指定应用的音频。启用画面明暗自适应对比度，或 Process Tap 不可用时，使用 ScreenCaptureKit。
- **默认在本机处理**：语音识别和 Apple 系统翻译均在本机运行。首次使用前需要准备相关语音与翻译资源。
- **六语种实时互译**：支持 **中文（简体）、英语、日语、韩语、德语、意大利语**，支持源语种自动检测或手动锁定。
- **连贯沉浸的悬浮体验**：
  - 单键三态切换：**译文 / 双语 / 原文**（`⌥⌘B`）。
  - 默认鼠标点击穿透，不遮挡操作；悬停字幕按住 `⌘` 即可临时拖拽、缩放或一键复制。
  - 内置三套开箱预设：**观影沉浸**、**外语学习**、**跨国会议**，支持多显示器位置记忆。

## 引擎选型

### 语音识别（ASR）

| 引擎 | 硬件占用 | 适用场景 | 是否需额外配置 |
| --- | --- | --- | --- |
| **Apple 原生引擎（ANE）** | 极低（神经网络引擎，0% GPU） | 低功耗续航 | macOS 按需下载语音资源 |
| **Qwen3-ASR 0.6B（Metal + Silero VAD）** | 静音 0% GPU，说话时 Metal 极速推理 | 推荐主力：多语种准确率更高、断句更稳 | 需本地 GGUF 模型与动态库 |
| **Qwen3-ASR 0.6B（CPU / AMX）** | 全程 0% GPU | 游戏、剪辑或渲染等需要独占 GPU 的场景 | 需本地 GGUF 模型与动态库 |

### 实时翻译

- **Apple 系统离线翻译**（默认）：延迟约 15–40 ms，零 GPU 占用，纯离线。
- **OpenAI 兼容大模型翻译**（可选）：支持本地 `llama-server` / Ollama / MLX-LM 或云端 API，支持双句上下文润色与「Apple 极速草稿 + 大模型定稿」混合模式。

启用云端 LLM 翻译后，配置的服务会收到当前字幕原文和最近最多两句的原文、译文上下文。音频由本机识别。远程 API 须使用 HTTPS，本机回环地址可使用 HTTP，服务地址须直达接口。

修改 API 地址后，点击「应用地址」再填写密钥。密钥按 API 地址存入 macOS 钥匙串。升级后如需沿用旧版密钥，确认地址后选择「使用旧密钥」。

## 环境要求

- **系统与芯片**：macOS 26.0+，Apple Silicon（`arm64`）
- **编译工具**：包含 macOS 26 或更新 SDK 的 Xcode Command Line Tools（`xcode-select --install`）
- **离线语音资源**：首次使用 Apple 原生识别时，macOS 会按需联网下载所需语种的模型。
- **离线翻译包**：前往 *系统设置 → 通用 → 语言与地区 → 翻译语言*，预先下载需要互译的语言包。

## 快速开始

### 1. 从源码构建并启动

```bash
bash scripts/build.sh
open build/LiveSubtitle.app
```

脚本默认使用 ad-hoc 签名，输出 `build/LiveSubtitle.app` 和 `build/LiveSubtitle.zip`。重新构建前，请从菜单栏退出已运行的 LiveSubtitle。正式签名与公证步骤见 [贡献指南](CONTRIBUTING.md#二进制分发)。

### 2. 可选：启用 Qwen3-ASR + Silero VAD 引擎

下载以下文件，在下载目录用 `shasum -a 256 文件名` 核对 SHA-256。

| 可下载文件 | SHA-256 |
| --- | --- |
| [Qwen3-ASR-0.6B-Q8_0.gguf](https://huggingface.co/handy-computer/Qwen3-ASR-0.6B-gguf/resolve/7e7c69a577fa2725dfedbe34b5e999336e30a19b/Qwen3-ASR-0.6B-Q8_0.gguf)（Apache 2.0） | `f081b2d5e23bd669d92cc331d722a8a0681943b8e6f34b48996fd5c319b5acd8` |
| [silero-vad-v6.2-F32.gguf](https://huggingface.co/handy-computer/silero-vad-v6.2-gguf/resolve/a9b2d61c20ae4ddf3644edb34969e8185a485448/silero-vad-v6.2-F32.gguf)（MIT，可选） | `0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6` |
| [transcribe.cpp v0.5.2 动态库（macOS arm64 Metal）](https://github.com/handy-computer/transcribe.cpp/releases/download/v0.5.2/transcribe-native-0.5.2-macos-arm64-metal.tar.gz) | `e61421afccf8fb3d93154e6c84b518b485fb45a06e33038628555d96f8e720f7` |

1. 将 GGUF 放入 `~/Library/Application Support/LiveSubtitle/models/`，或在 **偏好设置 → 引擎与翻译** 中选择模型目录。
2. 解压动态库归档。内置动态库时，将包含 `libtranscribe.dylib`、`libggml*.dylib` 和 `licenses/` 的解压目录传给 `TRANSCRIBE_LIB_DIR=/path/to/transcribe-libs bash scripts/build.sh`。
3. 本地 ad-hoc 构建也可以在 **偏好设置 → 引擎与翻译** 中直接选择解压目录，或把动态库放入 `~/Library/Application Support/LiveSubtitle/lib/`。正式签名的构建应优先内置动态库，Hardened Runtime 默认要求外部库与主程序的 Team ID 一致。 [Apple 库校验文档](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation)
4. 在 **偏好设置 → 引擎与翻译** 中选择 Qwen3-ASR 的 Metal 或 CPU 模式。

缺少 Qwen 模型或动态库时，应用使用 Apple 原生识别。

## 权限说明

- **系统音频录制**用于「系统声音」和「指定应用」模式。请先选择要监听的应用，目标不可用时会提示并停止启动。
- **麦克风**用于「麦克风」模式。
- **屏幕录制**可能在 Core Audio Process Tap 不可用、回退至 ScreenCaptureKit 时请求。开启「画面明暗自适应对比度」时，ScreenCaptureKit 还会采样字幕区域的亮度。

## 全局快捷键

| 功能 | 快捷键 |
| --- | --- |
| 开始 / 停止监听 | `⌥⌘S` |
| 显示 / 隐藏字幕悬浮窗 | `⌥⌘H` |
| 切换显示模式（`译文 / 双语 / 原文`） | `⌥⌘B` |
| 切换鼠标点击穿透 | `⌥⌘T` |
| 循环切换停靠位置 | `⌥⌘D` |
| 临时唤出工具栏与拖拽 | 悬停字幕时按住 `⌘` |

## 常见问题

- **识别出原文但没有译文？** 请检查 *系统设置 → 通用 → 语言与地区 → 翻译语言* 中是否已下载对应语种的离线翻译包。
- **重新编译安装后音频捕获无反应？** 本地 ad-hoc 签名在重装后可能使旧授权失效，请在 *系统设置 → 隐私与安全性* 中取消勾选并重新开启 LiveSubtitle 的音频录制权限后重启应用。

## 开源协议

[MIT](LICENSE) © 2026 LiveSubtitle Contributors。内置动态库的构建随包附带第三方许可证。
