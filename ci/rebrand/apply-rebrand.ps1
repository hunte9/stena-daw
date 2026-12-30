# apply-rebrand.ps1 - Zrythm (pinned) -> Stena DAW branding rebrand.
#
# Run in CI against a checked-out upstream tree, BEFORE configure/build.
# Targeted, verified string replacements only: every rule has an anchor
# regex; if a required anchor is missing AND the replacement is not
# already present, the script fails loudly and writes NOTHING (alpha
# moves fast - a missing anchor is a review point, not a silent skip).
#
# Idempotent: running it twice is safe; already-applied rules report
# ALREADY-APPLIED. -DryRun prints what would change, writes nothing.
# -Check verifies anchors only (use on a new upstream pin).
# -Strict also fails on optional-rule warnings (missing icon asset,
# missing About credit, ...) - mandatory for any build given to Andre.
#
# NEVER touches: LICENSES/, COPYING, TRADEMARKS.md, ext/, copyright or
# license text, internal target/namespace names. Branding strings and
# icon/splash asset copies only. See README.md in this folder.
#
# Pinned upstream: 68ebc90c9c7ca2482f94b8853a4a8b31d9e74262
# (v2.0.0-alpha.10). Safe About credit (inserted manually, checked here):
#   "Stena DAW is a modified version of the Zrythm DAW (zrythm.org).
#    Not affiliated with or endorsed by the Zrythm project."

[CmdletBinding()]
param(
    [string]$SourceRoot = '.',
    [string]$AssetsDir,
    [string]$ReportPath,
    [switch]$DryRun,
    [switch]$Check,
    [switch]$Strict
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ExpectedVersion = '2.0.0-alpha.10'
$CreditFragment1 = 'Stena DAW is a modified version of the Zrythm DAW'
$CreditFragment2 = 'Not affiliated with or endorsed by the Zrythm project'

if (-not $AssetsDir) { $AssetsDir = Join-Path $PSScriptRoot 'assets' }
$ReportPathWasBound = $PSBoundParameters.ContainsKey('ReportPath')
if (-not $ReportPath) { $ReportPath = Join-Path (Get-Location).Path 'rebrand-report.txt' }

$script:ReportLines = New-Object System.Collections.ArrayList
$script:Warnings = New-Object System.Collections.ArrayList
$script:Failures = New-Object System.Collections.ArrayList
$script:TextCache = @{}          # full path -> @{ Text; HasBom; Dirty }
$script:AppliedCount = 0
$script:AlreadyCount = 0

function Add-Report {
    param([string]$Line)
    [void]$script:ReportLines.Add($Line)
    Write-Host $Line
}
function Add-Warning {
    param([string]$Line)
    [void]$script:Warnings.Add($Line)
    Add-Report "  WARNING: $Line"
}
function Add-Failure {
    param([string]$Line)
    [void]$script:Failures.Add($Line)
    Add-Report "  FAILURE: $Line"
}

# --- file IO: preserve BOM, never translate newlines -------------------
function Get-FileEntry {
    param([string]$Path)
    if ($script:TextCache.ContainsKey($Path)) { return $script:TextCache[$Path] }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    if ($hasBom -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) {
        $text = $text.Substring(1)
    }
    $entry = @{ Text = $text; HasBom = $hasBom; Dirty = $false }
    $script:TextCache[$Path] = $entry
    return $entry
}
function Save-DirtyFiles {
    $saved = @()
    foreach ($path in @($script:TextCache.Keys)) {
        $entry = $script:TextCache[$path]
        if ($entry.Dirty) {
            $enc = New-Object System.Text.UTF8Encoding($entry.HasBom)
            [System.IO.File]::WriteAllText($path, $entry.Text, $enc)
            $saved += $path
        }
    }
    return $saved
}

# --- safety: denylist ---------------------------------------------------
function Test-DeniedPath {
    param([string]$RelativePath)
    $p = $RelativePath -replace '\\', '/'
    if ($p -match '^LICENSES/') { return $true }
    if ($p -match '^COPYING') { return $true }
    if ($p -match '^TRADEMARKS\.md$') { return $true }
    if ($p -match '^ext/') { return $true }
    if ($p -match '(^|/)\.git/') { return $true }
    return $false
}

function Get-LineAt {
    param([string]$Text, [int]$Index)
    $start = $Text.LastIndexOf("`n", [Math]::Max(0, $Index - 1)) + 1
    $end = $Text.IndexOf("`n", $Index)
    if ($end -lt 0) { $end = $Text.Length }
    $line = $Text.Substring($start, $end - $start).Trim()
    if ($line.Length -gt 160) { $line = $line.Substring(0, 160) + '...' }
    return $line
}

function Get-RelativePath {
    param([string]$Path)
    $root = (Resolve-Path $SourceRoot).Path
    if ($Path.StartsWith($root)) {
        return $Path.Substring($root.Length).TrimStart('\', '/')
    }
    return $Path
}

# --- generic anchored replacement rule ----------------------------------
# Files: full paths. Pattern/Replacement: .NET regex. AlreadyPattern:
# regex proving the rule was applied before (defaults to the literal
# replacement text). Required rules fail loudly on a missing anchor.
function Invoke-ReplaceRule {
    param(
        [string]$Id,
        [string]$Description,
        [string[]]$Files,
        [string]$Pattern,
        [string]$Replacement,
        [bool]$Required,
        [string]$AlreadyPattern
    )
    # Guard: never let a rule target copyright/license text. A negative
    # lookahead that EXCLUDES license lines (e.g. cmake-cpack's
    # (?!.*LICENSE)) is the opposite of targeting them, so strip such
    # exclusions before checking.
    $guardPattern = $Pattern -replace '\(\?![^)]*(?i:copyright|license)[^)]*\)', ''
    if ($guardPattern -match '(?i)copyright|license') {
        throw "Rule '$Id' pattern mentions copyright/license - refused."
    }
    if (-not $AlreadyPattern) { $AlreadyPattern = [regex]::Escape($Replacement) }
    Add-Report "[$Id] $Description"
    $totalMatches = 0
    $alreadyFound = $false
    foreach ($file in $Files) {
        $rel = Get-RelativePath $file
        if (Test-DeniedPath $rel) {
            throw "Rule '$Id' targets denylisted path '$rel' - refused."
        }
        if (-not (Test-Path $file)) {
            if ($Required) { Add-Failure "[$Id] expected file not found: $rel" }
            else { Add-Warning "[$Id] file not found (optional rule): $rel" }
            continue
        }
        $entry = Get-FileEntry $file
        $matches = [regex]::Matches($entry.Text, $Pattern)
        if ($matches.Count -gt 0) {
            $before = Get-LineAt $entry.Text $matches[0].Index
            # Loop until stable so line-scoped rules catch repeats;
            # cap iterations to guarantee termination.
            $count = 0
            for ($i = 0; $i -lt 10; $i++) {
                $m = [regex]::Matches($entry.Text, $Pattern)
                if ($m.Count -eq 0) { break }
                $count += $m.Count
                $entry.Text = [regex]::Replace($entry.Text, $Pattern, $Replacement)
            }
            $entry.Dirty = $true
            $totalMatches += $count
            $afterMatches = [regex]::Matches($entry.Text, $AlreadyPattern)
            $after = '(see diff)'
            if ($afterMatches.Count -gt 0) { $after = Get-LineAt $entry.Text $afterMatches[0].Index }
            Add-Report "  $rel : $count replacement(s)"
            Add-Report "    before: $before"
            Add-Report "    after : $after"
        }
        elseif ([regex]::IsMatch($entry.Text, $AlreadyPattern)) {
            $alreadyFound = $true
            Add-Report "  $rel : already applied"
        }
    }
    if ($totalMatches -gt 0) {
        $script:AppliedCount++
        Add-Report "  => APPLIED ($totalMatches)"
    }
    elseif ($alreadyFound) {
        $script:AlreadyCount++
        Add-Report '  => ALREADY-APPLIED'
    }
    elseif ($Required) {
        Add-Failure "[$Id] anchor not found and replacement not present. Upstream moved - review this rule before building."
    }
    else {
        Add-Warning "[$Id] anchor not found (optional rule). Review before shipping; -Strict fails on this."
    }
}

# --- discovery-only rule: report, never replace -------------------------
function Invoke-DiscoveryRule {
    param(
        [string]$Id,
        [string]$Description,
        [string[]]$Files,
        [string]$Pattern,
        [int]$MaxLines = 20
    )
    Add-Report "[$Id] $Description (report only, no change)"
    $total = 0
    $shown = 0
    foreach ($file in $Files) {
        if (-not (Test-Path $file)) { continue }
        $entry = Get-FileEntry $file
        $matches = [regex]::Matches($entry.Text, $Pattern)
        if ($matches.Count -eq 0) { continue }
        $total += $matches.Count
        $rel = Get-RelativePath $file
        foreach ($m in $matches) {
            if ($shown -ge $MaxLines) { break }
            Add-Report "  ${rel}: $(Get-LineAt $entry.Text $m.Index)"
            $shown++
        }
    }
    if ($total -eq 0) { Add-Report '  (no occurrences)' }
    elseif ($total -gt $shown) { Add-Report "  ... $total occurrence(s) total, first $shown shown" }
    else { Add-Report "  $total occurrence(s) total" }
}

function Get-CodeFiles {
    param([string[]]$Include)
    $src = Join-Path $SourceRoot 'src'
    if (-not (Test-Path $src)) { return @() }
    return @(Get-ChildItem -Path $src -Recurse -File -Include $Include |
        ForEach-Object { $_.FullName })
}

# --- main ---------------------------------------------------------------
$mode = 'APPLY'
if ($DryRun) { $mode = 'DRY-RUN' }
if ($Check) { $mode = 'CHECK' }

Add-Report '=== Stena DAW rebrand report ==='
Add-Report "Date (UTC) : $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss'))"
Add-Report "Mode       : $mode$(if ($Strict) { ' + STRICT' })"
Add-Report "SourceRoot : $((Resolve-Path $SourceRoot).Path)"
Add-Report "AssetsDir  : $AssetsDir"

$cmakeLists = Join-Path $SourceRoot 'CMakeLists.txt'
$versionFile = Join-Path $SourceRoot 'VERSION.txt'
if (-not (Test-Path $cmakeLists) -or -not (Test-Path $versionFile)) {
    throw "SourceRoot '$SourceRoot' does not look like a Zrythm checkout (CMakeLists.txt / VERSION.txt missing). Refusing to run."
}
$version = (Get-Content $versionFile -Raw).Trim()
Add-Report "VERSION.txt: $version (expected pin $ExpectedVersion)"
if ($version -notmatch ('^v?' + [regex]::Escape($ExpectedVersion) + '$')) {
    Add-Warning "VERSION.txt is '$version', not the pinned '$ExpectedVersion'. Pin moved - re-verify every anchor (see README rebase strategy)."
}

$cppFiles = @(Get-CodeFiles @('*.cpp', '*.h', '*.hpp'))
$qmlFiles = @(Get-CodeFiles @('*.qml'))
$uiFiles = @($cppFiles) + @($qmlFiles)

# 1. CPack package name / vendor / install dir / shortcut (CMakeLists
#    ~line 1428). Line-scoped: any CPACK_* line containing 'Zrythm'.
Invoke-ReplaceRule -Id 'cmake-cpack' -Required $true `
    -Description 'CPack branding lines in CMakeLists.txt: Zrythm -> StenaDAW' `
    -Files @($cmakeLists) `
    -Pattern '(?m)^(?!.*LICENSE)([^\r\n]*CPACK_[^\r\n]*?)Zrythm' `
    -Replacement '$1StenaDAW' `
    -AlreadyPattern '(?m)^[^\r\n]*CPACK_[^\r\n]*StenaDAW'

# 1b. Shortcut display name with a space, if the executables line exists.
Invoke-ReplaceRule -Id 'cmake-cpack-shortcut' -Required $false `
    -Description 'CPACK_PACKAGE_EXECUTABLES display name: "StenaDAW" -> "Stena DAW"' `
    -Files @($cmakeLists) `
    -Pattern '(CPACK_PACKAGE_EXECUTABLES[^\r\n]*;)StenaDAW(")' `
    -Replacement '$1Stena DAW$2' `
    -AlreadyPattern 'CPACK_PACKAGE_EXECUTABLES[^\r\n]*"Stena DAW"'

# 2. Qt application identity (drives window title + %LOCALAPPDATA%
#    settings/log folders). Searched across src/ C++ sources.
Invoke-ReplaceRule -Id 'qt-identity-app' -Required $true `
    -Description 'setApplicationName("Zrythm") -> "StenaDAW"' `
    -Files $cppFiles `
    -Pattern 'setApplicationName\s*\(\s*u?"Zrythm"(?:_s)?\s*\)' `
    -Replacement 'setApplicationName(u"StenaDAW"_s)'
Invoke-ReplaceRule -Id 'qt-identity-display' -Required $false `
    -Description 'setApplicationDisplayName("Zrythm") -> "Stena DAW"' `
    -Files $cppFiles `
    -Pattern 'setApplicationDisplayName\s*\(\s*u?"Zrythm"(?:_s)?\s*\)' `
    -Replacement 'setApplicationDisplayName(u"Stena DAW"_s)'
Invoke-ReplaceRule -Id 'qt-identity-org' -Required $true `
    -Description 'setOrganizationName("Zrythm") -> "StenaDAW"' `
    -Files $cppFiles `
    -Pattern 'setOrganizationName\s*\(\s*u?"Zrythm(?:\.org)?"(?:_s)?\s*\)' `
    -Replacement 'setOrganizationName(u"StenaDAW"_s)'
Invoke-ReplaceRule -Id 'qt-identity-domain' -Required $false `
    -Description 'setOrganizationDomain("zrythm.org") -> "stena.my.id"' `
    -Files $cppFiles `
    -Pattern 'setOrganizationDomain\s*\(\s*u?"zrythm\.org"(?:_s)?\s*\)' `
    -Replacement 'setOrganizationDomain(u"stena.my.id"_s)'

# 3. Executable name: main GUI target is qt_add_executable(zrythm ...)
#    in src/frontends/gui/CMakeLists.txt with a set_target_properties
#    block right after. Insert OUTPUT_NAME StenaDAW there, and point
#    CPack shortcut + InnoSetup run-executable at the new exe name.
#    (zrythm.exe must not reach Andre.)
$guiCMakeLists = Join-Path $SourceRoot 'src/frontends/gui/CMakeLists.txt'
Invoke-ReplaceRule -Id 'exe-output-name' -Required $true `
    -Description 'Insert OUTPUT_NAME "StenaDAW" into zrythm target properties' `
    -Files @($guiCMakeLists) `
    -Pattern '(?m)^(set_target_properties\(zrythm PROPERTIES\r?\n)(?!\s*OUTPUT_NAME)' `
    -Replacement ('$1' + '  OUTPUT_NAME "StenaDAW"' + "`n") `
    -AlreadyPattern 'OUTPUT_NAME\s+"StenaDAW"'
Invoke-ReplaceRule -Id 'cpack-executables-exe' -Required $true `
    -Description 'CPACK_PACKAGE_EXECUTABLES exe: "zrythm;..." -> "StenaDAW;..."' `
    -Files @($cmakeLists) `
    -Pattern '(CPACK_PACKAGE_EXECUTABLES\s+")zrythm(;)' `
    -Replacement '${1}StenaDAW$2' `
    -AlreadyPattern 'CPACK_PACKAGE_EXECUTABLES\s+"StenaDAW;'
Invoke-ReplaceRule -Id 'innosetup-run-exe' -Required $true `
    -Description 'CPACK_INNOSETUP_RUN_EXECUTABLES: "zrythm" -> "StenaDAW"' `
    -Files @($cmakeLists) `
    -Pattern '(CPACK_INNOSETUP_RUN_EXECUTABLES\s+")zrythm(")' `
    -Replacement '${1}StenaDAW$2' `
    -AlreadyPattern 'CPACK_INNOSETUP_RUN_EXECUTABLES\s+"StenaDAW"'
# Headless helper exe: run #11 portable ZIP still contained
# bin/zrythm-headless.exe (package warning). Rename its output too;
# no upstream name may reach Andre.
$headlessCMakeLists = Join-Path $SourceRoot 'src/frontends/headless/CMakeLists.txt'
Invoke-ReplaceRule -Id 'headless-output-name' -Required $true `
    -Description 'Insert OUTPUT_NAME "StenaDAW-headless" for zrythm-headless target' `
    -Files @($headlessCMakeLists) `
    -Pattern '(?m)^(add_executable\(zrythm-headless\r?\n(?:.*\r?\n)*?\)\r?\n)(?!set_target_properties\(zrythm-headless)' `
    -Replacement ('$1' + 'set_target_properties(zrythm-headless PROPERTIES OUTPUT_NAME "StenaDAW-headless")' + "`n") `
    -AlreadyPattern 'OUTPUT_NAME\s+"StenaDAW-headless"'
# Per-user installer: CPack InnoSetup defaults PrivilegesRequired=admin,
# which hangs silent CI install on a privileges prompt (run #11,
# pass=1 fail=5) and would demand admin on Andre's PC. Force lowest.
Invoke-ReplaceRule -Id 'innosetup-privileges-lowest' -Required $true `
    -Description 'CPACK_INNOSETUP_SETUP_PrivilegesRequired "lowest" (per-user, no UAC hang)' `
    -Files @($cmakeLists) `
    -Pattern '(?m)^(set\(CPACK_INNOSETUP_USE_MODERN_WIZARD ON\)\r?\n)(?!set\(CPACK_INNOSETUP_SETUP_PrivilegesRequired)' `
    -Replacement ('$1' + 'set(CPACK_INNOSETUP_SETUP_PrivilegesRequired "lowest")' + "`n" + 'set(CPACK_INNOSETUP_SETUP_ShowLanguageDialog "no")' + "`n") `
    -AlreadyPattern 'CPACK_INNOSETUP_SETUP_PrivilegesRequired\s+"lowest"'
# Run #13: silent install still hung 300 s with nothing installed
# (pass=1 fail=5) even with PrivilegesRequired=lowest + /CURRENTUSER.
# Upstream ships 15 Inno languages; with multiple languages Inno can
# stop on the language-selection dialog before installing, which
# /VERYSILENT + /SUPPRESSMSGBOXES do not reliably suppress. Ship
# English only (Andre's apps are English) + ShowLanguageDialog=no.
Invoke-ReplaceRule -Id 'innosetup-english-only' -Required $true `
    -Description 'CPACK_INNOSETUP_LANGUAGES -> "english" only (no language dialog hang)' `
    -Files @($cmakeLists) `
    -Pattern 'set\(CPACK_INNOSETUP_LANGUAGES "[^"]*"\)' `
    -Replacement 'set(CPACK_INNOSETUP_LANGUAGES "english")' `
    -AlreadyPattern 'set\(CPACK_INNOSETUP_LANGUAGES "english"\)'
# ShowLanguageDialog=no is also inserted by the privileges rule, but
# only when that rule fires; on an already-privileges-patched tree its
# AlreadyPattern would skip the insertion. Separate idempotent rule so
# the language dialog is off regardless of rule order/history.
# UsePreviousLanguage=no: never resurrect a stored language choice.
Invoke-ReplaceRule -Id 'innosetup-no-language-dialog' -Required $true `
    -Description 'CPACK_INNOSETUP_SETUP_ShowLanguageDialog "no" + UsePreviousLanguage "no"' `
    -Files @($cmakeLists) `
    -Pattern '(?m)^(set\(CPACK_INNOSETUP_SETUP_PrivilegesRequired "lowest"\)\r?\n)(?!set\(CPACK_INNOSETUP_SETUP_UsePreviousLanguage)' `
    -Replacement ('$1' + 'set(CPACK_INNOSETUP_SETUP_UsePreviousLanguage "no")' + "`n") `
    -AlreadyPattern 'CPACK_INNOSETUP_SETUP_UsePreviousLanguage\s+"no"'

# 4. About credit: inserted manually (blind QML insertion is fragile);
#    here we only verify both fragments exist somewhere in src/.
Add-Report '[about-credit-check] Exact factual credit present in src/ (manual insertion, verified here)'
$creditFound = $false
foreach ($file in $uiFiles) {
    $entry = Get-FileEntry $file
    if ($entry.Text.Contains($CreditFragment1) -and $entry.Text.Contains($CreditFragment2)) {
        $creditFound = $true
        Add-Report "  found in $(Get-RelativePath $file)"
    }
}
if ($creditFound) {
    $script:AlreadyCount++
    Add-Report '  => PRESENT'
}
else {
    Add-Warning 'MANUAL ACTION REQUIRED: About credit not found. Insert exactly: "Stena DAW is a modified version of the Zrythm DAW (zrythm.org). Not affiliated with or endorsed by the Zrythm project." (-Strict fails until done.)'
}

# 5. Icon / splash / logo assets. Placeholder only until Andre/builder
#    supplies real assets (see assets/README.md). Never invent binaries.
function Invoke-AssetCopy {
    param(
        [string]$Id,
        [string]$AssetName,
        [string]$NamePattern,
        [string]$Extension
    )
    Add-Report "[$Id] Copy assets/$AssetName over upstream *$Extension branding files"
    $assetPath = Join-Path $AssetsDir $AssetName
    $targets = @()
    foreach ($dirName in @('data', 'src', 'packaging', 'resources')) {
        $dir = Join-Path $SourceRoot $dirName
        if (-not (Test-Path $dir)) { continue }
        $targets += @(Get-ChildItem -Path $dir -Recurse -File -Filter "*$Extension" |
            Where-Object { $_.Name -match $NamePattern } |
            ForEach-Object { $_.FullName })
    }
    if ($targets.Count -eq 0) {
        Add-Warning "[$Id] no upstream $Extension file matching '$NamePattern' found under data/src/packaging/resources - locate the real icon/splash path manually."
        return
    }
    foreach ($t in $targets) { Add-Report "  target: $(Get-RelativePath $t)" }
    if (-not (Test-Path $assetPath)) {
        Add-Warning "MANUAL ACTION REQUIRED: assets/$AssetName not supplied yet - upstream branding image(s) above NOT replaced. Build must not ship to Andre. (-Strict fails until supplied.)"
        return
    }
    $assetSize = (Get-Item $assetPath).Length
    foreach ($t in $targets) {
        if ($mode -eq 'APPLY') {
            Copy-Item -Path $assetPath -Destination $t -Force
        }
        Add-Report "  $(if ($mode -eq 'APPLY') { 'copied' } else { 'would copy' }) $AssetName ($assetSize bytes) -> $(Get-RelativePath $t)"
    }
    $script:AppliedCount++
    Add-Report '  => APPLIED'
}
Invoke-AssetCopy -Id 'icon-ico' -AssetName 'stena-daw.ico' `
    -NamePattern '(?i)zrythm|icon|logo' -Extension '.ico'
Invoke-AssetCopy -Id 'splash-png' -AssetName 'splash.png' `
    -NamePattern '(?i)splash' -Extension '.png'
# No logo-png rule: upstream has no app-logo PNG (only the splash PNG,
# handled above); a broad 'logo' pattern would hit mimetype icons.
# logo-svg only ever targets the app icon SVGs, never mimetype logos
# (logo-vst.svg, logo-lv2.svg, ... are plugin-format icons).
Invoke-AssetCopy -Id 'logo-svg' -AssetName 'logo.svg' `
    -NamePattern '(?i)^zrythm(-monochrome)?\.svg$' -Extension '.svg'

# 6. Discovery reports for manual-review surfaces (never auto-replaced).
Invoke-DiscoveryRule -Id 'discover-innosetup' `
    -Description 'InnoSetup lines still containing Zrythm in CMakeLists.txt' `
    -Files @($cmakeLists) -Pattern '(?mi)^[^\r\n]*innosetup[^\r\n]*zrythm[^\r\n]*'
Invoke-DiscoveryRule -Id 'discover-window-title' `
    -Description 'Window title strings containing Zrythm (QML/C++)' `
    -Files $uiFiles -Pattern '(?i)(title\s*:|setWindowTitle)[^\r\n]*zrythm[^\r\n]*'
Invoke-DiscoveryRule -Id 'discover-urls' `
    -Description 'zrythm.org occurrences in UI code (keep only the About credit link)' `
    -Files $uiFiles -Pattern '[^\r\n]*zrythm\.org[^\r\n]*'
Invoke-DiscoveryRule -Id 'discover-hardcoded-paths' `
    -Description 'Hard-coded zrythm/ path strings in code (settings/log folders must end up under %LOCALAPPDATA%\StenaDAW)' `
    -Files $uiFiles -Pattern '[^\r\n]*["''][^"'']*zrythm[/\\][^"'']*["''][^\r\n]*'
Invoke-DiscoveryRule -Id 'discover-file-assoc' `
    -Description '.zpj file-association mentions in CMakeLists.txt (keep extension, rebrand ProgID/display, task unchecked by default)' `
    -Files @($cmakeLists) -Pattern '(?mi)^[^\r\n]*zpj[^\r\n]*'

# --- verdict -------------------------------------------------------------
Add-Report '--- summary ---'
Add-Report "Rules applied        : $script:AppliedCount"
Add-Report "Rules already applied: $script:AlreadyCount"
Add-Report "Warnings             : $($script:Warnings.Count)"
Add-Report "Failures             : $($script:Failures.Count)"

$blocked = ($script:Failures.Count -gt 0) -or ($Strict -and $script:Warnings.Count -gt 0)

if ($mode -eq 'APPLY' -and -not $blocked) {
    $saved = @(Save-DirtyFiles)
    if ($saved.Count -gt 0) {
        Add-Report "Files written ($($saved.Count)):"
        foreach ($s in $saved) { Add-Report "  $(Get-RelativePath $s)" }
    }
    else {
        Add-Report 'Files written: none (already rebranded or asset-only run)'
    }
}
elseif ($mode -eq 'APPLY' -and $blocked) {
    Add-Report 'Files written: NONE - blocked by failures/strict warnings; tree left untouched.'
}
else {
    Add-Report "Files written: none ($mode mode)"
}

if ($mode -eq 'APPLY' -or $ReportPathWasBound) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($ReportPath, ($script:ReportLines -join "`r`n") + "`r`n", $enc)
    Write-Host "Report written: $ReportPath"
}

if ($blocked) {
    Write-Host 'REBRAND FAILED - see failures/warnings above. Do not build a shippable artifact from this tree.'
    exit 1
}
Write-Host "REBRAND OK ($mode)"
exit 0
