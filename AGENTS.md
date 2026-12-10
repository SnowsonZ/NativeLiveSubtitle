# AGENTS.md — AI 编程助手零成本接手指南

修改 `LiveSubtitle` 任何代码前请先通读本文件。这里记录了项目的精确架构、构建流水线、已验证的原生 C ABI 偏移量、界面不变量以及编译器/系统踩坑总结，确保任何接手 Agent 无需重复排查即可直接开发。

---

## 1. 项目身份与技术栈

- **应用名称**：`LiveSubtitle`（v2.4，`LSUIElement` 菜单栏常驻 macOS 应用）
- **编译目标**：`arm64-apple-macosx26.0`（Apple Silicon，macOS 26/27 SDK）
- **构建体系**：零 Xcode 依赖，直接通过 `scripts/build.sh` 调用 `swiftc` 编译（无 `.xcodeproj`、无 `Package.swift`）。
- **核心数据流**：
  `音频捕获 (Core Audio Process Tap / ScreenCaptureKit / AVAudioEngine)`
  → `语音识别 (Qwen3-ASR-0.6B-Q8_0.gguf + CPU Silero VAD v6.2 或 Apple SpeechAnalyzer)`
  → `分句拼接与显示窗口控制 (Sources/App/App.swift)`
  → `翻译 (Apple TranslationSession 或 OpenAI 兼容 LLM)`
  → `悬浮 NSPanel 字幕窗 (Sources/UI/OverlayWindow.swift)`

---

## 2. 目录与模块映射

| 文件路径 | 核心职责 | 关键符号 |
| --- | --- | --- |
| `Sources/App/App.swift` | 核心状态机（`SubtitleViewModel`）、`UserDefaults` 持久化（`NLS2.*`，`schemaVersion = 241`）、ASR/翻译编排、残句拼接、`AppDelegate` 与 `@main` 入口 | `SubtitleViewModel`, `handleQwenASRResult`, `stitchClauses`, `isShortFragment`, `translateConfirmed`, `scheduleVolatileTranslation`, `AppDelegate.openSettingsWindow()` |
| `Sources/App/Models.swift` | 全部枚举与值类型定义 | `AppLanguage`（含 `flagEmoji`）、`SourceLanguageMode`（含 `compactIcon`）、`SubtitleDisplayMode`（`translated`/`bilingual`/`sourceOnly`）、`ASREngineMode`, `TranslationEngineMode`, `ScenePreset`, `DockPosition`, `SubtitleFontFamily` |
| `Sources/Audio/AudioAndCapture.swift` | 纯音频 Core Audio Process Tap（`CATapDescription`）、ScreenCaptureKit 音频与亮度采样代理、静音休眠门控、PCM 格式转换 | `CoreAudioTapCapture`, `SystemAudioAndLumaDelegate`, `SilenceSleepGate`, `AudioBroadcaster`, `AudioBufferConverter` |
| `Sources/Engine/QwenASREngine.swift` | `libtranscribe.dylib`（v0.5.2）动态加载封装 + Silero VAD v6.2 CPU 门控 + 滚动 PCM 窗口 | `QwenASREngine`, `ComputeBackend`, `ingest(buffer:)`, `evaluateSileroVADLocked`, `endsWithSentenceBoundary` |
| `Sources/Engine/TranslationEngine.swift` | 异步 HTTP/2 OpenAI 兼容 LLM 翻译器（含双句滚动上下文与 `<think>` 标签过滤） | `OpenAICompatibleTranslator`, `LLMTranslationConfig` |
| `Sources/Engine/LanguageScorer.swift` | Apple `SpeechAnalyzer` 自动语种检测的加权置信度与 `NLLanguageRecognizer` 评分器 | `LanguageScorer` |
| `Sources/UI/OverlayWindow.swift` | 无边框悬浮 `NSPanel`、点击穿透与悬停 `⌘` 接管、底部锚定 HUD 胶囊工具栏、行内续接文本渲染 | `OverlayWindowController`, `DragCatcherView`, `SubtitleOverlayView`, `buildStabilizedPrimaryText` |
| `Sources/UI/SettingsAndMenuUI.swift` | 紧凑控制中心风格 `MenuBarPopoverView`（`274pt` 宽）与无缝分栏 Bento 风格 `SettingsView`（`764×516`） | `MenuBarPopoverView`, `SettingsSection`, `SettingsView` |
| `Sources/UI/Hotkeys.swift` | Carbon 全局快捷键（`⌥⌘S/H/B/T/D`） | `GlobalHotkeyManager`, `GlobalHotkeyAction` |
| `Resources/AppIcon.icns` | 扁平三色声波字幕气泡应用图标 | — |
| `scripts/build.sh` | 编译 Swift 源码、生成 App、按需嵌入 Qwen 动态库和许可证、签名并打包至 `build/LiveSubtitle.{app,zip}` | `TRANSCRIBE_LIB_DIR`、`SIGN_ID`、`BUNDLE_ID` |
| `scripts/generate_icon.swift` | 程序化生成 16px–1024px 扁平图标集（`.iconset`） | — |

---

## 3. 构建与启动

退出运行中的 LiveSubtitle 后执行构建。脚本须以退出码 `0` 结束，输出 `Info.plist: OK`，并通过 `codesign --verify --deep --strict`。

```bash
bash scripts/build.sh
open build/LiveSubtitle.app
```

修改签名或打包时，按 [贡献指南](CONTRIBUTING.md#二进制分发) 核对动态库、许可证和公证流程。

---

## 4. 关键约束与踩坑记录（请勿破坏）

### A. 裸 `swiftc` 编译限制
1. **禁止在 SwiftUI 视图中使用 `@State` 宏**：在部分 SDK 工具链下，`swiftc -parse-as-library` 会因 `@State` 宏展开而编译失败。所有界面状态均需作为 `@Published` 属性放在 `SubtitleViewModel`（`Sources/App/App.swift`）中。
2. **SwiftUI `HierarchicalShapeStyle` 三元表达式**：必须显式书写 `Color.primary : Color.primary.opacity(...)`，切勿简写为 `.primary : .primary.opacity(...)`。

### B. 已验证的 `libtranscribe.dylib`（v0.5.2）C ABI
- 运行时通过 `dlopen` 动态加载，目录顺序见本文件第 6 节。
- `transcribe_model_load_params`：偏移量 **`0x08`** 为 `uint32_t backend`（`0` = Metal/自动，`1` = 严格 CPU）。
- `transcribe_vad_result`：偏移量 **`0x08`** 为 `Int32 n_probs`。
- `silero-vad-v6.2-F32.gguf` 始终以 `backend = 1`（严格 CPU）加载：每秒音频耗时约 `7.3 ms`，**0% GPU 占用**。
- `Qwen3-ASR-0.6B-Q8_0.gguf` 为**非流式全缓冲重解码**：每次 partial 都会重新解码整个 `utterancePCM` 缓冲区。M4 Pro 实测纯 CPU 耗时：`0.5s` ≈ 308 ms、`1.0s` ≈ 214 ms、`2.0s` ≈ 292 ms、`3.0s` ≈ 482 ms、`4.0s` ≈ 376 ms。
- **已调优的 Metal 节奏参数**（`Sources/Engine/QwenASREngine.swift`）：`minPartialSamples = 6400`（0.40s）、`minNewSamplesForPartial = 6400`（0.40s）、`partialIntervalSec = 0.42`、`silenceFinalizeSec = 0.50`、`sentenceEndSilenceSec = 0.34`、`maxUtteranceSamples = 72000`（4.5s）。若将 `partialIntervalSec` 调大至 `0.85s` 或 `maxUtteranceSamples` 调大至 `6.5s`，会引起明显翻译滞后。

### C. 字幕连贯性与防闪烁规则
- **短片段误切句号抑制**：`Qwen3-ASR` 经常给 1–2 个词的短片段强行加上 `.` 或 `。`（如 `"So."`、`"所以。"`）。
  - `QwenASREngine.endsWithSentenceBoundary` 要求至少 `>= 7` 个中日韩字符或 `>= 20` 个拉丁字符才将末尾 `.?!` 视为真正句末。
  - `App.swift`（`isShortFragment`：`<= 6` 个中日韩字符 / `<= 22` 个拉丁字符）会剥离末尾 `.`/`。` 并将其暂存至 `incompleteSentencePrefix`（2.4s 过期，上限 72 字符），再通过 `stitchClauses` 进行 1–3 词边界重叠去重拼接。
- **续接重译防空白闪烁**：当 `!incompleteSentencePrefix.isEmpty` 且新 partial 到达时，在清空 `confirmedTranslatedText` 之前，**必须**先将 `confirmedTranslatedText` 复制给 `volatileTranslatedText`，防止字幕在重译瞬间闪白。
- **行内续接渲染**：`OverlayWindow.buildStabilizedPrimaryText` 仅在 `confirmed` 以句末标点（`.?!。？！`）结尾时插入 `\n`，否则行内自然拼接。

### D. 悬浮窗与 macOS 界面不变量
- **底部锚定 HUD 工具栏**：在 `SubtitleOverlayView` 中，工具栏位于字幕文本**下方**的底部对齐 `VStack` 内，确保字幕换行增高时向上生长，工具栏位置稳固不动。`DragCatcherView.hitTest` 对 `point.y <= 48`（AppKit 底部原点坐标系）放行点击，保证 HUD 按钮可点击。
- **无外层虚线边框**：保持悬浮面板纯净，不绘制任何调试或选中虚线框。
- **播放器控制条避让**：`avoidBottomPlayerBar` 默认值为 `false`（`schemaVersion = 241`），确保停靠底部时鼠标靠近不会自动弹开。
- **音频采集范围**：`adaptiveContrast == false` 时优先使用 `CoreAudioTapCapture`，失败后按相同范围回退到 ScreenCaptureKit。只有自适应对比度使用屏幕帧输出。「指定应用」目标不可用时停止启动。异步启动阶段须响应停止。
- **macOS SwiftUI `Menu` 渲染怪癖**：切勿在 `.menuStyle(.borderlessButton)` 内部放置 `HStack { Text; Image("chevron.down") }`——macOS 会反转图标顺序并吞掉背景色。应在 `Menu` 内仅放单个 `Text`，将胶囊背景和边框加在外层容器上。

---

## 5. UserDefaults 配置结构（`NLS2.*`）

当前 `schemaVersion`：**`241`**（`Sources/App/App.swift`）。
核心默认值：
- `asrEngine`：Qwen 模型和动态库均可用时为 `.qwen3Metal`，其余情况为 `.appleNative`
- `displayMode`：`.translated`（与旧版 `showSourceText: Bool` 双向同步）
- `subtitleFont`：`.system`（SF Pro）、`fontSize`：`16`、`maxSubtitleWidth`：`400`、`backgroundOpacity`：`0.24`
- `textHuggingBackdrop`：`true`、`adaptiveContrast`：`false`、`autoAdjustHeight`：`true`
- `dockPosition`：`.bottom`、`clickThrough`：`true`、`avoidBottomPlayerBar`：`false`
- `minConfirmedHoldSeconds`：`1.0`、`silenceFadeSeconds`：`4.0`、`enableEnergySleep`：`true`

LLM API 密钥按 API 地址存入 macOS 钥匙串。

---

## 6. 本地开发模型与动态库路径

- GGUF 模型目录优先使用偏好设置指定的目录，其次为 `~/Library/Application Support/LiveSubtitle/models/`。仅在未指定目录且默认目录找不到 Qwen 模型时，回退查找旧版 `~/Library/Application Support/hex/models/`。
- 动态库按偏好设置指定目录、App 的 `Contents/Frameworks/`、运行时 `TRANSCRIBE_LIB_DIR`、`~/Library/Application Support/LiveSubtitle/lib/` 的顺序查找。
- 配置或升级 Qwen 时，先查 [README](README.md#2-可选启用-qwen3-asr--silero-vad-引擎) 的已验证版本和校验值。
