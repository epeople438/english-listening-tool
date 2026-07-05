# English Listening Tool

A local-first English listening study tool for macOS and browser-based share packs. It is designed for personal audio collections: import MP3 lessons, generate subtitles, organize materials into groups, and export a ready-to-use study pack.

## Features

- macOS desktop shell built with Swift and WKWebView
- Local web player for intensive listening practice
- Library groups for separating different collections, such as podcasts, VOA, or custom courses
- MP3/PDF import workflow
- Subtitle generation pipeline based on local `ffmpeg`, `whisper.cpp`, and translation scripts
- English, Chinese, and bilingual subtitle modes
- Playback speed, sentence loop, A/B repeat, progress persistence, and task status UI
- Share pack export/import so another user can reuse prepared audio and subtitles without regenerating them

## Repository contents

This repository contains the application source code and utility scripts only.

It intentionally does not include:

- MP3 audio files
- PDF lesson documents
- generated VTT subtitles
- generated `lessons.js` / `lessons.json` indexes
- Whisper or translation model files
- logs, backups, build outputs, or packaged share packs

Use your own legally obtained learning materials.

## Quick start

1. Open `EnglishListeningTool.xcodeproj` in Xcode and run the macOS app.
2. Create a new library group in the app.
3. Import MP3 files, optionally import matching PDF documents, then generate subtitles.
4. Export a share pack when you want to move a prepared collection to another machine.

For the script-based workflow, put media into `english_tool/mp3/` and optional documents into `english_tool/pdf/`, then run:

```bash
cd english_tool
./run.command
```

## Dependencies

Subtitle generation expects local command-line tools:

- `ffmpeg`
- `whisper.cpp`
- a Whisper model file placed under `english_tool/models/`
- Python 3 for helper scripts

Translation can use the local scripts in `english_tool/tools/`. No API key is required by the checked-in source.

## License

MIT. See `LICENSE`.
