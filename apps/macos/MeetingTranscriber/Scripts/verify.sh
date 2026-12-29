#!/bin/bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$APP_DIR/../../.." && pwd)"
DIST="$APP_DIR/dist"
WORK="${TMPDIR:-/tmp}/mt-verify"
MODELS="$WORK/models"
mkdir -p "$WORK" "$MODELS"

export DYLD_LIBRARY_PATH="/opt/homebrew/opt/onnxruntime/lib:/usr/local/opt/onnxruntime/lib:${DYLD_LIBRARY_PATH:-}"
CLI="$DIST/mt-transcribe"
if [[ ! -x "$CLI" ]]; then
  CLI="$APP_DIR/.build/release/mt-transcribe"
fi
if [[ ! -x "$CLI" ]]; then
  echo "Build the app first: $APP_DIR/Scripts/build.sh" >&2
  exit 1
fi

say_wav() {
  local voice="$1" text="$2" out="$3"
  local aiff="${out%.wav}.aiff"
  say -v "$voice" -o "$aiff" "$text"
  ffmpeg -y -i "$aiff" -ac 1 -ar 16000 "$out" >/dev/null 2>&1
}

echo "==> Generating sample audio"
say_wav Samantha "Good morning everyone. Today we will review the product roadmap and the launch schedule." "$WORK/en.wav"
say_wav Lekha "नमस्ते, आज हम मीटिंग में प्रोजेक्ट की प्रगति पर बात करेंगे।" "$WORK/hi.wav"
say_wav Milena "Здравствуйте, сегодня мы обсудим план проекта и сроки запуска." "$WORK/ru.wav"

# Mixed-language: English, then Hindi, then Russian, with short pauses.
ffmpeg -y -i "$WORK/en.wav" -i "$WORK/hi.wav" -i "$WORK/ru.wav" \
  -filter_complex "[0]apad=pad_dur=0.6[a];[1]apad=pad_dur=0.6[b];[2]apad=pad_dur=0.4[c];[a][b][c]concat=n=3:v=0:a=1" \
  -ac 1 -ar 16000 "$WORK/mixed.wav" >/dev/null 2>&1

# Single-channel multi-speaker: three distinct English voices in one mic track.
say_wav Samantha "Hello, this is Samantha speaking first about the budget." "$WORK/spk1.wav"
say_wav Daniel "Hi, Daniel here. I will cover the engineering timeline." "$WORK/spk2.wav"
say_wav Fred "And this is Fred. I have questions about hiring." "$WORK/spk3.wav"
ffmpeg -y -i "$WORK/spk1.wav" -i "$WORK/spk2.wav" -i "$WORK/spk3.wav" \
  -filter_complex "[0]apad=pad_dur=0.5[a];[1]apad=pad_dur=0.5[b];[2]apad=pad_dur=0.3[c];[a][b][c]concat=n=3:v=0:a=1" \
  -ac 1 -ar 16000 "$WORK/multi.wav" >/dev/null 2>&1

# Online-mode pair: local mic + remote system track.
say_wav Samantha "I am the local participant joining from my Mac." "$WORK/mic.wav"
say_wav Daniel "I am the remote participant on the call." "$WORK/system.wav"

run() {
  local name="$1"; shift
  echo
  echo "===== $name ====="
  "$CLI" --models "$MODELS" --repo-models "$ROOT/models" "$@"
}

run "English" --audio "$WORK/en.wav" --langs en --no-auto --mode in-person --out "$WORK/en.json"
run "Hindi" --audio "$WORK/hi.wav" --langs hi --no-auto --mode in-person --out "$WORK/hi.json"
run "Russian" --audio "$WORK/ru.wav" --langs ru --no-auto --mode in-person --out "$WORK/ru.json"
run "Mixed EN/HI/RU" --audio "$WORK/mixed.wav" --langs en,hi,ru --mode in-person --out "$WORK/mixed.json"
run "In-person multi-speaker" --audio "$WORK/multi.wav" --langs en --no-auto --mode in-person --speakers 3 --enroll-me "$WORK/spk1.wav" --out "$WORK/multi.json"
run "Online mic+system" --audio "$WORK/mic.wav" --system "$WORK/system.wav" --langs en --no-auto --mode online --speakers 2 --out "$WORK/online.json"

echo
echo "Verification artifacts are in $WORK"
