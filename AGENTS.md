# AGENTS.md — Zero-Cost Agent Handoff Guide

Read this file first before modifying any code in `NativeLiveSubtitle`. It captures the exact architecture, build pipeline, verified native C ABI offsets, UI invariants, and compiler/macOS gotchas so any coding agent can take over immediately without rediscovering prior findings.

---

## 1. Project Identity & Stack

- **App**: `NativeLiveSubtitle` (v2.4, `LSUIElement` menu-bar macOS app)
- **Target**: `arm64-apple-macosx26.0` (Apple Silicon, macOS 26/27 SDK)
- **Build System**: Zero-Xcode bare `swiftc` via `build_and_install.sh` (no `.xcodeproj`, no `Package.swift`).
- **Core Pipeline**:
  `Audio Capture (Core Audio Process Tap / ScreenCaptureKit / AVAudioEngine)`
  → `ASR (Qwen3-ASR-0.6B-Q8_0.gguf + CPU Silero VAD v6.2 OR Apple SpeechAnalyzer)`
  → `Clause Stitching & Display Windowing (App.swift)`
  → `Translation (Apple TranslationSession OR OpenAI-compatible LLM)`
  → `Floating NSPanel Overlay (OverlayWindow.swift)`

---

## 2. File Map

| File | Responsibility | Key Symbols |
| --- | --- | --- |
| `Sources/App.swift` | Central state (`SubtitleViewModel`), `UserDefaults` persistence (`NLS2.*`, `schemaVersion = 241`), ASR/Translation orchestration, incomplete-clause stitching, `AppDelegate` & `@main` entry | `SubtitleViewModel`, `handleQwenASRResult`, `stitchClauses`, `isShortFragment`, `translateConfirmed`, `scheduleVolatileTranslation`, `AppDelegate.openSettingsWindow()` |
| `Sources/Models.swift` | All enums & value models | `AppLanguage` (with `flagEmoji`), `SourceLanguageMode` (with `compactIcon`), `SubtitleDisplayMode` (`translated`/`bilingual`/`sourceOnly`), `ASREngineMode`, `TranslationEngineMode`, `ScenePreset`, `DockPosition`, `SubtitleFontFamily` |
| `Sources/QwenASREngine.swift` | `dlopen`/`dlsym` wrapper around `libtranscribe.dylib` (v0.5.2) + Silero VAD v6.2 CPU gating + rolling PCM windowing | `QwenASREngine`, `ComputeBackend`, `ingest(buffer:)`, `evaluateSileroVADLocked`, `endsWithSentenceBoundary` |
| `Sources/AudioAndCapture.swift` | Pure-audio Core Audio Process Tap (`CATapDescription`), ScreenCaptureKit audio+luma delegate, silence sleep gate, PCM format converter | `CoreAudioTapCapture`, `SystemAudioAndLumaDelegate`, `SilenceSleepGate`, `AudioBroadcaster`, `AudioBufferConverter` |
| `Sources/TranslationEngine.swift` | Async HTTP/2 OpenAI-compatible LLM translator with 2-sentence rolling context & `<think>` stripping | `OpenAICompatibleTranslator`, `LLMTranslationConfig` |
| `Sources/LanguageScorer.swift` | Weighted confidence & `NLLanguageRecognizer` scoring for Apple `SpeechAnalyzer` auto-detect | `LanguageScorer` |
| `Sources/OverlayWindow.swift` | Borderless floating `NSPanel`, click-through + hover-`⌘` takeover, bottom-anchored HUD pill toolbar, inline continuation text rendering | `OverlayWindowController`, `DragCatcherView`, `SubtitleOverlayView`, `buildStabilizedPrimaryText` |
| `Sources/SettingsAndMenuUI.swift` | Compact Control-Center `MenuBarPopoverView` (`274pt` wide) & seamless split Bento-grid `SettingsView` (`764×516`) | `MenuBarPopoverView`, `SettingsSection`, `SettingsView` |
| `Sources/Hotkeys.swift` | Carbon global hotkeys (`⌥⌘S/H/B/T/D`) | `GlobalHotkeyManager`, `GlobalHotkeyAction` |
| `build_and_install.sh` | Compiles `Sources/*.swift`, embeds `*.dylib`, builds `Info.plist` + `AppIcon.icns`, signs with ad-hoc or local cert, verifies `codesign --verify --deep --strict`, exports to `/tmp/NativeLiveSubtitle.app` & `.zip` | `TRANSCRIBE_LIB_DIR` env var |
| `generate_icon.swift` | Generates `AppIcon_1024.png` / `AppIcon.iconset` programmatically | — |

---

## 3. Build, Sign & Safe Restart Commands

### Compile, Sign & Verify
```bash
bash build_and_install.sh
```
- Must exit `0`, print `Info.plist: OK`, and pass `codesign --verify --deep --strict`.
- Override dylib source directory if needed: `TRANSCRIBE_LIB_DIR=/path/to/libs bash build_and_install.sh`.

### Safe Local Install & Restart (IMPORTANT)
Never run `pkill` immediately followed by `rm -rf && cp -R && open` without a delay — LaunchServices races and fails with `_LSOpenURLsWithCompletionHandler() failed with error -600 (procNotFound)`. Always use:
```bash
pkill -9 -x NativeLiveSubtitle 2>/dev/null; sleep 1; rm -rf /Applications/NativeLiveSubtitle.app && cp -R /tmp/NativeLiveSubtitle.app /Applications/ && xattr -cr /Applications/NativeLiveSubtitle.app && open -n /Applications/NativeLiveSubtitle.app
```

---

## 4. Critical Gotchas & Invariants (Do Not Break)

### A. Bare `swiftc` Compiler Rules
1. **No `@State` macro in SwiftUI views**: Compiling with bare `swiftc -parse-as-library` fails on SwiftUI `@State` macro expansion in some SDK toolchains. Put all view state as `@Published` properties on `SubtitleViewModel` (`Sources/App.swift`).
2. **SwiftUI `HierarchicalShapeStyle` ternary**: Use explicit `Color.primary : Color.primary.opacity(...)`, never `.primary : .primary.opacity(...)`.

### B. Verified `libtranscribe.dylib` (v0.5.2) C ABI
- Loaded dynamically via `dlopen` from `Bundle.main.privateFrameworksPath` (fallback `/tmp/transcribe-metal/transcribe-native-macos-arm64-metal`).
- `transcribe_model_load_params`: offset **`0x08`** is `uint32_t backend` (`0` = Metal/auto, `1` = strict CPU).
- `transcribe_vad_result`: offset **`0x08`** is `Int32 n_probs`.
- `silero-vad-v6.2-F32.gguf` is always loaded with `backend = 1` (strict CPU): `~7.3 ms` per 1s audio, **0% GPU**.
- `Qwen3-ASR-0.6B-Q8_0.gguf` is **non-streaming full-buffer re-decode**: every partial call decodes the entire `utterancePCM` buffer. Empirical M4 Pro CPU-strict decode times: `0.5s` ≈ 308 ms, `1.0s` ≈ 214 ms, `2.0s` ≈ 292 ms, `3.0s` ≈ 482 ms, `4.0s` ≈ 376 ms.
- **Tuned Metal cadence** (`Sources/QwenASREngine.swift`): `minPartialSamples = 6400` (0.40s), `minNewSamplesForPartial = 6400` (0.40s), `partialIntervalSec = 0.42`, `silenceFinalizeSec = 0.50`, `sentenceEndSilenceSec = 0.34`, `maxUtteranceSamples = 72000` (4.5s). Raising `partialIntervalSec` to `0.85s` or `maxUtteranceSamples` to `6.5s` causes noticeable translation lag.

### C. Subtitle Coherence & Zero-Flicker Rules
- **Premature-period suppression**: `Qwen3-ASR` frequently appends `.` or `。` to 1–2 word fragments (e.g., `"So."`, `"所以。"`).
  - `QwenASREngine.endsWithSentenceBoundary` requires `>= 7` CJK chars or `>= 20` Latin chars before treating trailing `.?!` as a real sentence end.
  - `App.swift` (`isShortFragment`: `<= 6` CJK / `<= 22` Latin) strips trailing `.`/`。` and stitches short fragments into `incompleteSentencePrefix` (2.4s expiry, 72-char cap) using `stitchClauses` (1–3 word boundary overlap dedup).
- **Zero blank-out on stitched continuation**: When `!incompleteSentencePrefix.isEmpty` and a new partial arrives, ALWAYS copy `confirmedTranslatedText` into `volatileTranslatedText` before clearing `confirmedTranslatedText` so the overlay never flashes blank while re-translating.
- **Inline continuation**: `OverlayWindow.buildStabilizedPrimaryText` inserts `\n` only if `confirmed` ends with terminal punctuation (`.?!。？！`); otherwise it joins inline.

### D. Overlay Window & macOS UI Invariants
- **Bottom-anchored HUD toolbar**: In `SubtitleOverlayView`, the toolbar is placed **below** the subtitle inside a bottom-aligned `VStack` so subtitle line-wrapping grows upward without moving the toolbar. `DragCatcherView.hitTest` passes through `point.y <= 48` (AppKit bottom-origin coordinates) so HUD buttons stay clickable.
- **No outer dashed bounding box**: Keep the overlay panel clean with no debug/selection frame.
- **Player-bar avoidance**: `avoidBottomPlayerBar` defaults to `false` (`schemaVersion = 241`) so subtitles docked at the bottom do not dodge away when the cursor approaches.
- **Pure-audio default**: `CoreAudioTapCapture` runs whenever `adaptiveContrast == false` (zero video frames, zero macOS purple screen-sharing icon).
- **macOS SwiftUI `Menu` quirk**: Never place `HStack { Text; Image("chevron.down") }` inside `.menuStyle(.borderlessButton)` — macOS reverses icon order and drops backgrounds. Put single-child `Text` inside `Menu` and apply pill styling on an outer container.

---

## 5. UserDefaults Schema (`NLS2.*`)

Current `schemaVersion`: **`241`** (`Sources/App.swift`).
Key defaults:
- `asrEngine`: `.qwen3Metal` (auto-falls back to `.appleNative` if GGUF model is absent)
- `displayMode`: `.translated` (synced with legacy `showSourceText: Bool`)
- `subtitleFont`: `.system` (SF Pro), `fontSize`: `16`, `maxSubtitleWidth`: `400`, `backgroundOpacity`: `0.24`
- `textHuggingBackdrop`: `true`, `adaptiveContrast`: `false`, `autoAdjustHeight`: `true`
- `dockPosition`: `.bottom`, `clickThrough`: `true`, `avoidBottomPlayerBar`: `false`
- `minConfirmedHoldSeconds`: `1.0`, `silenceFadeSeconds`: `4.0`, `enableEnergySleep`: `true`

---

## 6. Model & Framework Locations (Local Dev)

- GGUF models: `~/Library/Application Support/hex/models/` (`Qwen3-ASR-0.6B-Q8_0.gguf`, `silero-vad-v6.2-F32.gguf`)
- Native dylibs (default build lookup): `/tmp/transcribe-metal/transcribe-native-macos-arm64-metal/` (override with `TRANSCRIBE_LIB_DIR`)
- Note: `SystemLanguageModel.default.availability` may return `unavailable(deviceNotEligible)` on some Macs/regions; do not assume Apple Foundation Models is available.
