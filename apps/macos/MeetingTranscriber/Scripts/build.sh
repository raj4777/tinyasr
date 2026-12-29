#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> Building TinyASR static library"
cargo build --release --features c-api

if [[ ! -d /opt/homebrew/opt/onnxruntime && ! -d /usr/local/opt/onnxruntime ]]; then
  echo "ONNX Runtime is required. Install it with: brew install onnxruntime" >&2
  exit 1
fi

ORT_PREFIX="/opt/homebrew/opt/onnxruntime"
[[ -d "$ORT_PREFIX" ]] || ORT_PREFIX="/usr/local/opt/onnxruntime"

echo "==> Building MeetingTranscriber (SwiftPM)"
cd "$APP_DIR"
swift build -c release

BIN="$APP_DIR/.build/release"
DIST="$APP_DIR/dist"
APP="$DIST/MeetingTranscriber.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$BIN/MeetingTranscriber" "$APP/Contents/MacOS/MeetingTranscriber"
cp "$BIN/mt-transcribe" "$DIST/mt-transcribe"
cp "$APP_DIR/Resources/Info.plist" "$APP/Contents/Info.plist"
ORT_LINK="$(otool -L "$APP/Contents/MacOS/MeetingTranscriber" | awk '/libonnxruntime/{print $1; exit}')"
ORT_FILE="$ORT_PREFIX/lib/$(basename "$ORT_LINK")"
if [[ ! -f "$ORT_FILE" ]]; then
  ORT_FILE="$ORT_PREFIX/lib/libonnxruntime.dylib"
fi
cp "$ORT_FILE" "$APP/Contents/Frameworks/libonnxruntime.1.dylib"
install_name_tool -id "@executable_path/../Frameworks/libonnxruntime.1.dylib" "$APP/Contents/Frameworks/libonnxruntime.1.dylib"
install_name_tool -change "$ORT_LINK" "@executable_path/../Frameworks/libonnxruntime.1.dylib" "$APP/Contents/MacOS/MeetingTranscriber"

# CLI: prefer a sibling Frameworks folder, then Homebrew.
mkdir -p "$DIST/Frameworks"
cp "$APP/Contents/Frameworks/libonnxruntime.1.dylib" "$DIST/Frameworks/"
chmod 755 "$APP/Contents/Frameworks/libonnxruntime.1.dylib" "$DIST/Frameworks/libonnxruntime.1.dylib"
CLI_LINK="$(otool -L "$DIST/mt-transcribe" | awk '/libonnxruntime/{print $1; exit}')"
install_name_tool -change "$CLI_LINK" "@executable_path/Frameworks/libonnxruntime.1.dylib" "$DIST/mt-transcribe"

codesign --force --sign - "$APP/Contents/Frameworks/libonnxruntime.1.dylib" || true
codesign --force --sign - "$DIST/Frameworks/libonnxruntime.1.dylib" || true
codesign --force --sign - --entitlements "$APP_DIR/Resources/MeetingTranscriber.entitlements" "$APP/Contents/MacOS/MeetingTranscriber" || true
codesign --force --sign - "$APP" || true
codesign --force --sign - "$DIST/mt-transcribe" || true

(
  cd "$DIST"
  rm -f MeetingTranscriber.zip
  zip -qry MeetingTranscriber.zip MeetingTranscriber.app mt-transcribe Frameworks
)

echo "Built $APP"
echo "CLI: $DIST/mt-transcribe"
echo "Zip: $DIST/MeetingTranscriber.zip"
