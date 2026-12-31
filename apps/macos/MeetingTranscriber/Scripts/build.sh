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
FW="$APP/Contents/Frameworks"
cp "$ORT_FILE" "$FW/libonnxruntime.1.dylib"
chmod 755 "$FW/libonnxruntime.1.dylib"

# Homebrew's ONNX Runtime needs many other Homebrew libraries. Copy them all in, so the app also
# runs on a Mac without Homebrew and survives `brew upgrade`.
brew_deps() { otool -L "$1" | awk 'NR>1 && ($1 ~ /^\/opt\/homebrew\// || $1 ~ /^\/usr\/local\// || $1 ~ /^@rpath\//){print $1}'; }
queue=("$FW/libonnxruntime.1.dylib")
while ((${#queue[@]})); do
  lib="${queue[0]}"; queue=("${queue[@]:1}")
  args=(-id "@rpath/$(basename "$lib")")
  while read -r dep; do
    [[ -n "$dep" ]] || continue
    name="$(basename "$dep")"
    [[ "$name" == "$(basename "$lib")" ]] && continue
    args+=(-change "$dep" "@loader_path/$name")
    if [[ ! -f "$FW/$name" ]]; then
      src="$dep"
      if [[ "$dep" == @rpath/* ]]; then src="$(ls "${ORT_PREFIX%/opt/*}"/opt/*/lib/"$name" 2>/dev/null | head -1)"; fi
      [[ -f "$src" ]] || { echo "Missing library $dep needed by $lib" >&2; exit 1; }
      cp "$src" "$FW/$name"; chmod 755 "$FW/$name"
      queue+=("$FW/$name")
    fi
  done < <(brew_deps "$lib")
  install_name_tool "${args[@]}" "$lib" 2>/dev/null
done
install_name_tool -change "$ORT_LINK" "@executable_path/../Frameworks/libonnxruntime.1.dylib" "$APP/Contents/MacOS/MeetingTranscriber"

rm -rf "$DIST/Frameworks"
cp -R "$FW" "$DIST/Frameworks"
CLI_LINK="$(otool -L "$DIST/mt-transcribe" | awk '/libonnxruntime/{print $1; exit}')"
install_name_tool -change "$CLI_LINK" "@executable_path/Frameworks/libonnxruntime.1.dylib" "$DIST/mt-transcribe"

codesign --force --sign - "$FW"/*.dylib "$DIST"/Frameworks/*.dylib 2>/dev/null
codesign --force --sign - --entitlements "$APP_DIR/Resources/MeetingTranscriber.entitlements" "$APP"
codesign --force --sign - "$DIST/mt-transcribe"
codesign --verify --deep --strict "$APP"

(
  cd "$DIST"
  rm -f MeetingTranscriber.zip
  zip -qry MeetingTranscriber.zip MeetingTranscriber.app mt-transcribe Frameworks
)

echo "Built $APP"
echo "CLI: $DIST/mt-transcribe"
echo "Zip: $DIST/MeetingTranscriber.zip"
