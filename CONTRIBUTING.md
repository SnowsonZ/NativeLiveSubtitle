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
4. **本地启动与测试**。如果 LiveSubtitle 已在运行，请先从菜单栏退出，再从构建目录启动。
   ```bash
   open build/LiveSubtitle.app
   ```

改动涉及音频采集时，检查授权前后能否停止监听，并确认「指定应用」的目标不可用时会提示且停止启动。改动涉及打包时，验证无 Qwen 的构建与内置 Qwen 的构建，并检查 ZIP 内的许可证。

## 二进制分发

本地构建默认使用 ad-hoc 签名。对外分发使用自己的 Developer ID Application 证书和 Bundle ID。内置 Qwen 动态库时，按 [README](README.md#2-可选启用-qwen3-asr--silero-vad-引擎) 指定完整的上游解压目录，脚本会将项目及第三方许可证写入 App 的资源目录。

```bash
SIGN_ID='Developer ID Application: Your Name (TEAMID)' \
  BUNDLE_ID=com.example.LiveSubtitle bash scripts/build.sh
```

使用已配置的 `notarytool` 钥匙串配置提交 ZIP。 [Apple 公证指南](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

```bash
xcrun notarytool submit build/LiveSubtitle.zip --keychain-profile 'LiveSubtitle Notary' --wait
```

公证返回 `Accepted` 后，把票据附到 App 上并重新生成分发 ZIP。

```bash
xcrun stapler staple build/LiveSubtitle.app &&
  xcrun stapler validate build/LiveSubtitle.app &&
  ditto -c -k --sequesterRsrc --keepParent build/LiveSubtitle.app build/LiveSubtitle-release.zip
```

分发前请在干净的 macOS 26 环境解压并启动 `LiveSubtitle-release.zip`，检查麦克风授权，内置 Qwen 的版本还需验证库加载和识别。

## 编码规范

- **禁止在 SwiftUI 视图中使用 `@State` 宏**：裸 `swiftc -parse-as-library` 在部分 SDK 工具链下会展开失败；所有视图状态请统一作为 `@Published` 属性放在 `SubtitleViewModel`（`Sources/App/App.swift`）中。
- **控制推理延迟与资源开销**：`Qwen3-ASR` 为全缓冲重解码引擎，避免使用过短的 partial 间隔或过长的滚动音频窗口。
- **禁止提交非源码产物与敏感信息**：切勿将 `.app`、`.dylib`、`.gguf` 模型、本机绝对路径或 API 密钥提交到仓库。
- **保持 `UserDefaults` 向后兼容**：普通偏好键统一使用 `NLS2.*`（见 `Sources/App/App.swift`），仅在明确需要迁移默认值时递增 `schemaVersion`。API 密钥存入 macOS 钥匙串。

## 提交 Pull Request

- 每个 PR 尽量聚焦单一缺陷修复或独立特性。
- 涉及界面调整（菜单栏弹窗、偏好设置或悬浮字幕条）时，请附上修改前后截图。
- 提交前请分别在 macOS 浅色模式与深色模式下确认显示效果。
