# Meeting Transcriber (macOS)

Native Mac app that records meetings and transcribes them **on-device** with [TinyASR](../../../README.md). No audio is sent to a cloud ASR service.

## What it does

- Menu-bar item plus a main window. Minimum OS is **macOS 14.2**, because Core Audio process taps (`AudioHardwareCreateProcessTap`) arrived in 14.2.
- Two recording modes:
  - **Online meeting**: microphone + system audio (Zoom / Teams / Meet). Mic lines are labeled **Me**; remote speech is diarized as Speaker 1, Speaker 2, …
  - **In-person / single mic**: built-in microphone only. Diarization runs on the whole mic track, including you. Enroll your voice so you are labeled **Me**.
- Mic on/off toggle in the window, menu bar, and **Shift-Cmd-M**. Turning it off releases this app’s mic capture only.
- Live transcript while recording, then a full-context cleanup pass after Stop.
- Per-meeting and per-stream language selection (all TinyASR languages in the picker; English / Hindi / Russian presets), or Auto-detect. Online mode can use different language sets for mic vs system audio.
- Transcript correction editor: playback, follow-along highlight, inline edits, speaker reassignment, language relabel, segment re-transcribe, split/merge, timestamp nudge, find & replace, undo/redo, custom correction list.
- Text highlights (important / action item / question) with optional notes, a highlights sidebar, and marked exports.
- Save / Save As / Open / Export (`.txt`, `.md`, `.srt`, `.rtf`, `.docx`) and audio export.
- Import an audio or video file by drag-and-drop or File → Import.
- Every meeting keeps mic, system (online), and mixed audio. Recording is written incrementally so a crash can be recovered on next launch.

## Build

Requirements: Xcode command-line tools, Rust (`cargo`), Homebrew, `ffmpeg` (for the verify script).

```bash
brew install onnxruntime
cd apps/macos/MeetingTranscriber
./Scripts/build.sh
```

Outputs: `dist/MeetingTranscriber.app` (ad-hoc signed), `dist/mt-transcribe`, `dist/MeetingTranscriber.zip`.

## Run

```bash
open dist/MeetingTranscriber.app
```

On first launch:

1. Allow **Microphone**.
2. For online meetings, allow **System Audio Recording**. If asked, choose the system-audio prompt. This app does **not** request Screen Recording.
3. If system audio was denied: System Settings → Privacy & Security → Screen & System Audio Recording → **System Audio Recording Only** → enable Meeting Transcriber.

The app copies models from this repo’s `models/` folder when it can see them; otherwise it downloads from Hugging Face.

## Works alongside Teams/Zoom

- System audio is captured with a **Core Audio process tap**, not ScreenCaptureKit. A global tap records other apps’ output (excluding this app). That follows the audio the call app plays, whether the Mac is on built-in speakers, headphones, AirPods, or a USB/Bluetooth headset.
- If the output device changes mid-meeting, the app rebuilds the private aggregate device used as the tap clock and keeps recording. The tap itself is process-based, so remote speech is not limited to one hardware output.
- The microphone is opened with AVAudioEngine in shared mode. The app does **not** hog the device, does **not** change the system default input/output, sample rate, or volume, and does **not** enable voice-processing I/O (`setVoiceProcessingEnabled`), which can duck other apps.
- You can pick which mic this app records without changing the system default input.
- Turning this app’s mic toggle off stops only this app’s capture (the orange mic indicator from this app goes away). Teams/Zoom keep using the mic, and the user is not muted in the call.
- Starting or stopping a recording is designed not to interrupt an ongoing call. This was checked by construction (no exclusive device access, no default-device changes, no voice processing). A live Teams/Zoom call was not available in the headless build environment.

## Echo and bleed

On speakers, the mic also hears remote participants, which can duplicate their words as **Me**. In online mode the app compares mic segments with the system-audio track (energy + correlation) and drops mic lines that match the remote audio. Headphones give the cleanest Me vs Others separation.

## Correction workflow

Select a meeting, play audio, click a timestamp to jump, edit text, change speaker or language, re-transcribe one segment, split/merge, find & replace, undo/redo. Low-confidence language-ID segments and cut-off lines are marked **Check**. TinyASR does not expose word-level ASR scores, so review marks use language-ID confidence and truncated endings.

Highlights persist with the meeting and appear in Markdown, RTF, and Word exports, with a Highlights section at the top.

## Audio files

Each meeting folder keeps:

- `mic.wav` / `mic.m4a`
- `system.wav` / `system.m4a` in online mode
- `mixed.wav` / `mixed.m4a` for listening

WAV partial files are appended during recording. Settings can choose AAC as the compact copy, change the storage folder, and optionally auto-delete audio after N days (off by default).

## CLI verification (no microphone)

```bash
./Scripts/verify.sh
```

## Language handling

TinyASR recognizes **exactly one language per session**. The app splits speech, runs `tinylid` on each segment (optionally restricted to the languages chosen for that stream), and transcribes with the matching pack (`en-ru-uk` covers English and Russian; `hi-mr-ur` covers Hindi).

**Intra-sentence code-switching is not supported.** Segment-level switching is supported.

## Speakers

Diarization uses WeSpeaker ResNet34 embeddings plus clustering. Online mode trusts the mic track as **Me** (after bleed suppression) and clusters system audio. In-person mode clusters everyone on the single mic.

## Verification on this build

CLI checks used macOS `say` samples, 16 kHz mono:

| Sample | Result |
| --- | --- |
| English | `Good morning, everyone! Today we will review the product roadmap and the launch schedule.` |
| Hindi | Detected `hi` |
| Russian | `Здравствуйте! Сегодня мы обсудим план проекта и сроки запуска.` |
| Mixed EN → HI → RU | Segment language labels `en`, `hi`, `ru` |
| In-person 3-voice mic | Speakers separated; enrolled voice labeled **Me** |
| Online mic + system | Mic labeled **Me**, remote labeled **Speaker 1** |
| Echo bleed (mic copy of system audio) | Duplicated **Me** line removed; remote line kept |

## Known limitations

- Live capture, device switching, and Teams/Zoom coexistence cannot be fully exercised headlessly.
- System audio needs System Audio Recording permission and a real audio session.
- First model download needs network; later runs are fully offline.
- TinyASR live sessions take one language at a time; the live view may lag a language switch until the cleanup pass.
- This build is ad-hoc signed, not notarized.
- Echo gating is a correlation filter, not a full acoustic echo canceller.
