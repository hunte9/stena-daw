# apply-stem.ps1 - Stena Stem integration inside Stena DAW.
#
# Copies the Stena Stem client/dialog sources into the pinned upstream
# tree and applies small anchored patches (menu entry, dialog wiring,
# build lists, Qt Network link). Idempotent; fails loudly and writes
# nothing when an anchor is missing (alpha moves fast - a missing
# anchor is a review point, not a silent skip).
#
# Pinned upstream: 68ebc90c9c7ca2482f94b8853a4a8b31d9e74262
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

# --- file copies: overlay file -> destination in upstream tree ---
$copies = @(
    @{ Src = 'stena_stem_client.h';   Dst = 'src/frontends/gui/backend/stena_stem_client.h' },
    @{ Src = 'stena_stem_client.cpp'; Dst = 'src/frontends/gui/backend/stena_stem_client.cpp' },
    @{ Src = 'StemDialog.qml';        Dst = 'src/frontends/gui/qml/views/StemDialog.qml' }
)

# --- anchored text patches ---
$patches = @(
    @{
        Name = 'backend-cmake-cpp'
        File = 'src/frontends/gui/backend/CMakeLists.txt'
        Anchor = '    file_importer.cpp'
        Insert = "    file_importer.cpp`n    stena_stem_client.cpp"
        Marker = 'stena_stem_client.cpp'
    },
    @{
        Name = 'backend-cmake-h'
        File = 'src/frontends/gui/backend/CMakeLists.txt'
        Anchor = '      file_importer.h'
        Insert = "      file_importer.h`n      stena_stem_client.h"
        Marker = 'stena_stem_client.h'
    },
    @{
        Name = 'gui-cmake-qml'
        File = 'src/frontends/gui/CMakeLists.txt'
        Anchor = '  views/ExportDialog.qml'
        Insert = "  views/ExportDialog.qml`n  views/StemDialog.qml"
        Marker = 'views/StemDialog.qml'
    },
    @{
        Name = 'link-qt-network'
        File = 'src/CMakeLists.txt'
        Anchor = '    Qt6::Concurrent'
        Insert = "    Qt6::Concurrent`n    Qt6::Network"
        Marker = 'Qt6::Network'
    },
    @{
        Name = 'menubar-property'
        File = 'src/frontends/gui/qml/components/MainMenuBar.qml'
        Anchor = '  required property ExportDialog exportDialog'
        Insert = "  required property ExportDialog exportDialog`n  required property StemDialog stemDialog"
        Marker = 'required property StemDialog stemDialog'
    },
    @{
        Name = 'menubar-stem-menu'
        File = 'src/frontends/gui/qml/components/MainMenuBar.qml'
        Anchor = '  Menu {`n    title: qsTr("&Help")'
        Insert = "  Menu {`n    title: qsTr(`"&Stem`")`n`n    Action {`n      text: qsTr(`"Stem Song…`")`n`n      onTriggered: root.stemDialog.open()`n    }`n  }`n`n  Menu {`n    title: qsTr(`"&Help`")"
        Marker = 'title: qsTr("&Stem")'
    },
    @{
        Name = 'projectwindow-dialog'
        File = 'src/frontends/gui/qml/views/ProjectWindow.qml'
        Anchor = '  ExportDialog {'
        Insert = "  StemDialog {`n    id: windowStemDialog`n`n    session: root.session`n  }`n`n  ExportDialog {"
        Marker = 'id: windowStemDialog'
    },
    @{
        Name = 'projectwindow-menubar-wire'
        File = 'src/frontends/gui/qml/views/ProjectWindow.qml'
        Anchor = '    exportDialog: windowExportDialog'
        Insert = "    exportDialog: windowExportDialog`n    stemDialog: windowStemDialog"
        Marker = 'stemDialog: windowStemDialog'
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
    Write-Host '::error::apply-stem failed; nothing written.'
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
Write-Host 'apply-stem: OK'
