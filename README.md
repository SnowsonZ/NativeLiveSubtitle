# NativeLiveSubtitle

A native macOS (Apple Silicon) real-time audio transcription and live subtitle translation overlay built with Swift, SwiftUI, AppKit, Core Audio Process Taps, Apple Translation, and optional local GGML `Qwen3-ASR` + `Silero VAD`.

专为 Apple Silicon Mac 打造的原生实时字幕与离线翻译悬浮条：超低延迟、纯音频无感捕获（无紫色录屏图标）、整句连贯渲染与极简控制中心交互。

## Features

- **Pure-Audio System & Per-App Capture**: Uses macOS Core Audio Process Taps by default — captures system audio or a single app without triggering screen recording or the purple menu-bar indicator. Also supports Microphone input and optional ScreenCaptureKit luminance sampling.
- **3 Local Offline ASR Engines**:
  - **Qwen3-ASR 0.6B (Metal + Silero VAD)** *(recommended)*: CPU-only Silero VAD v6.2 gates silence (0% GPU on silence) with fast Metal inference during speech and strong multilingual accuracy (ZH / EN / JA / KO / DE / IT).
  - **Qwen3-ASR 0.6B (0% GPU · CPU/AMX)**: Strict CPU/AMX execution for zero GPU contention during gaming or video rendering.
  - **Apple Native SpeechAnalyzer (ANE)**: True streaming on the Neural Engine with minimal CPU/GPU footprint.
- **2 Translation Backends**:
  - **Apple Offline Translation** *(default)*: ~15–40 ms latency, 0% GPU, 100% on-device.
  - **OpenAI-Compatible LLM** *(local `llama-server` / Ollama / MLX-LM or cloud APIs)*: Supports rolling 2-sentence context and hybrid mode (Apple instant draft preview + LLM finalized polish).
- **Coherent Subtitle Reading**: Sentence-aware silence detection, short-fragment premature-period suppression, cross-clause overlap deduplication, and inline continuation rendering.
- **Immersive Overlay UX**:
  - Bottom-anchored dark frosted HUD toolbar (never drifts when subtitle height changes).
  - Click-through by default; hold `⌘` while hovering to temporarily drag, resize, copy, or toggle controls.
  - Single-button 3-way display mode cycling: **译文 / 双语 / 原文** (`Translated / Bilingual / Source`).
  - One-click scene presets (**观影沉浸 / 外语学习 / 跨国会议**) and multi-monitor position memory.

## Requirements

- **macOS 26.0+** on **Apple Silicon (`arm64`)**
- **Xcode Command Line Tools** (`swiftc`, `codesign`, `plutil`)
- **Offline Translation Language Packs**: Download your desired language pairs in *System Settings → General → Language & Region → Translation Languages*.
- **Optional (for Qwen3-ASR + Silero VAD engines)**:
  - Models placed in `~/Library/Application Support/hex/models/`:
    - `Qwen3-ASR-0.6B-Q8_0.gguf`
    - `silero-vad-v6.2-F32.gguf`
  - Native GGML/transcribe dylibs (`libtranscribe.dylib`, `libggml*.dylib`) in `TRANSCRIBE_LIB_DIR` (defaults to `/tmp/transcribe-metal/transcribe-native-macos-arm64-metal`). If absent, the app builds cleanly and automatically falls back to Apple Native `SpeechAnalyzer`.

## Quick Start

```bash
# 1. Build, sign, and export to /tmp/NativeLiveSubtitle.app
bash build_and_install.sh

# Optional: specify a custom libtranscribe dylib directory
TRANSCRIBE_LIB_DIR=/path/to/transcribe-libs bash build_and_install.sh

# 2. Safely install & launch (avoids LaunchServices -600 race condition)
pkill -9 -x NativeLiveSubtitle 2>/dev/null; sleep 1
rm -rf /Applications/NativeLiveSubtitle.app && cp -R /tmp/NativeLiveSubtitle.app /Applications/
xattr -cr /Applications/NativeLiveSubtitle.app && open -n /Applications/NativeLiveSubtitle.app
```

## Global Hotkeys

| Action | Shortcut |
| --- | --- |
| Start / Stop Listening | `⌥⌘S` |
| Show / Hide Subtitle Overlay | `⌥⌘H` |
| Cycle Display Mode (`译文 / 双语 / 原文`) | `⌥⌘B` |
| Toggle Click-Through | `⌥⌘T` |
| Cycle Dock Position | `⌥⌘D` |
| Temporary HUD & Drag Override | Hold `⌘` while hovering subtitle |

## Project Structure

```text
NativeLiveSubtitle/
├── Sources/
│   ├── App.swift                 # SubtitleViewModel, pipelines, clause stitching, AppDelegate
│   ├── Models.swift              # Languages, display modes, presets, engine enums
│   ├── AudioAndCapture.swift     # Core Audio Process Tap, ScreenCaptureKit, SilenceSleepGate
│   ├── QwenASREngine.swift       # Dynamic libtranscribe.dylib + Silero VAD v6.2 engine
│   ├── TranslationEngine.swift   # OpenAI-compatible LLM translator with rolling context
│   ├── LanguageScorer.swift      # Multilingual confidence & script-sanity scoring
│   ├── OverlayWindow.swift       # Floating NSPanel, bottom HUD toolbar, click-through logic
│   ├── SettingsAndMenuUI.swift   # MenuBarPopoverView & Bento-grid Preferences window
│   └── Hotkeys.swift             # Carbon global hotkeys
├── build_and_install.sh          # Zero-Xcode swiftc build, bundle, codesign & verify script
├── generate_icon.swift           # Programmatic macOS app icon generator
├── AGENTS.md                     # Zero-cost handoff guide for AI coding agents
├── CONTRIBUTING.md               # Contributor workflow & conventions
└── LICENSE                       # MIT License
```

## Contributing & AI Agent Handoff

- Human contributors: see [`CONTRIBUTING.md`](CONTRIBUTING.md).
- AI coding agents (Claude Code, Codex, Gemini, Cursor, etc.): read [`AGENTS.md`](AGENTS.md) first for architecture invariants, C ABI offsets, and compiler gotchas.

## License

MIT © 2026 NativeLiveSubtitle Contributors
