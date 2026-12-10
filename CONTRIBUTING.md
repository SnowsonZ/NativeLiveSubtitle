# 贡献指南

感谢关注并参与 `LiveSubtitle` 的开发！本项目刻意保持轻量与零外部工程依赖，无需 Xcode 工程即可直接通过 `swiftc` 编译。

## 开发流程

1. **环境准备**：macOS 26.0+（Apple Silicon）以及 Xcode Command Line Tools（`xcode-select --install`）。
2. **修改源码**：按模块在 `Sources/App/`、`Sources/Audio/`、`Sources/Engine/`、`Sources/UI/` 下进行编辑。
3. **编译与校验**：
   ```bash
   bash scripts/build.sh
   ```
   确保脚本退出码为 `0`，输出 `Info.plist: OK`，且 `codesign --verify --deep --strict` 校验通过。
4. **本地安装与测试**：
   ```bash
   pkill -9 -x LiveSubtitle 2>/dev/null; sleep 1
   rm -rf /Applications/LiveSubtitle.app && cp -R build/LiveSubtitle.app /Applications/
   xattr -cr /Applications/LiveSubtitle.app && open -n /Applications/LiveSubtitle.app
   ```

## 编码规范

- **禁止在 SwiftUI 视图中使用 `@State` 宏**：裸 `swiftc -parse-as-library` 在部分 SDK 工具链下会展开失败；所有视图状态请统一作为 `@Published` 属性放在 `SubtitleViewModel`（`Sources/App/App.swift`）中。
- **控制推理延迟与资源开销**：`Qwen3-ASR` 为全缓冲重解码引擎，避免使用过短的 partial 间隔或过长的滚动音频窗口。
- **禁止提交非源码产物与敏感信息**：切勿将 `.app`、`.dylib`、`.gguf` 模型、本机绝对路径或 API 密钥提交到仓库。
- **保持 `UserDefaults` 向后兼容**：所有配置键统一使用 `NLS2.*`（见 `Sources/App/App.swift`），仅在明确需要迁移默认值时递增 `schemaVersion`。

## 提交 Pull Request

- 每个 PR 尽量聚焦单一缺陷修复或独立特性。
- 涉及界面调整（菜单栏弹窗、偏好设置或悬浮字幕条）时，请附上修改前后截图。
- 提交前请分别在 macOS 浅色模式与深色模式下确认显示效果。
