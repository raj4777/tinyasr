# TinyASR

This repository is a fork of [dkaraush/tinyasr](https://github.com/dkaraush/tinyasr): a lightweight on-device speech-recognition library with quantized INT4 Zipformer models.

## What not to change casually

The library lives in `src/`, `include/`, and `models/`. The macOS app consumes it through the C API:

- `include/tinyasr.h` — streaming sessions and file transcription. **One language per session.** The library never guesses the language.
- `include/tinylid.h` — spoken language ID. Call this first, then pass exactly one language code to TinyASR.
- Build: `cargo build --release --features c-api` → `target/release/libtinyasr.a`.

Do not modify library internals, model files, or the C API unless a task explicitly requires it. App work belongs in `apps/macos/MeetingTranscriber/`.

## macOS app

The meeting recorder/transcriber is documented in [`apps/macos/MeetingTranscriber/CLAUDE.md`](apps/macos/MeetingTranscriber/CLAUDE.md). Read that file before changing the app.

User-facing build notes are in [`apps/macos/MeetingTranscriber/README.md`](apps/macos/MeetingTranscriber/README.md).

## Clone notes

- Prefer a normal local disk path such as `~/Developer/tinyasr`. Do not clone into OneDrive or another sync folder; git pack files break there.
- The repo is large because `models/` holds the quantized packs (about 1.3 GB). A full checkout is roughly 2 GB. Use `git clone --depth 1` when a full history is not needed.
