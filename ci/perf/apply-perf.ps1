# apply-perf.ps1 - Stena DAW performance + taskbar icon fixes.
#
# Andre's verdict on the run #24 installer (31 Dec 2026): Stem works,
# but the app lags badly scrolling the waveform (even Clear 6), and
# the taskbar icon does not show.
#
# Root causes found in the pinned tree:
# 1. Waveform peaks were recomputed by scanning every sample in each
#    pixel column's range, on the render thread, and arranger loaders
#    are viewport-culled/recreated while scrolling - so scrolling
#    rescanned whole multi-minute stems repeatedly. Fixed by the
#    shared peak-pyramid overlay (files/waveform_canvas_renderer.*)
#    plus a 4096-column cap stretched by paint().
# 2. No explicit Qt Quick RHI backend: on Windows Qt defaults to
#    D3D11, but a stray QT_QUICK_BACKEND/QSG_RHI_BACKEND or driver
#    fallback can silently land on software rendering. Default to
#    d3d11 explicitly (user env still wins).
# 3. Runtime window icon came from upstream-rendered Zrythm PNG/SVG
#    resources, not the Stena icon embedded in the exe, and no
#    AppUserModelID was set - taskbar/pinned identity was upstream
#    or blank. Now: embedded Stena .ico resource + AUMID +
#    UninstallDisplayIcon.
#
# Idempotent; fails loudly and writes nothing when an anchor is
# missing. Pinned upstream: 68ebc90c9c7ca2482f94b8853a4a8b31d9e74262
# (v2.0.0-alpha.10). Run AFTER apply-rebrand.ps1, BEFORE configure.

[CmdletBinding()]
param(
    [string]$SourceRoot = '.',
    [string]$FilesDir,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if (-not $FilesDir) { $FilesDir = Join-Path $PSScriptRoot 'files' }
$root = (Resolve-Path $SourceRoot).Path
$iconSrc = Join-Path $PSScriptRoot '..\rebrand\assets\stena-daw.ico'

# --- file copies: overlay file -> destination in upstream tree ---
$copies = @(
    @{ Src = 'waveform_canvas_renderer.cpp'; Dst = 'src/frontends/gui/qquick/waveform_canvas_renderer.cpp' },
    @{ Src = 'waveform_canvas_renderer.h';   Dst = 'src/frontends/gui/qquick/waveform_canvas_renderer.h' }
)

# --- anchored text patches ---
$patches = @(
    @{
        Name = 'main-rhi-backend-and-aumid'
        File = 'src/main.cpp'
        Anchor = '  // GLib integration causes issues so disable (but honor env variable if set)'
        Insert = @'
  // Stena DAW: default to the D3D11 Qt Quick backend on Windows so a
  // driver/env fallback cannot silently land on software rendering
  // (waveform scroll lag). An explicit user env var still wins.
#if defined(Q_OS_WIN)
  if (!qEnvironmentVariableIsSet ("QSG_RHI_BACKEND"))
    {
      qputenv ("QSG_RHI_BACKEND", "d3d11");
    }
  // Stable taskbar/pinned identity matching the installer shortcut.
  SetCurrentProcessExplicitAppUserModelID (L"StenaDAW.App");
#endif

  // GLib integration causes issues so disable (but honor env variable if set)
'@
        Marker = 'StenaDAW.App'
    },
    @{
        Name = 'main-windows-include'
        File = 'src/main.cpp'
        Anchor = '#include <QtGlobal>'
        Insert = @'
#include <QtGlobal>

#if defined(Q_OS_WIN)
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#  include <shobjidl_core.h>
#endif
'@
        Marker = 'shobjidl_core.h'
    },
    @{
        Name = 'app-icon-stena-ico'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = '  QIcon app_icon;'
        Insert = @'
  // Stena DAW: taskbar/title icon is the Stena .ico (same artwork as
  // the exe resource), not the upstream-rendered PNG/SVG set below.
  QIcon app_icon (QStringLiteral (":/stena/stena-daw.ico"));
  if (!app_icon.isNull ())
    {
      setWindowIcon (app_icon);
    }
  else
    {
      QIcon fallback_icon;
'@
        Marker = ':/stena/stena-daw.ico'
    },
    @{
        Name = 'app-icon-fallback-addfile-png'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = '      app_icon.addFile ('
        Insert = '      fallback_icon.addFile ('
        Marker = 'fallback_icon.addFile ('
    },
    @{
        Name = 'app-icon-fallback-addfile-svg'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = '  app_icon.addFile (' + "`n" + '    QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));'
        Insert = '  fallback_icon.addFile (' + "`n" + '    QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));'
        Marker = 'fallback_icon.addFile (' + "`n" + '    QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));'
    },
    @{
        Name = 'app-icon-fallback-close'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        # Anchor must include the preceding SVG addFile line: a bare
        # '  setWindowIcon (app_icon);' also matches inside the
        # app-icon-stena-ico insert above (run #29 compile failure).
        Anchor = '    QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));' + "`n" + '  setWindowIcon (app_icon);'
        Insert = @'
    QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));
      setWindowIcon (fallback_icon);
    }
'@
        Marker = 'setWindowIcon (fallback_icon);'
    },
    @{
        Name = 'gui-cmake-icon-resource'
        File = 'src/frontends/gui/CMakeLists.txt'
        Anchor = 'qt_add_resources(zrythm_frontends_gui_qml_lib "rendered_window_icons"'
        Insert = @'
# Stena DAW taskbar/title icon resource (see zrythm_application.cpp)
qt_add_resources(zrythm_frontends_gui_qml_lib "stena_window_icon"
  PREFIX "/stena"
  BASE "${CMAKE_CURRENT_SOURCE_DIR}/resources"
  FILES "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-daw.ico"
)
qt_add_resources(zrythm_frontends_gui_qml_lib "rendered_window_icons"
'@
        Marker = 'stena_window_icon'
    },
    @{
        Name = 'innosetup-uninstall-display-icon'
        File = 'CMakeLists.txt'
        Anchor = 'set(CPACK_INNOSETUP_ICON_FILE "${ZRYTHM_ICO_FILE}")'
        Insert = @'
set(CPACK_INNOSETUP_ICON_FILE "${ZRYTHM_ICO_FILE}")
# Stena DAW: uninstall entry + shortcut icon identity (was empty
# DisplayIcon in verify logs; taskbar icon did not show for Andre)
set(CPACK_INNOSETUP_SETUP_UninstallDisplayIcon "{app}/bin/StenaDAW.exe")
'@
        Marker = 'UninstallDisplayIcon'
    }
)

$failures = @()
$planned = @()

foreach ($c in $copies) {
    $src = Join-Path $FilesDir $c.Src
    if (-not (Test-Path $src)) { $failures += "overlay file missing: $src"; continue }
    $planned += "COPY $($c.Src) -> $($c.Dst)"
}
if (-not (Test-Path $iconSrc)) {
    $failures += "Stena icon missing: $iconSrc"
} else {
    $planned += 'COPY ci/rebrand/assets/stena-daw.ico -> src/frontends/gui/resources/stena-daw.ico'
}

$texts = @{}
foreach ($p in $patches) {
    $path = Join-Path $root $p.File
    if (-not $texts.ContainsKey($path)) {
        if (-not (Test-Path $path)) { $failures += "patch target missing: $($p.File)"; continue }
        $texts[$path] = [IO.File]::ReadAllText($path)
    }
    $text = $texts[$path]
    if ($text.Contains($p.Marker)) {
        Write-Host "ALREADY-APPLIED $($p.Name)"
        continue
    }
    $anchorLf = $p.Anchor.Replace('`n', "`n")
    $idx = $text.IndexOf($anchorLf)
    $eol = "`n"
    if ($idx -lt 0) {
        $anchorCrLf = $anchorLf.Replace("`n", "`r`n")
        $idx = $text.IndexOf($anchorCrLf)
        if ($idx -ge 0) { $anchorLf = $anchorCrLf; $eol = "`r`n" }
    }
    if ($idx -lt 0) {
        $failures += "anchor missing for $($p.Name) in $($p.File)"
        continue
    }
    # Here-strings above use real newlines; normalize to target EOL.
    $insert = $p.Insert.Replace("`r`n", "`n").Replace("`n", $eol)
    $texts[$path] = $text.Substring(0, $idx) + $insert + $text.Substring($idx + $anchorLf.Length)
    $planned += "PATCH $($p.Name) in $($p.File)"
}

if ($failures.Count -gt 0) {
    Write-Host '::error::apply-perf failed; nothing written.'
    $failures | ForEach-Object { Write-Host "  FAIL: $_" }
    exit 1
}

$planned | ForEach-Object { Write-Host $_ }
if ($DryRun) { Write-Host 'DryRun: nothing written.'; exit 0 }

foreach ($c in $copies) {
    $dst = Join-Path $root $c.Dst
    Copy-Item (Join-Path $FilesDir $c.Src) $dst -Force
}
Copy-Item $iconSrc (Join-Path $root 'src/frontends/gui/resources/stena-daw.ico') -Force
foreach ($path in $texts.Keys) {
    [IO.File]::WriteAllText($path, $texts[$path])
}
Write-Host 'apply-perf: OK'
