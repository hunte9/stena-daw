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
  (`POST /auth/login`, Bearer token). Once signed in the user stays
  signed in permanently until manual Sign Out: token + email are
  stored in the app data folder (`stena-account.json`, migrated from
  the old QSettings storage) and restored on every start/dialog
  open. Signed-in state shows "✓ Signed in as <email>" + Sign Out
  only (no email/password fields); sign-in success is confirmed
  inline. Stemming works without signing in because the backend
  stem API is still open without a token for old clients — login is
  not a full lock, do not claim otherwise.
- **Previous stems (history):** every completed stem is recorded in
  `stem-history.json` in the app data folder (title, date, stem
  mode, server job id, local folder/files, songform markers). The
  dialog lists them newest first; **Import** re-imports tracks +
  markers into the current project straight from disk, without
  re-stemming. If local files are missing but the server job is
  known, Import re-downloads from that job first (progress +
  Cancel; cancelling stops only the download, not the finished
  server job) and says so plainly when the job is gone from the
  server. Stems already in `Documents/Stena DAW Stems` from before
  this feature are seeded into the history (flat
  `<Title> - NN <Stem>.flac` groups and per-song subfolders);
  seeded entries have no job id/markers, so missing files there
  cannot be re-downloaded. Folder opens the stems folder; Remove
  deletes only the history entry, never the files.

## Honest limits (v1)

- Click/cues tracks and BPM detection live in the Stena Splitter
  frontend, not the server API, so they do not come over yet. The
  dialog tells the user to set the project tempo to the song BPM.
- YouTube import uses the server's free route; not every link works.
- Duplicate songs return the finished job immediately (server dedup);
  the history entry for that job is refreshed, not duplicated.
- The server keep-signed-in token lives 30 days. The expiry date is
  recorded locally so an expired session is shown as "session
  expired, sign in again" on start, and any 401 from the server
  (submit/poll/download/re-download) clears the dead token and
  shows the same state — the dialog never pretends to still be
  signed in. There is no known session-validation endpoint, so a
  token revoked early server-side is only detected on the next
  authenticated request.

## Patch mechanics

`apply-stem.ps1` copies `files/` into the pinned upstream tree and
applies anchored, idempotent patches (menu, dialog wiring, CMake
lists, Qt6::Network link). Missing anchor = fail, nothing written.
Runs in CI after the rebrand, before configure. AGPL: these sources
live in this public repo and ship in the source archive.
