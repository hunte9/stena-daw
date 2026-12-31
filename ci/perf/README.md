# Stena perf + taskbar icon fixes

Andre's verdict on the run #24 installer (31 Dec 2026): Stem menu
works, but waveform scrolling lags badly (even Clear 6, only 6
stems), and the taskbar icon does not show.

## Diagnosis (pinned tree 68ebc90c)

Proven from code:

- `WaveformCanvasRenderer::synchronizeData()` recomputed per-pixel
  peaks by scanning **every sample** in each pixel column's range
  (`findMinAndMax` over the whole stem), on the render thread.
  Arranger delegates are viewport-culled (`ArrangerObjectLoader`
  `active:` binding), so scrolling recreates clip items and each
  recreation rescanned entire multi-minute FLAC stems. Clip canvas
  width is the full clip width in pixels (tens of thousands), so
  paint() also built that many path points per channel per repaint.
- Runtime window icon came from upstream-rendered Zrythm PNG/SVG
  resources (`zrythm_application.cpp`), not the Stena icon that is
  embedded in the exe resource (verified in the run #24 portable
  ZIP: RT_ICON sizes match `stena-daw.ico` exactly). No
  AppUserModelID was set, and the uninstall entry's DisplayIcon was
  empty (verify log warning).

Suspected, not proven: Qt Quick RHI backend falling back to
software rendering on Andre's GTX 1050 laptop. Qt 6 on Windows
defaults to D3D11; nothing in the tree set a backend, so an env or
driver fallback would be silent.

Audio defaults were already sane (48 kHz, 512-sample buffer in
`app_settings.h`) and are unchanged. Meter/animation timers are
16 ms in a few places but are not the scroll-lag mechanism above.

## Fix

- `files/waveform_canvas_renderer.{cpp,h}` overlay: shared
  min/max peak pyramid (512-frame blocks) built once per buffer and
  cached process-wide across renderer instances (keyed by buffer
  identity + shape + generation + sparse sample hash, capped at 64
  entries); pixel ranges aggregate whole blocks plus at most two
  partial edges. Peak/paint columns capped at 4096 and stretched by
  `paint()` — visually identical at arranger zoom. No upstream
  feature removed; free-function signatures keep defaults so
  existing callers/tests are unaffected.
- `apply-perf.ps1` anchored patches: default `QSG_RHI_BACKEND=d3d11`
  on Windows (explicit user env still wins),
  `SetCurrentProcessExplicitAppUserModelID(L"StenaDAW.App")`,
  window icon from embedded `:/stena/stena-daw.ico` resource
  (upstream set kept as fallback), and
  `CPACK_INNOSETUP_SETUP_UninstallDisplayIcon`.
- `ci/scripts/verify-installer.ps1`: hard checks for shortcut
  IconLocation, exe RT_GROUP_ICON resource, and uninstall
  DisplayIcon (was warn-only).

## Honest limits

Only Andre's PC proves smoothness and the taskbar icon. If lag
remains, next suspects are CanvasPainter texture size per clip and
meter layer repaints; ask Andre for the graphics backend line from
the app log / whether lag persists with playback stopped.
