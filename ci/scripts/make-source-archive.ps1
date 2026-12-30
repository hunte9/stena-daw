# make-source-archive.ps1 - AGPL corresponding-source archive.
#
# Stena DAW is a modified version of Zrythm (AGPL-3.0-or-later + trademark
# terms, see audit/AUDIT.md). Every binary we hand over must come with the
# corresponding source: exact upstream pin + our patches + build scripts.
# This script builds dist/StenaDAW-<version>-source.zip containing:
#   - the working-tree source as actually built (tracked files with rebrand
#     modifications applied, plus untracked non-ignored files the rebrand
#     added, e.g. icons) - NOT just `git archive HEAD`, which would miss
#     uncommitted rebrand changes
#   - submodule sources (ext/conan-center-index) the same way
#   - patches.patch: `git diff --binary` of tracked modifications, so the
#     changes are also reviewable as a patch against HEAD
#   - SOURCE-INFO.txt: version, HEAD commit, upstream pin, rebrand status
#   - LICENSES/ (verified present; build fails without it)

param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$DistDir = "dist",
    [string]$UpstreamPin = "68ebc90c9c7ca2482f94b8853a4a8b31d9e74262",
    [string]$RebrandStatus = "unknown",
    # Overlay-repo commit (hunte9/stena-daw: CI + patches only). In CI the
    # build tree's .git is the upstream repo fetched at the pin, so HEAD
    # below is the upstream commit, NOT the overlay commit - record both.
    [string]$OverlayCommit = "unknown"
)

$ErrorActionPreference = "Stop"

if ($Version -notmatch "^[0-9A-Za-z][0-9A-Za-z.+\-]*$") {
    throw "Version '$Version' contains characters unsafe for file names."
}

$archiveName = "StenaDAW-$Version-source.zip"
$stageRoot = Join-Path $DistDir "source-staging"
$stage = Join-Path $stageRoot "StenaDAW-$Version-source"
if (Test-Path $stageRoot) { Remove-Item $stageRoot -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null

# Paths that are build output, never source.
$ExcludePrefixes = @("conan-home/", "conanbuild/", "dist/", "venv/", ".git/")
$ExcludeFiles = @("build-log.txt", "audit-report.txt", "ctest.log",
                  "install-verify.log", "inno-new.log", "inno-previous.log")

function Test-Excluded {
    param([string]$RelPath)
    $p = $RelPath -replace "\\", "/"
    foreach ($prefix in $ExcludePrefixes) {
        if ($p.StartsWith($prefix)) { return $true }
    }
    if ($ExcludeFiles -contains $p) { return $true }
    return $false
}

function Copy-SourceTree {
    param([string]$RepoDir, [string]$DestDir, [string]$Label)
    # Tracked files (working-tree content, so rebrand edits are included)
    # plus untracked files that are not git-ignored (rebrand additions).
    $tracked = git -C $RepoDir ls-files
    if ($LASTEXITCODE -ne 0) { throw "git ls-files failed in $RepoDir" }
    $untracked = git -C $RepoDir ls-files --others --exclude-standard
    if ($LASTEXITCODE -ne 0) { throw "git ls-files --others failed in $RepoDir" }
    $count = 0
    foreach ($rel in @($tracked) + @($untracked)) {
        if (-not $rel) { continue }
        if (Test-Excluded $rel) { continue }
        $src = Join-Path $RepoDir $rel
        if (-not (Test-Path $src -PathType Leaf)) { continue }
        $dst = Join-Path $DestDir $rel
        $dstDir = Split-Path $dst -Parent
        if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
        Copy-Item $src $dst -Force
        $count++
    }
    Write-Host "$Label`: copied $count files"
    return $count
}

$total = Copy-SourceTree -RepoDir "." -DestDir $stage -Label "main repo"

# Submodules: git ls-files in the parent only lists the gitlink, so copy
# each submodule's own tree into place.
$submodules = @()
if (Test-Path ".gitmodules") {
    $submodules = git config --file .gitmodules --get-regexp path |
        ForEach-Object { ($_ -split "\s+", 2)[1] }
}
foreach ($sub in $submodules) {
    if (Test-Path (Join-Path $sub ".git")) {
        $total += Copy-SourceTree -RepoDir $sub -DestDir (Join-Path $stage $sub) -Label "submodule $sub"
    } else {
        Write-Host "::warning::Submodule $sub not initialized - its source is MISSING from the archive."
    }
}

# Patch of tracked modifications vs HEAD (binary-safe).
$patchPath = Join-Path $stage "patches.patch"
git diff --binary HEAD -- . ":(exclude)conan-home" ":(exclude)dist" ":(exclude)conanbuild" |
    Out-File -FilePath $patchPath -Encoding UTF8
if ((Get-Item $patchPath).Length -eq 0) {
    Set-Content -Path $patchPath -Value "# No tracked-file modifications vs HEAD at packaging time." -Encoding ASCII
}

# SOURCE-INFO.txt
$head = (git rev-parse HEAD).Trim()
$upstreamVersion = ""
if (Test-Path "VERSION.txt") { $upstreamVersion = (Get-Content "VERSION.txt" -Raw).Trim() }
$info = @(
    "Stena DAW $Version - corresponding source (AGPL-3.0-or-later)",
    "",
    "Stena DAW is a modified version of the Zrythm DAW (https://www.zrythm.org).",
    "It is not affiliated with or endorsed by the Zrythm project.",
    "",
    "Build tree HEAD (upstream): $head",
    "Overlay repo commit:   $OverlayCommit (hunte9/stena-daw, CI + patches)",
    "Upstream pinned commit: $UpstreamPin",
    "Upstream VERSION.txt:  $upstreamVersion",
    "Rebrand status:        $RebrandStatus",
    "Packaged (UTC):        $(Get-Date -Format o)",
    "",
    "Contents: full source tree as built (upstream pin fetched in CI,",
    "including rebrand changes and submodule sources), patches.patch",
    "(tracked modifications vs upstream HEAD), LICENSES/ with upstream",
    "license texts, ci/ build scripts and .github/ workflow from the",
    "overlay repo at the overlay commit above.",
    "Build recipe: ci/README.md and scripts/build-windows.ps1.",
    "License: AGPL-3.0-or-later plus upstream Section 7 trademark terms;",
    "see LICENSES/LicenseRef-ZrythmLicense.txt. Keep copyright notices."
)
Set-Content -Path (Join-Path $stage "SOURCE-INFO.txt") -Value $info -Encoding UTF8

if (-not (Test-Path (Join-Path $stage "LICENSES"))) {
    throw "LICENSES/ missing from source staging - AGPL archive would be incomplete. Refusing to package."
}

$archivePath = Join-Path $DistDir $archiveName
if (Test-Path $archivePath) { Remove-Item $archivePath -Force }
Compress-Archive -Path $stage -DestinationPath $archivePath -CompressionLevel Optimal
Remove-Item $stageRoot -Recurse -Force

$item = Get-Item $archivePath
if ($item.Length -le 0) { throw "Source archive is empty: $archivePath" }
Write-Host ("Source archive: {0} ({1:N1} MB, {2} files staged)" -f $archiveName, ($item.Length / 1MB), $total)
Write-Host "SOURCE_ARCHIVE_OK"
