# Contributing to NativeLiveSubtitle

Thank you for your interest in contributing! NativeLiveSubtitle is intentionally kept lightweight and dependency-free — it compiles directly with `swiftc` without requiring an Xcode project.

## Development Workflow

1. **Prerequisites**: macOS 26.0+ (Apple Silicon) and Xcode Command Line Tools (`xcode-select --install`).
2. **Edit sources** under `Sources/`.
3. **Build & verify**:
   ```bash
   bash build_and_install.sh
   ```
   Ensure the script exits with code `0`, `Info.plist: OK`, and `codesign --verify --deep --strict` passes.
4. **Install & test locally**:
   ```bash
   pkill -9 -x NativeLiveSubtitle 2>/dev/null; sleep 1
   rm -rf /Applications/NativeLiveSubtitle.app && cp -R /tmp/NativeLiveSubtitle.app /Applications/
   xattr -cr /Applications/NativeLiveSubtitle.app && open -n /Applications/NativeLiveSubtitle.app
   ```

## Coding Guidelines

- **No `@State` macros in SwiftUI views** when compiled with bare `swiftc -parse-as-library`; keep view state as `@Published` properties on `SubtitleViewModel` (`Sources/App.swift`).
- **Keep latency & resource usage in mind**: Qwen3-ASR runs full-buffer re-decode; avoid excessively short partial intervals or overly long rolling buffers.
- **Do not commit** `.app` bundles, `.dylib` binaries, `.gguf` models, personal paths, or API keys.
- **Preserve backward compatibility** in `UserDefaults` (`NLS2.*` keys in `Sources/App.swift`); bump `schemaVersion` only when migrating defaults intentionally.

## Submitting Changes

- Keep pull requests focused on a single bug fix or feature.
- Include before/after screenshots for UI changes (Menu Bar Popover, Preferences, or Subtitle Overlay).
- Verify both Light Mode and Dark Mode appearance on macOS.
