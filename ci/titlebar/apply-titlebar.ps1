# apply-titlebar.ps1 - Integrated title bar (Logic Pro style).
#
# Andre (31 Dec 2026): the top bar should merge with the app like
# Logic Pro - Stena logo at the top-left corner, clickable, opening
# a menu; File Edit View Devices Tools Stem Help next to the logo;
# window controls at the right. No native title bar above a
# separate menu bar.
#
# How: on Windows the project window header becomes one merged
# column: StenaTitleBar.qml (logo menu + the existing MainMenuBar
# embedded + drag area with project title + minimize/maximize/
# close) above the existing MainToolbar. The native menuBar is
# disabled in that mode (enabled flag prevents duplicate menu
# shortcuts). StenaWindowChrome (backend) keeps the native frame
# styles and answers WM_NCCALCSIZE/WM_NCHITTEST, so Aero snap,
# resize borders, shadow and taskbar identity stay native.
# Colors follow the app theme (light bar in light theme, dark bar
# in dark theme) via ZrythmTheme.cardColor. Dialogs (Preferences,
# Stem) keep their native theme-following caption from apply-perf.
# STENA_NATIVE_TITLEBAR=1 opts out at runtime.
#
# Idempotent; fails loudly and writes nothing when an anchor is
# missing. Pinned upstream: 68ebc90c9c7ca2482f94b8853a4a8b31d9e74262
# (v2.0.0-alpha.10). Run AFTER apply-rebrand.ps1, apply-stem.ps1
# (anchors reference the Stem wiring) and apply-perf.ps1, BEFORE
# configure.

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

# --- file copies: overlay file -> destination in upstream tree ---
$copies = @(
    @{ Src = 'stena_window_chrome.h';   Dst = 'src/frontends/gui/backend/stena_window_chrome.h' },
    @{ Src = 'stena_window_chrome.cpp'; Dst = 'src/frontends/gui/backend/stena_window_chrome.cpp' },
    @{ Src = 'StenaTitleBar.qml';       Dst = 'src/frontends/gui/qml/components/StenaTitleBar.qml' }
)

# --- anchored text patches ---
$patches = @(
    @{
        Name = 'backend-cmake-cpp'
        File = 'src/frontends/gui/backend/CMakeLists.txt'
        Anchor = '    stena_stem_client.cpp'
        Insert = "    stena_stem_client.cpp`n    stena_window_chrome.cpp"
        Marker = 'stena_window_chrome.cpp'
    },
    @{
        Name = 'backend-cmake-h'
        File = 'src/frontends/gui/backend/CMakeLists.txt'
        Anchor = '      stena_stem_client.h'
        Insert = "      stena_stem_client.h`n      stena_window_chrome.h"
        Marker = 'stena_window_chrome.h'
    },
    @{
        Name = 'gui-cmake-qml'
        File = 'src/frontends/gui/CMakeLists.txt'
        Anchor = '  components/MainMenuBar.qml'
        Insert = "  components/MainMenuBar.qml`n  components/StenaTitleBar.qml"
        Marker = 'components/StenaTitleBar.qml'
    },
    @{
        # Merged header: integrated title bar above the toolbar.
        # The embedded MainMenuBar carries the exact same wiring
        # as the native one below; only one of them is enabled.
        Name = 'projectwindow-integrated-header'
        File = 'src/frontends/gui/qml/views/ProjectWindow.qml'
        Anchor = '  header: MainToolbar {`n    id: headerBar`n'
        Insert = @'
  header: ColumnLayout {
    spacing: 0

    StenaTitleBar {
      Layout.fillWidth: true
      aboutDialog: windowAboutDialog
      appWindow: root
      preferencesDialog: windowPreferencesDialog
      stemDialog: windowStemDialog
      titleText: root.title
      visible: StenaWindowChrome.integrated

      MainMenuBar {
        id: integratedMenuBar

        aboutDialog: windowAboutDialog
        copyAction: root.copyAction
        cutAction: root.cutAction
        deleteAction: root.deleteAction
        deviceManager: root.deviceManager
        dockWorkspace: projectDockWorkspace
        duplicateAction: root.duplicateAction
        enabled: StenaWindowChrome.integrated
        exportDialog: windowExportDialog
        importFileDialog: windowImportFileDialog
        loadController: windowLoadController
        pasteAction: root.pasteAction
        preferencesDialog: windowPreferencesDialog
        saveController: windowSaveController
        scriptFileDialog: windowScriptFileDialog
        session: root.session
        stemDialog: windowStemDialog
      }
    }

    MainToolbar {
      id: headerBar

      Layout.fillWidth: true
'@
        Marker = 'id: integratedMenuBar'
    },
    @{
        # Close the header ColumnLayout and disable the native
        # menu bar while the integrated header is in use.
        Name = 'projectwindow-native-menubar-off'
        File = 'src/frontends/gui/qml/views/ProjectWindow.qml'
        Anchor = '    session: root.session`n  }`n  menuBar: MainMenuBar {`n    id: mainMenuBar`n'
        Insert = @'
    session: root.session
    }
  }
  menuBar: StenaWindowChrome.integrated ? null : MainMenuBar {
    id: mainMenuBar

    enabled: !StenaWindowChrome.integrated
'@
        Marker = 'menuBar: StenaWindowChrome.integrated ? null'
    }
)

$failures = @()
$planned = @()

foreach ($c in $copies) {
    $src = Join-Path $FilesDir $c.Src
    if (-not (Test-Path $src)) { $failures += "overlay file missing: $src"; continue }
    $planned += "COPY $($c.Src) -> $($c.Dst)"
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
    # Anchors use `n; normalize CRLF in the target for matching, then
    # write back with the file's original line endings preserved by
    # only replacing the exact anchor slice found.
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
    $insert = $p.Insert.Replace('`n', $eol)
    $texts[$path] = $text.Substring(0, $idx) + $insert + $text.Substring($idx + $anchorLf.Length)
    $planned += "PATCH $($p.Name) in $($p.File)"
}

if ($failures.Count -gt 0) {
    Write-Host '::error::apply-titlebar failed; nothing written.'
    $failures | ForEach-Object { Write-Host "  FAIL: $_" }
    exit 1
}

$planned | ForEach-Object { Write-Host $_ }
if ($DryRun) { Write-Host 'DryRun: nothing written.'; exit 0 }

foreach ($c in $copies) {
    $dst = Join-Path $root $c.Dst
    Copy-Item (Join-Path $FilesDir $c.Src) $dst -Force
}
foreach ($path in $texts.Keys) {
    [IO.File]::WriteAllText($path, $texts[$path])
}
Write-Host 'apply-titlebar: OK'
