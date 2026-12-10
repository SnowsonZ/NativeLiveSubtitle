# LiveSubtitle

专为 Apple Silicon Mac 打造的轻量级原生实时字幕与离线翻译悬浮条。

100% 本机离线运行、纯音频无感捕获（不触发录屏与菜单栏紫色图标），适合观影追剧、外语学习与跨国会议。

## 核心亮点

- **纯音频无感捕获**：默认基于 Core Audio Process Tap 捕获**系统声音**或**指定单个应用**音频，不录屏、无紫色录屏指示器；同时支持**麦克风**输入。
- **隐私优先，默认完全离线**：语音识别与系统翻译均在本地完成，音频与文本不经过第三方服务器（仅在手动配置云端 LLM 接口时联网）。
- **六语种实时互译**：支持 **中文（简体）、英语、日语、韩语、德语、意大利语**，支持源语种自动检测或手动锁定。
- **连贯沉浸的悬浮体验**：
  - 单键三态切换：**译文 / 双语 / 原文**（`⌥⌘B`）。
  - 默认鼠标点击穿透，不遮挡操作；悬停字幕按住 `⌘` 即可临时拖拽、缩放或一键复制。
  - 内置三套开箱预设：**观影沉浸**、**外语学习**、**跨国会议**，支持多显示器位置记忆。

## 引擎选型

### 语音识别（ASR）

| 引擎 | 硬件占用 | 适用场景 | 是否需额外配置 |
| --- | --- | --- | --- |
| **Apple 原生引擎（ANE）** | 极低（神经网络引擎，0% GPU） | 零配置开箱即用、低功耗续航 | 无需配置 |
| **Qwen3-ASR 0.6B（Metal + Silero VAD）** | 静音 0% GPU，说话时 Metal 极速推理 | 推荐主力：多语种准确率更高、断句更稳 | 需本地 GGUF 模型与动态库 |
| **Qwen3-ASR 0.6B（CPU / AMX）** | 全程 0% GPU | 游戏、剪辑或渲染等需要独占 GPU 的场景 | 需本地 GGUF 模型与动态库 |

### 实时翻译

- **Apple 系统离线翻译**（默认）：延迟约 15–40 ms，零 GPU 占用，纯离线。
- **OpenAI 兼容大模型翻译**（可选）：支持本地 `llama-server` / Ollama / MLX-LM 或云端 API，支持双句上下文润色与「Apple 极速草稿 + 大模型定稿」混合模式。

## 环境要求

- **系统与芯片**：macOS 26.0+，Apple Silicon（`arm64`）
- **编译工具**：Xcode Command Line Tools（`xcode-select --install`）
- **离线翻译包**：前往 *系统设置 → 通用 → 语言与地区 → 翻译语言*，预先下载需要互译的语言包。

## 快速开始

### 1. 零配置构建（使用 Apple 原生识别 + 离线翻译）

```bash
# 编译、签名并输出至 build/LiveSubtitle.app
bash scripts/build.sh

# 安全安装并启动
pkill -9 -x LiveSubtitle 2>/dev/null; sleep 1
rm -rf /Applications/LiveSubtitle.app && cp -R build/LiveSubtitle.app /Applications/
xattr -cr /Applications/LiveSubtitle.app && open -n /Applications/LiveSubtitle.app
```

> 如需使用自己的开发者证书或自定义 Bundle ID，可传参：`BUNDLE_ID=com.yourname.LiveSubtitle bash scripts/build.sh`。

### 2. 可选：启用 Qwen3-ASR + Silero VAD 引擎

1. 准备以下模型文件（默认放入 `~/Library/Application Support/LiveSubtitle/models/`，或在 **偏好设置 → 引擎与翻译** 中任意选择本地模型目录）：
   - `Qwen3-ASR-0.6B-Q8_0.gguf`（或其他 `Qwen3-ASR*.gguf`）
   - `silero-vad-v6.2-F32.gguf`（或其他 `silero-vad*.gguf`）
2. 动态库（`libtranscribe.dylib` 与 `libggml*.dylib`）支持以下任一方式加载：
   - **编译时内置**：`TRANSCRIBE_LIB_DIR=/path/to/transcribe-libs bash scripts/build.sh`
   - **运行时指定**：放入 `~/Library/Application Support/LiveSubtitle/lib/`，或在 **偏好设置 → 引擎与翻译** 中直接选择动态库目录。

若未配置模型或动态库，应用会自动回退至 Apple 原生引擎，不影响正常构建与使用。

## 权限说明

LiveSubtitle 遵循最小权限原则，仅在对应功能启用时向系统申请权限：

- **系统音频录制**：用于「系统声音」与「指定应用」模式（纯音频捕获，不涉及屏幕画面）。
- **语音识别**：用于 Apple 原生语音识别引擎。
- **麦克风**：仅在切换至「麦克风」模式时使用。
- **屏幕录制（默认不需要）**：仅当你手动开启「画面明暗自适应对比度」时才会请求，用于采样字幕区域亮度。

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
- **双击打开提示“无法验证开发者”？** 请先执行 `xattr -cr /Applications/LiveSubtitle.app` 清除隔离属性后再启动。

## 开源协议

MIT © 2026 LiveSubtitle Contributors
