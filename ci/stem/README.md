# Stena Stem integration (inside Stena DAW)

Andre's request (31 Dec 2026): inside the DAW there is a Stem menu;
paste a link or choose a file, stemming runs automatically on the
Stena Splitter server, and when done the stems enter the DAW
workspace as tracks.

## What it does

- **Stem menu → Stem Song…** opens `StemDialog.qml` (English, follows
  the app dark/light theme).
- Input: song link (YouTube etc., `POST /import-url`) or local audio
  file wav/flac/m4a/mp3 ≤ 200 MB (`POST /upload`, multipart
  fixed-length via QHttpMultiPart).
- Stem options match web/APK: **Standard 13 / Clear 6 / Standard 6**
  (`stem_mode`+`quality` backend contract), FLAC results.
- Progress: stage text + percent (upload %, server stage %, download
  n of N). **Cancel really cancels the server job**
  (`POST /jobs/<id>/cancel`).
- On completion stems download to `Documents/Stena DAW Stems/`,
  import as audio tracks at bar 1 (one undo step, upstream
  FileImporter), named from file names, colored in order.
- Songform chapters (`POST /songform`) become timeline markers.
- Optional sign-in with the Stena Splitter account
  (`POST /auth/login`, Bearer token, keep-signed-in stored in
  QSettings). Stemming works without signing in because the backend
  stem API is still open without a token for old clients — login is
  not a full lock, do not claim otherwise.

## Honest limits (v1)

- Click/cues tracks and BPM detection live in the Stena Splitter
  frontend, not the server API, so they do not come over yet. The
  dialog tells the user to set the project tempo to the song BPM.
- YouTube import uses the server's free route; not every link works.
- Duplicate songs return the finished job immediately (server dedup).

## Patch mechanics

`apply-stem.ps1` copies `files/` into the pinned upstream tree and
applies anchored, idempotent patches (menu, dialog wiring, CMake
lists, Qt6::Network link). Missing anchor = fail, nothing written.
Runs in CI after the rebrand, before configure. AGPL: these sources
live in this public repo and ship in the source archive.
