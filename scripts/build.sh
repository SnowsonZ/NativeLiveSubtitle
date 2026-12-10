#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="LiveSubtitle"
BUNDLE_ID="${BUNDLE_ID:-com.local.LiveSubtitle}"
BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"
FW_DIR="$CONTENTS_DIR/Frameworks"
TRANSCRIBE_LIB_DIR="${TRANSCRIBE_LIB_DIR:-$HOME/Library/Application Support/LiveSubtitle/lib}"
SIGN_ID="${SIGN_ID:--}"

echo "==> [1/6] 编译 Swift 源码 (v2.4 Ultra-Low-Latency VAD-Metal + 悬浮控制栏)..."
rm -f "$BUILD_DIR/$APP_NAME.zip"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR" "$FW_DIR"

SDK_PATH="$(xcrun --show-sdk-path)"
SWIFT_SOURCES=()
while IFS= read -r src; do
  SWIFT_SOURCES+=("$src")
done < <(find "$ROOT_DIR/Sources" -name '*.swift' | sort)

swiftc \
  -O \
  -parse-as-library \
  -sdk "$SDK_PATH" \
  -target arm64-apple-macosx26.0 \
  "${SWIFT_SOURCES[@]}" \
  -framework SwiftUI \
  -framework AppKit \
  -framework Speech \
  -framework Translation \
  -framework ScreenCaptureKit \
  -framework AVFoundation \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework NaturalLanguage \
  -framework Carbon \
  -framework Security \
  -o "$MACOS_DIR/$APP_NAME"

echo "==> [2/6] 嵌入 libtranscribe 动态库..."
cp "$ROOT_DIR/LICENSE" "$RES_DIR/LICENSE"
if [[ -f "$TRANSCRIBE_LIB_DIR/libtranscribe.dylib" ]]; then
  dylibs=(libtranscribe.dylib libggml.dylib libggml-base.dylib libggml-cpu.dylib libggml-metal.dylib)
  notices=(LICENSE ggml/LICENSE src/third_party/miniz/LICENSE src/third_party/silero_vad/LICENSE)
  for dylib in "${dylibs[@]}"; do
    if [[ ! -s "$TRANSCRIBE_LIB_DIR/$dylib" ]]; then
      echo "缺少 ${dylib}，请使用完整的 transcribe.cpp macOS arm64 Metal 发布包。" >&2
      exit 1
    fi
  done
  for notice in "${notices[@]}"; do
    if [[ ! -s "$TRANSCRIBE_LIB_DIR/licenses/$notice" ]]; then
      echo "缺少 licenses/${notice}，请保留 transcribe.cpp 发布包中的许可证文件。" >&2
      exit 1
    fi
  done
  for dylib in "${dylibs[@]}"; do
    cp "$TRANSCRIBE_LIB_DIR/$dylib" "$FW_DIR/"
  done
  for notice in "${notices[@]}"; do
    destination="$RES_DIR/ThirdPartyLicenses/transcribe.cpp/$notice"
    mkdir -p "$(dirname "$destination")"
    cp "$TRANSCRIBE_LIB_DIR/licenses/$notice" "$destination"
  done
  echo "    已嵌入 ${#dylibs[@]} 个动态库及第三方许可证。"
else
  echo "    ${TRANSCRIBE_LIB_DIR} 中没有 libtranscribe.dylib，跳过内置 Qwen3-ASR 动态库。"
fi

echo "==> [3/6] 准备应用图标 Resources/AppIcon.icns..."
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
elif [[ -d "$BUILD_DIR/AppIcon.iconset" ]]; then
  python3 - "$BUILD_DIR/AppIcon.iconset" "$RES_DIR/AppIcon.icns" <<'PY'
import os, struct, sys
iconset, out_path = sys.argv[1], sys.argv[2]
mapping = [
    ("icon_16x16.png", b"icp4"),
    ("icon_32x32.png", b"icp5"),
    ("icon_16x16@2x.png", b"ic11"),
    ("icon_32x32@2x.png", b"ic12"),
    ("icon_128x128.png", b"ic07"),
    ("icon_128x128@2x.png", b"ic13"),
    ("icon_256x256.png", b"ic08"),
    ("icon_256x256@2x.png", b"ic14"),
    ("icon_512x512.png", b"ic09"),
    ("icon_512x512@2x.png", b"ic10"),
]
chunks = []
for fname, tag in mapping:
    p = os.path.join(iconset, fname)
    if os.path.exists(p):
        data = open(p, "rb").read()
        chunks.append(tag + struct.pack(">I", len(data) + 8) + data)
body = b"".join(chunks)
with open(out_path, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(body) + 8) + body)
PY
  mkdir -p "$ROOT_DIR/Resources"
  cp "$RES_DIR/AppIcon.icns" "$ROOT_DIR/Resources/AppIcon.icns"
fi

echo "==> [4/6] Writing Info.plist (v2.4, MenuBar LSUIElement)..."
cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>LiveSubtitle</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LiveSubtitle</string>
    <key>CFBundleDisplayName</key>
    <string>LiveSubtitle</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.4</string>
    <key>CFBundleVersion</key>
    <string>240</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>用于本地实时捕获系统或指定应用的纯音频流以生成实时翻译字幕。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>用于麦克风模式下的本地实时语音识别与翻译。</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>用于本机离线实时语音转字幕与语种识别。</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>在开启画面明暗自适应时采样亮度，或在纯音频捕获不可用时通过 ScreenCaptureKit 捕获音频。</string>
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS_DIR/Info.plist"

echo "==> [5/6] Signing embedded Frameworks & app bundle..."
sign_options=(--force --sign "$SIGN_ID")
if [[ "$SIGN_ID" != "-" ]]; then
  sign_options+=(--options runtime --timestamp)
fi
for dylib in "$FW_DIR"/*.dylib; do
  [[ -f "$dylib" ]] || continue
  codesign "${sign_options[@]}" "$dylib"
done
codesign "${sign_options[@]}" --entitlements "$ROOT_DIR/scripts/LiveSubtitle.entitlements" "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "==> [6/6] 打包分发产物至 build/LiveSubtitle.zip..."
(cd "$BUILD_DIR" && ditto -c -k --sequesterRsrc --keepParent "$APP_NAME.app" "$APP_NAME.zip")

ls -lh "$BUILD_DIR/$APP_NAME.zip" "$MACOS_DIR/$APP_NAME" "$FW_DIR"
echo "==> Build v2.4 complete: $APP_DIR"
