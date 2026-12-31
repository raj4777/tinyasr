# Meeting Transcriber — agent handover

Native macOS app that records meetings and transcribes them fully on-device with TinyASR. Continue work here. Do not change TinyASR library internals unless a task requires it.

Read this file before editing. User-facing instructions are in `README.md`. The library overview is in the repo-root `CLAUDE.md`.

Branch for this work: `cursor/macos-meeting-transcriber-8b89`. Pull request: https://github.com/raj4777/tinyasr/pull/1 against `raj4777/tinyasr` `main`. Do not open a PR against upstream `dkaraush/tinyasr`.

## Purpose

Record a meeting on the Mac, keep the audio, and produce a timestamped transcript with language and speaker labels. Everything after model download runs locally.

## Feature list (what the code actually does)

### Recording modes

- **Online meeting** (`RecordingMode.online`): microphone plus system audio. Mic lines are labeled `Me`. System-audio lines are diarized as `Speaker 1`, `Speaker 2`, …
- **In-person / single mic** (`RecordingMode.inPerson`): microphone only. Diarization runs on the whole mic track, including the user. An enrolled “Me” voice can relabel the matching cluster.
- The app suggests switching to in-person if online mode hears mic speech but almost no system audio.

### System audio

- Implemented with Core Audio process taps (`AudioHardwareCreateProcessTap` + `CATapDescription` + a private aggregate device), macOS 14.2+.
- Default tap: mono global tap excluding this app’s process.
- Optional: tap only selected app bundle IDs.
- **Never request Screen Recording.** There is no ScreenCaptureKit usage and no `NSScreenCaptureUsageDescription`.
- Permission string: `NSAudioCaptureUsageDescription`. If the tap delivers near-silence for several seconds while the mic has speech, the UI points the user to System Settings → Privacy & Security → Screen & System Audio Recording → **System Audio Recording Only**.
- The tap is process-based, so it follows audio that Zoom/Teams/Meet plays, not one hardware output. On default-output or device-list changes, the app rebuilds the aggregate device and keeps recording. This rebuild path has **not** been tested with real headphones/AirPods unplug events.

### Microphone sharing rules

These are intentional. Do not undo them.

- Capture with `AVAudioEngine` in shared mode.
- Do **not** enable hog/exclusive mode.
- Do **not** change the system default input or output device, sample rate, or volume.
- Do **not** enable voice-processing I/O. The code calls `setVoiceProcessingEnabled(false)`.
- The user may pick which input device **this app** records via `kAudioOutputUnitProperty_CurrentDevice`. Empty selection means follow the system default without changing that default.
- **Mic on/off** toggle in the main window, menu-bar menu, and Shift-Cmd-M. Last choice is stored in `UserDefaults` key `micEnabled`.
- Turning the mic off calls `MicCapture.stop()`, which removes the tap and stops the engine, so this app should drop its own mic use. It must not mute Teams/Zoom or the user’s call.
- While the app mic is off in online mode, system audio keeps recording and the mic timeline is padded with silence. After transcription, each gap is inserted as a line `[Microphone off]`.
- In-person mode refuses to start if the mic toggle is off.
- Starting with the mic already off skips the microphone permission prompt.

### Transcription

- Live: one `LiveTrackTranscriber` per active stream. TinyASR streaming session, one language at a time. About every 2 seconds of audio, tinylid may switch the live session if the new language probability is ≥ 0.55. Recent audio is replayed into the new session.
- After Stop: cleanup pass with `tinyasr_file_*` (full-context, beam 4).
- Language ID is **per segment**, not one language for the whole file. Default expected languages: English, Hindi, Russian (`ModelCatalog.defaultExpected`).
- Online mode stores separate language choices for mic and system audio (`micLanguages`, `systemLanguages`).
- Auto-detect can be turned off. If auto-detect is off and exactly one language is selected, the whole track is transcribed in that language.
- The in-app language picker lists the languages in `ModelCatalog.languages` (a subset of TinyASR’s full set). Adding a language means adding a catalog row and making sure its `.tzf` model can be downloaded.
- Russian and English share `en-ru-uk.tzf`. Hindi uses `hi-mr-ur.tzf`.

### Speakers

- Online: mic is `Me` after echo suppression. System audio is clustered.
- In-person: the mic track is clustered. If a saved profile matches with cosine > 0.40, the cluster can be labeled `Me` or the profile name.
- Enrollment currently saves only a `Me` profile from a 6-second mic recording, in `~/Library/Application Support/MeetingTranscriber/voices.json`.
- Expected speaker count is optional. Online mode uses `max(1, expected - 1)` for remote speakers.
- Speaker rename writes `speakerNames` and applies to display and exports.
- WeSpeaker ResNet34 ONNX (`voxceleb_resnet34_LM.onnx`) produces 256-d embeddings from 80-bin fbank features computed in `Fbank.swift`. Inference goes through ONNX Runtime (`COrt`).

### Echo / bleed

- `EchoGate` compares each online mic line with the system-audio track (energy + max correlation over a short lag). Matching mic lines are dropped so remote speech is not also labeled `Me`.
- This is a correlation filter, not a full acoustic echo canceller. Headphones give cleaner separation.
- Verified on CLI samples: when the mic WAV was a copy of the system WAV, the `Me` line disappeared and the remote line remained. Real speakerphone bleed has not been tested.

### Correction editor

Implemented in `AppModel` + `ContentView`:

- Playback bar, seek, play/pause, replay last 5 seconds, next/previous segment.
- Follow-along highlight of the segment under the playhead.
- Inline text edit, speaker dropdown, global rename, language label, re-transcribe one segment.
- Split at a stored selection offset, merge with next, nudge timestamps.
- Find & replace with case and whole-word options.
- Undo/redo snapshots (Cmd-Z / Shift-Cmd-Z).
- Correction list in Application Support `corrections.json`. After a one-word edit, the UI offers to remember `old → new`. Saved rules are applied after transcription.
- Segments with language confidence in `(0, 0.55)`, confidence `0`, or trailing `...` / `…` are marked **Check**. TinyASR does not expose word-level ASR scores.

**Incomplete UI wiring:** `AppModel.selectedTextRange` is never assigned from the text editor. Highlight buttons and Split therefore no-op until selection tracking is added. Highlight data model, sidebar, persistence, and export formatting already exist.

### Highlights

- Kinds: important, action item, question. Optional note.
- Stored on `MeetingRecord.highlights` with line id and character offsets.
- Sidebar lists highlights and jumps to the segment / starts playback.
- Exports: Markdown bolds the span and adds a Highlights section; RTF and DOCX mark the span; plain text brackets it and adds a Highlights section.
- Editing a line drops highlights whose end offset is past the new text length.

### Save, export, import

- File menu: Save (Cmd-S) writes the meeting folder; Save As / Export (Shift-Cmd-S) uses `NSSavePanel` for `.txt`, `.md`, `.srt`, `.rtf`, `.docx`, `.json`. Last save folder is remembered.
- Open uses `NSOpenPanel` for a `meeting.json` or a meeting folder.
- Import audio/video via File → Import, Cmd-I, or drag-and-drop. Import is transcribed as in-person / single track.
- Dirty state sets `NSWindow.isDocumentEdited`. Close and quit prompt to save.
- Optional auto-save Markdown folder in Settings.
- Audio export copies the meeting’s audio files to a chosen folder. Reveal in Finder opens the meeting folder.

### Durable audio and recovery

During recording, `IncrementalWAVWriter` appends 16-bit 16 kHz WAV and periodically rewrites the header:

- `mic.partial.wav`
- `system.partial.wav` in online mode
- `recording.inprogress` marker

On successful stop, the app writes `mic.wav`, optional `system.wav`, and `mixed.wav`. If Settings has AAC enabled (default), it also writes `.m4a` copies. Partial files and the marker are then removed.

On launch, folders that still contain `recording.inprogress` are recovered into WAV files and a meeting with an **empty** transcript. The user must Re-transcribe. Recovery does not currently re-run ASR automatically.

Settings:

- storage folder (`storageFolder`; empty means `~/Documents/MeetingTranscriber`)
- AAC vs WAV-only copies (`audioFormatM4A`)
- auto-delete audio after N days (`autoDeleteDays`, 0 = off)
- auto-save Markdown folder (`autoSaveFolder`)

## Architecture

```
MicCapture / SystemAudioCapture
        │  16 kHz mono Float32 chunks
        ▼
AppModel buffers + IncrementalWAVWriter
        │
        ├─ live: LiveTrackTranscriber → liveLines
        │
        └─ stop: WAV/M4A files
                 │
                 ▼
           MeetingTranscriber.transcribeTracks
                 │
                 ├─ per-stream language chunks (energy VAD + tinylid)
                 ├─ TinyASR file transcription
                 ├─ EchoGate on online mic lines
                 ├─ Diarizer (WeSpeaker + clustering)
                 └─ VocabularyStore replacements
                 │
                 ▼
           MeetingRecord → MeetingStore (meeting.json + transcript exports)
                 │
                 ▼
           ContentView editor / playback / highlights
```

CLI path: `mt-transcribe` calls the same `MeetingCore` transcription pipeline. It does not use the GUI capture code.

### Targets

| Target | Role |
| --- | --- |
| `CTinyASR` | Copies of `tinyasr.h` / `tinylid.h` plus a tiny shim. Links `libtinyasr.a` from the repo `target/release`. |
| `COrt` | Thin ONNX Runtime C wrapper for the speaker model. |
| `MeetingCore` | Models, ASR, LID routing, diarization, echo gate, transcript model, storage, export. No AppKit UI. |
| `MeetingTranscriber` | SwiftUI app, capture, playback, import. |
| `mt-transcribe` | CLI harness used by `Scripts/verify.sh`. |

`Package.swift` finds the repo root by walking up from its own path, and finds Homebrew ONNX Runtime at `/opt/homebrew/opt/onnxruntime` or `/usr/local/opt/onnxruntime`.

### Source map

`Sources/CTinyASR/`

- `include/tinyasr.h`, `include/tinylid.h` — copies of the library headers. If the library headers change, refresh these copies.
- `include/CTinyASR.h`, `shim.c`

`Sources/COrt/`

- `OrtShim.c`, `include/OrtShim.h` — load ONNX, run embedding. Keep OrtStatus results checked; unused-result warnings were already fixed.

`Sources/MeetingCore/`

- `Paths.swift` — storage roots, `RecordingMode`
- `ModelCatalog.swift` — language → model file, download URLs
- `ModelStore.swift` — copy from repo `models/*.gz` or download, gunzip into Application Support
- `Gzip.swift`, `WAV.swift`, `AudioMath.swift`, `IncrementalAudio.swift`
- `TinyASREngine.swift` — C API wrapper, live session, file transcription, tinylid detect
- `JSONBits.swift` — parse TinyASR JSON words/events
- `Transcriber.swift` — `TranscribeOptions`, live and cleanup transcription, speaker assignment
- `EchoGate.swift` — online mic/system de-duplication
- `Fbank.swift`, `Diarizer.swift` — speaker embeddings, clustering, voice profiles
- `Transcript.swift` — lines, highlights, meeting record, text exports, split/merge/find-replace
- `Vocabulary.swift` — correction rules
- `MeetingStore.swift` — folder list/save/recovery/audio purge
- `DocxExport.swift` — minimal DOCX via `/usr/bin/zip`

`Sources/MeetingTranscriber/`

- `MeetingTranscriberApp.swift` — scenes, File/Meeting menus, app delegate close prompt
- `AppModel.swift` — recording session, editor state, save/import/recovery
- `AudioCapture.swift` — mic engine and system tap
- `AudioImport.swift` — AVFoundation decode and M4A write
- `PlaybackController.swift` — `AVAudioPlayer`
- `ContentView.swift` — main UI, settings, find/replace, menu bar

`Sources/mt-transcribe/main.swift` — CLI

Other:

- `Resources/Info.plist`, `Resources/MeetingTranscriber.entitlements`
- `Scripts/build.sh`, `Scripts/verify.sh`
- `README.md`

## On-disk layout

Default meeting root: `~/Documents/MeetingTranscriber/<yyyy-MM-dd_HH-mm-ss>/`

| File | When |
| --- | --- |
| `recording.inprogress` | Present only while recording or after a crash, until recovery |
| `mic.partial.wav`, `system.partial.wav` | During recording |
| `mic.wav`, `system.wav`, `mixed.wav` | After stop or recovery |
| `mic.m4a`, `system.m4a`, `mixed.m4a` | After stop if AAC is enabled |
| `meeting.json` | Canonical meeting record |
| `transcript.txt`, `.md`, `.srt`, `.rtf`, `.docx` | Written on every `MeetingStore.save` |

Application Support (`~/Library/Application Support/MeetingTranscriber/`):

- `models/` — unpacked models
- `voices.json` — enrolled profiles
- `corrections.json` — vocabulary replacements

### `meeting.json` schema

Dates are ISO-8601. Decoder is backward compatible: missing newer fields get defaults.

```json
{
  "id": "2026-12-31_12-00-00",
  "title": "Meeting 2026-12-31_12-00-00",
  "createdAt": "2026-12-31T20:00:00Z",
  "mode": "online",
  "languages": ["en", "hi", "ru"],
  "micLanguages": { "autoDetect": true, "languages": ["en", "hi"] },
  "systemLanguages": { "autoDetect": true, "languages": ["ru", "en"] },
  "expectedSpeakers": 3,
  "duration": 12.5,
  "lines": [
    {
      "id": "UUID",
      "start": 0.04,
      "end": 3.2,
      "text": "Hello.",
      "language": "en",
      "languageConfidence": 0.91,
      "speaker": "Me",
      "source": "mic"
    }
  ],
  "speakerNames": { "Speaker 1": "Priya" },
  "folder": "/Users/…/Documents/MeetingTranscriber/2026-12-31_12-00-00",
  "savedTranscriptPath": null,
  "highlights": [
    {
      "id": "UUID",
      "lineID": "UUID",
      "startOffset": 0,
      "endOffset": 5,
      "kind": "action",
      "note": "Send the deck",
      "snippet": "Hello"
    }
  ],
  "audioFiles": ["mic.wav", "system.wav", "mixed.wav", "mic.m4a", "system.m4a", "mixed.m4a"]
}
```

`mode` is `online` or `inPerson`. `source` is `mic` or `system`. `speaker` is the raw label (`Me`, `Speaker 1`, …); display names live in `speakerNames`.

## Model catalog and download

Shared files always required:

- `tinylid.bin`
- `silero_vad.onnx`
- `tinypar.tpar`
- `voxceleb_resnet34_LM.onnx` (speaker embeddings)

ASR packs are chosen from the selected language codes. Examples:

- `en`, `ru`, `uk` → `en-ru-uk.tzf`
- `hi`, `mr`, `ur` → `hi-mr-ur.tzf`

`ModelStore.ensure`:

1. If the unpacked file already exists in Application Support `models/`, keep it.
2. Else if `repoModels` points at this repo’s `models/` directory, gunzip `name.gz` or copy a plain file.
3. Else download. Speaker model: Hugging Face WeSpeaker URL. ASR/LID files: Hugging Face `TelegramMessenger/TinyASR` `.gz`, then GitHub raw fallback on `raj4777/tinyasr`, then an uncompressed Hugging Face URL.

The GUI looks for repo models relative to the current directory and relative to the source file path. Launching the `.app` from Finder often cannot see the repo, so first launch may download. CLI verification passes `--repo-models`.

Models on disk in the repo are gzip-compressed (`*.tzf.gz`, `tinylid.bin.gz`, and so on). TinyASR wants the uncompressed files.

## Build, run, verify

Prerequisites:

- macOS 14.2 or later
- Xcode / Swift 5.9+ command-line tools
- Rust toolchain (`cargo`) for `libtinyasr.a`
- `brew install onnxruntime`
- `ffmpeg` and the macOS `say` voices used by `verify.sh` (`Samantha`, `Lekha`, `Milena`, `Daniel`, `Fred`)

```bash
cd ~/Developer/tinyasr/apps/macos/MeetingTranscriber
./Scripts/build.sh
open dist/MeetingTranscriber.app
./Scripts/verify.sh
```

`build.sh`:

1. `cargo build --release --features c-api` at the repo root
2. `swift build -c release` in the app folder
3. Assembles `dist/MeetingTranscriber.app`
4. Copies `libonnxruntime.1.dylib` into the app and `dist/Frameworks`, rewrites install names, ad-hoc signs
5. Writes `dist/MeetingTranscriber.zip`

CLI example:

```bash
./dist/mt-transcribe \
  --repo-models ../../../models \
  --models /tmp/mt-models \
  --audio meeting.wav \
  --langs en,hi,ru \
  --mode in-person
```

CLI flags today: `--audio`, `--system`, `--langs`, `--no-auto`, `--mode online|in-person`, `--speakers`, `--models`, `--repo-models`, `--out`, `--enroll-me`. There is **no** separate `--mic-langs` / `--system-langs` flag yet; `--langs` is used for both streams.

`verify.sh` synthesizes English, Hindi, Russian, mixed, multi-speaker, and online mic+system WAVs with `say`, then runs the CLI. It writes artifacts under `$TMPDIR/mt-verify`.

## Permissions and signing

`Info.plist`:

- `NSMicrophoneUsageDescription`
- `NSAudioCaptureUsageDescription`
- `LSMinimumSystemVersion` = `14.2`
- Bundle id `app.tinyasr.MeetingTranscriber`

Entitlements file currently lists audio-input and network client. The local build is **ad-hoc signed** (`codesign --sign -`). It is not sandboxed in practice for this unsigned bundle, and it is not notarized.

TCC grants are tied to the app’s path and signature. Rebuilding or moving `MeetingTranscriber.app` can make macOS ask again. If system audio stays silent, check System Audio Recording Only, not Screen Recording.

Gatekeeper may require right-click → Open on first launch.

## Testing approach

Use the CLI and `verify.sh` for ASR, LID, diarization, and echo-gate checks. `say` samples are synthetic and cleaner than a real room.

Already checked on the cloud Mac build:

- Package and `build.sh` succeed
- `verify.sh` transcribed English, Hindi, Russian, mixed EN/HI/RU, in-person multi-speaker, and online mic+system
- Echo gate removed a duplicated `Me` line when mic audio was a copy of system audio
- Built app links CoreAudio and AVFoundation; Info.plist has no Screen Recording key

**Not tested on real hardware in that environment:**

- Live microphone capture
- Live system-audio tap and the TCC prompt
- Output-device switching (speakers ↔ headphones ↔ AirPods ↔ USB/Bluetooth)
- A real Teams / Zoom / Meet call, including whether start/stop ducks or interrupts the call
- Speakerphone echo in a real room
- Mic toggle while a call is using the mic
- Crash recovery of an interrupted GUI recording
- The correction editor, highlights, save panels, and import UI

When testing on the user’s Mac, confirm those items explicitly. Do not claim them as verified until they have been run.

## Known limitations and gotchas

- TinyASR accepts **exactly one language per session**. Mixed meetings are handled by segment LID, then a new session/file pass per language run.
- Intra-sentence code-switching is not supported. A Hindi model may keep some inline English words; a true mid-sentence switch is still labeled as one language for that segment.
- Live language switching can lag until tinylid is confident; the cleanup pass is the accurate result.
- Diarization does not separate overlapping speech. Similar voices, short turns, and far-field mics reduce accuracy.
- Echo suppression can drop a mic line that happens to correlate with system audio.
- `ModelCatalog` does not yet list every TinyASR language pack in `models/`.
- Highlight and split buttons need text-selection wiring; see above.
- Recovery restores audio but not a transcript.
- `verify.sh` / CLI `--enroll-me` writes `voices.json` in Application Support, so a later in-person run on the same machine may label a matching voice `Me`.
- ONNX Runtime from current Homebrew may be built for a newer macOS than the 14.2 deployment target. The linker warns; the local Apple Silicon build still ran.
- Do not commit `target/`, `.build/`, or `dist/`.
- Do not clone into OneDrive. Git pack files break in that sync folder.
- Repo size is large because of `models/` (~1.3 GB). Full checkout is about 2 GB. Use `--depth 1` if history is unnecessary.
- Library objects are not thread-safe. The app serializes TinyASR calls through `TinyASREngine`’s lock. Do not call the C API from the audio IO thread.

## Coding conventions

- Keep app code under `apps/macos/MeetingTranscriber/`. Do not edit `src/` or `models/` for app features.
- Swift: `MeetingCore` stays UI-free. Capture and windows stay in the app target.
- Audio for ASR is mono Float32 at 16 kHz, range about `[-1, 1]`.
- Persist meetings through `MeetingStore.save` so JSON and transcript exports stay in sync.
- New meeting fields must be optional in the decoder so old `meeting.json` files still load.
- User-visible permission failures should name the exact System Settings pane.
- After behavior changes, run `./Scripts/build.sh` and `./Scripts/verify.sh`.
- Do not add ScreenCaptureKit or a Screen Recording usage string.

## Suggested next steps

1. Wire transcript text selection into `selectedTextRange` so highlight and split work.
2. Finish named colleague voice profiles: enroll, list, rename, delete. The matcher already accepts non-Me profiles, but the UI only enrolls `Me`.
3. Auto re-transcribe recovered recordings, or make the recovery prompt start that pass.
4. Add CLI flags for separate mic and system language lists.
5. Expand `ModelCatalog` to every pack in `models/`.
6. Replace the correlation echo gate with a proper AEC if speakerphone meetings matter.
7. UI polish: real highlight rendering in the editor, selection-aware split, settings for the correction list.
8. Developer ID signing and notarization.
9. CI that builds the library, builds the app, and runs `verify.sh` on a macOS runner.
10. Hardware test plan: device switching, Teams/Zoom coexistence, mic toggle, speakerphone bleed.

## First launch on the user’s Mac

1. Work in `~/Developer/tinyasr`, not a synced OneDrive folder.
2. `brew install onnxruntime`
3. `cd apps/macos/MeetingTranscriber && ./Scripts/build.sh`
4. `open dist/MeetingTranscriber.app` (right-click → Open if Gatekeeper blocks it)
5. Allow Microphone.
6. For online meetings, allow System Audio Recording. If denied: System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only.
7. Wait for models to copy from the repo or download.
