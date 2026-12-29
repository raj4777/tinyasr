# Meeting Transcriber (macOS)

Native Mac app that records meetings and transcribes them **on-device** with [TinyASR](../../../README.md). No audio is sent to a cloud ASR service.

## What it does

- Menu-bar item plus a main window (macOS 14+).
- Two recording modes:
  - **Online meeting**: microphone + system audio (Zoom / Teams / Meet). Mic lines are labeled **Me**; remote speech is diarized as Speaker 1, Speaker 2, …
  - **In-person / single mic**: built-in microphone only. Diarization runs on the whole mic track, including you. Enroll your voice so you are labeled **Me**.
- The app suggests a mode if system audio is silent (or unexpectedly active).
- Live transcript while recording (TinyASR streaming sessions), then a full-context cleanup pass after Stop.
- Per-segment language ID with `tinylid`, including mixed / code-switched meetings. Default expected languages: **English, Hindi, Russian**.
- Transcript view, copy, export `.txt` / `.md` / `.srt`.
- Past meetings stored under `~/Documents/MeetingTranscriber/<date-time>/`.

macOS 14 is the minimum because ScreenCaptureKit audio capture and SwiftUI `MenuBarExtra` are reliable there, and the Observation / current SwiftUI APIs we use need 14.

## Build

Requirements: Xcode command-line tools, Rust (`cargo`), Homebrew, `ffmpeg` (for the verify script).

```bash
brew install onnxruntime
cd apps/macos/MeetingTranscriber
./Scripts/build.sh
```

Outputs:

- `dist/MeetingTranscriber.app` (ad-hoc signed)
- `dist/mt-transcribe` (CLI harness)
- `dist/MeetingTranscriber.zip`

Unsigned / ad-hoc local builds are expected. Gatekeeper may ask you to right-click → Open the first time.

## Run

```bash
open dist/MeetingTranscriber.app
```

On first launch the app copies models from this repo’s `models/` folder when it can see them; otherwise it downloads from Hugging Face (`TelegramMessenger/TinyASR`) and the WeSpeaker speaker model.

Grant:

1. **Microphone** — required for every mode.
2. **Screen Recording** — required for Online meeting system-audio capture (ScreenCaptureKit).

If Screen Recording was denied, enable it in System Settings → Privacy & Security, then relaunch.

## CLI verification (no microphone)

```bash
./Scripts/verify.sh
```

This synthesizes English, Hindi, Russian, mixed-language, multi-speaker, and online mic+system samples with `say`, then runs `mt-transcribe`.

Manual example:

```bash
./dist/mt-transcribe \
  --repo-models ../../../models \
  --models /tmp/mt-models \
  --audio meeting.wav \
  --langs en,hi,ru \
  --mode in-person
```

## Language handling

TinyASR recognizes **exactly one language per session**. The app:

1. Splits speech with energy / VAD-style ranges.
2. Runs `tinylid` on each segment, optionally restricted to the languages you selected.
3. Loads the matching TinyASR pack (`en-ru-uk` covers English and Russian; `hi-mr-ur` covers Hindi).
4. Labels every transcript line with the detected language.

**Intra-sentence code-switching is not supported.** A Hindi sentence with a few English words is usually handled by the Hindi model (it keeps inline English). A true mid-sentence switch such as “let’s discuss बजट कल” is labeled with one language for that segment. Segment-level switching (English turn, then Hindi turn, then Russian turn) is supported.

Restricting expected languages improves ID accuracy. Keep English, Hindi, and Russian selected for the default mixed-meeting case.

## Speakers

Diarization uses WeSpeaker ResNet34 embeddings (ONNX, 256-d) plus agglomerative clustering. You can set an expected speaker count and rename speakers; names apply to the meeting and exports.

Limits: overlapping speech is not separated; similar voices, short turns, and far-field laptop mics reduce accuracy. Online mode trusts the mic track as **Me** and only clusters system audio. In-person mode clusters everyone on the single mic; enroll **Me** for auto-labeling.

The speaker model is downloaded on first run (~25 MB) from WeSpeaker / Hugging Face. WeSpeaker code is Apache-2.0; VoxCeleb-trained weights follow the dataset’s CC-BY-4.0 terms.

## Verification on this build

CLI checks used macOS `say` samples, 16 kHz mono:

| Sample | Result |
| --- | --- |
| English (`Samantha`) | `Good morning, everyone! Today we will review the product roadmap and the launch schedule.` |
| Hindi (`Lekha`) | Detected `hi`; Devanagari transcript with inline English words kept by the Hindi model |
| Russian (`Milena`) | `Здравствуйте! Сегодня мы обсудим план проекта и сроки запуска.` |
| Mixed EN → HI → RU | Segment LID labeled `en`, `hi`, `ru` in order and switched models |
| Hindi/English, Russian/English, Russian/Hindi pairs | Each turn kept its own language label |
| In-person 3-voice mic track | Three speakers separated; enrolled Samantha labeled **Me** |
| Online mic + system | Mic labeled **Me**, remote labeled **Speaker 1** |

Realtime factor on these short clips was about 0.05–0.07 (much faster than real time) on Apple Silicon.

## Known limitations

- Live capture cannot be exercised headlessly; use `mt-transcribe` / `verify.sh` for ASR checks.
- System audio needs Screen Recording permission and a real display session.
- First model download needs network; later runs are fully offline.
- TinyASR live sessions take one language at a time; the live view may lag a language switch by a couple of seconds until the cleanup pass.
- This build is ad-hoc signed, not notarized.
