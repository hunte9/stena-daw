# Integrated title bar (Logic Pro style)

Andre's request (31 Dec 2026): the top bar merges with the app like
Logic Pro — Stena logo at the top-left corner, clickable, opening
a menu; File Edit View Devices Tools Stem Help next to the logo;
window controls at the right. No native title bar above a separate
menu bar.

## What Andre sees (Windows, project window)

One merged header row, theme-following (light bar in light theme,
dark bar in dark theme):

`[Stena logo] File Edit View Devices Tools Stem Help   <project title, drag area>   ─ □ ✕`

- Logo menu: About Stena DAW, Preferences…, signed-in state
  ("Signed in as …" / "Not signed in"), Sign In… (opens the Stem
  dialog) or Sign Out, Quit Stena DAW. There is no in-app
  auto-update yet, so no fake "Check for Updates" item.
- The menus are the existing MainMenuBar, embedded — same items,
  same shortcuts. The native menuBar instance is disabled while
  the integrated header is active so menu shortcuts never fire
  twice.
- Drag the title area to move (edge snapping works), double-click
  it to maximize/restore. Close goes through the normal unsaved
  changes dialog.
- Dialogs (Preferences, Stem) keep their native theme-following
  caption from `ci/perf`. The Greeter window is unchanged.

## How it works

- `files/StenaTitleBar.qml` → `qml/components/StenaTitleBar.qml`:
  logo button + menu, caller-supplied MainMenuBar, drag area,
  window controls. Colors from `ZrythmTheme.cardColor`.
- `files/stena_window_chrome.{h,cpp}` → `backend/`: QML singleton
  `StenaWindowChrome`. On Windows it installs a native event
  filter for the project window: `WM_NCCALCSIZE` makes the client
  area cover the whole window (inset by the frame thickness when
  maximized so the taskbar stays visible), `WM_NCHITTEST` returns
  resize codes for the outer 6 px. The window keeps
  `WS_CAPTION | WS_THICKFRAME`, so Aero snap, drop shadow and
  taskbar identity stay native — no `Qt::FramelessWindowHint`.
- `apply-titlebar.ps1`: anchored patches (backend/gui CMake lists,
  ProjectWindow header column + native menuBar off). Idempotent,
  fails loudly and writes nothing on a missing anchor. Run AFTER
  rebrand, stem and perf, BEFORE configure.
- Opt out at runtime: `STENA_NATIVE_TITLEBAR=1` restores the
  native title bar + separate menu bar. Non-Windows always uses
  the native layout.

## Workflow step (parent: add after the perf step)

The workflow file was intentionally NOT edited here (another
upload was in progress). Add after "Apply Stena perf and icon
fixes", before "Set up Python":

```yaml
      # Integrated title bar (Logic Pro style): logo menu + menus
      # merged into the app header, native frame kept for snap.
      - name: Apply Stena integrated title bar
        run: |
          . ./ci/scripts/common.ps1
          Invoke-Logged "apply titlebar" {
            pwsh -NoProfile -File ./ci/titlebar/apply-titlebar.ps1 -SourceRoot .
          }
```

## Honest limits

- Compile and behavior are only proven by the next CI run and
  Andre's PC. Patch simulation on the pinned tree (with the Stem
  wiring applied) passed: 5/5 anchors unique, idempotent, braces
  balanced. No pwsh/Qt locally, so the script and QML were not
  executed here.
- The logo menu's account state comes from its own
  `StenaStemClient` reading the stored session; signing in via
  the Stem dialog afterwards may not refresh the logo menu until
  restart. Sign Out from the logo menu clears the stored session.
- Resize hit area is the outer 6 px, which overlaps edge UI
  (e.g. a scrollbar at the very edge) — standard for this style
  of chrome, but worth Andre's verdict.
- Window control glyphs are text symbols, not Segoe MDL2 icons.
