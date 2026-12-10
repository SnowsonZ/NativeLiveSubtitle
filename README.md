# LiveSubtitle

专为 Apple Silicon Mac 打造的原生实时语音识别与离线字幕翻译悬浮条。基于 Swift、SwiftUI、AppKit、Core Audio Process Taps 与 Apple Translation 构建，并支持接入本地 GGML `Qwen3-ASR` + `Silero VAD`。

## 核心特性

- **纯音频系统与指定应用捕获**：默认使用 macOS Core Audio Process Taps，只捕获系统或单个应用的音频流，不触发屏幕录制，菜单栏不会出现紫色录屏图标；同时支持麦克风输入及可选 ScreenCaptureKit 画面明暗自适应采样。
- **三套本地离线语音识别引擎**：
  - **Qwen3-ASR 0.6B (Metal + Silero VAD)** *（推荐）*：纯 CPU 运行 Silero VAD v6.2 门控静音（静音时 GPU 0% 占用），仅在人声窗口触发 Metal 加速识别，多语种（中 / 英 / 日 / 韩 / 德 / 意）准确率高。
  - **Qwen3-ASR 0.6B (0% GPU · CPU/AMX)**：严格限制在 CPU/AMX 执行，游戏或视频渲染场景零显卡争抢。
  - **Apple 原生 SpeechAnalyzer (ANE)**：运行于神经网络引擎的流式识别，CPU/GPU 占用极低。
- **双模式翻译后端**：
  - **Apple 离线系统翻译** *（默认）*：延迟约 15–40 ms，0% GPU 占用，100% 本地完成。
  - **OpenAI 兼容大模型翻译**（支持本地 `llama-server` / Ollama / MLX-LM 或云端 API）：支持双句滚动上下文与混合模式（Apple 极速草稿预览 + 大模型润色定稿）。
- **连贯字幕阅读体验**：句末停顿感知、短片段误切句号抑制、跨分句重叠词去重与行内续接渲染，避免长句频繁闪断。
- **沉浸式悬浮交互**：
  - 底部锚定深色磨砂 HUD 工具栏，字幕增高时工具栏位置始终稳定不漂移。
  - 默认支持鼠标点击穿透；悬停字幕时按住 `⌘` 即可临时拖拽、缩放、复制或切换控制项。
  - 单按钮三态循环切换：**译文 / 双语 / 原文**。
  - 一键切换场景预设（**观影沉浸 / 外语学习 / 跨国会议**），支持多显示器位置记忆。

## 运行环境与依赖

- **系统要求**：macOS 26.0+，**Apple Silicon (`arm64`)**
- **编译工具**：Xcode Command Line Tools（`swiftc`、`codesign`、`plutil`）
- **离线翻译语言包**：请在 *系统设置 → 通用 → 语言与地区 → 翻译语言* 中预先下载所需语种包。
- **可选（启用 Qwen3-ASR + Silero VAD 引擎）**：
  - 将模型文件放入 `~/Library/Application Support/hex/models/`：
    - `Qwen3-ASR-0.6B-Q8_0.gguf`
    - `silero-vad-v6.2-F32.gguf`
  - 将 `libtranscribe.dylib` 与 `libggml*.dylib` 置于 `TRANSCRIBE_LIB_DIR`（默认路径为 `/tmp/transcribe-metal/transcribe-native-macos-arm64-metal`）。若未检测到模型或动态库，应用仍可正常构建并自动回退至 Apple 原生 `SpeechAnalyzer`。

## 快速开始

```bash
# 1. 编译、签名并导出至 /tmp/LiveSubtitle.app
bash scripts/build.sh

# 可选：自定义 libtranscribe 动态库目录
TRANSCRIBE_LIB_DIR=/path/to/transcribe-libs bash scripts/build.sh

# 2. 安全安装并启动（避免 LaunchServices -600 竞态错误）
pkill -9 -x LiveSubtitle 2>/dev/null; sleep 1
rm -rf /Applications/LiveSubtitle.app && cp -R /tmp/LiveSubtitle.app /Applications/
xattr -cr /Applications/LiveSubtitle.app && open -n /Applications/LiveSubtitle.app
```

## 全局快捷键

| 功能 | 快捷键 |
| --- | --- |
| 开始 / 停止监听 | `⌥⌘S` |
| 显示 / 隐藏字幕悬浮窗 | `⌥⌘H` |
| 切换显示模式（`译文 / 双语 / 原文`） | `⌥⌘B` |
| 切换鼠标点击穿透 | `⌥⌘T` |
| 循环切换停靠位置 | `⌥⌘D` |
| 临时唤出工具栏与拖拽 | 悬停字幕时按住 `⌘` |

## 项目目录结构

```text
LiveSubtitle/
├── Sources/
│   ├── App/
│   │   ├── App.swift                 # SubtitleViewModel、管线调度、分句拼接与 @main 入口
│   │   └── Models.swift              # 语种、显示模式、场景预设、引擎与样式枚举
│   ├── Audio/
│   │   └── AudioAndCapture.swift     # Core Audio Process Tap、ScreenCaptureKit 采样、静音门控
│   ├── Engine/
│   │   ├── QwenASREngine.swift       # libtranscribe.dylib 动态加载与 Silero VAD v6.2 引擎
│   │   ├── TranslationEngine.swift   # OpenAI 兼容 LLM 翻译器（双句滚动上下文）
│   │   └── LanguageScorer.swift      # 多语种置信度与字形脚本评分器
│   └── UI/
│       ├── OverlayWindow.swift       # 悬浮字幕 NSPanel、底部 HUD 工具栏与穿透逻辑
│       ├── SettingsAndMenuUI.swift   # 菜单栏控制中心弹窗与 Bento 偏好设置窗口
│       └── Hotkeys.swift             # Carbon 全局快捷键管理
├── Resources/
│   └── AppIcon.icns                  # 扁平声波字幕应用图标
├── scripts/
│   ├── build.sh                      # 零 Xcode 依赖的 swiftc 编译、签名与校验脚本
│   └── generate_icon.swift           # 程序化生成扁平应用图标脚本
├── AGENTS.md                         # AI 编程助手零成本接手指南
├── CONTRIBUTING.md                   # 贡献指南与开发规范
└── LICENSE                           # MIT 开源协议
```

## 参与贡献与 AI Agent 接手

- 开发者贡献流程与代码规范请查阅 [`CONTRIBUTING.md`](CONTRIBUTING.md)。
- AI 编程助手（Codex、Gemini、Cursor 等）在修改代码前请优先阅读 [`AGENTS.md`](AGENTS.md)，以了解架构不变量、C ABI 偏移量与编译器注意事项。

## 开源协议

MIT © 2026 LiveSubtitle Contributors
