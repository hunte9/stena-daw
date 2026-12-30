# package.ps1 - CPack packaging for Stena DAW (InnoSetup installer + ZIP).
#
# Runs cpack INNOSETUP and ZIP against the build tree, renames the outputs
# to the Stena DAW names, verifies they exist and are non-empty, sanity
# checks the portable ZIP actually contains an .exe, and writes
# dist/SHA256SUMS.txt + dist/sizes.json.
#
# Usage:
#   package.ps1 -Version 0.1.0 [-BuildDir conanbuild/Release] [-DistDir dist]
#               [-NameSuffix ""]            # e.g. -unbranded-smoke
#   package.ps1 -Version 0.1.0 -HashOnly    # only recompute hashes/sizes
#                                           # over everything in dist/
#                                           # (run again after the source
#                                           # archive lands in dist/)
#
# Product name is "Stena DAW" - no Zrythm trademark in branding (see
# audit/AUDIT.md). The rebrand step is responsible for the name INSIDE the
# installer; this script only controls the file names it ships as.

param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$BuildDir = "conanbuild/Release",
    [string]$DistDir = "dist",
    [string]$NameSuffix = "",
    [switch]$HashOnly
)

$ErrorActionPreference = "Stop"

if ($Version -notmatch "^[0-9A-Za-z][0-9A-Za-z.+\-]*$") {
    throw "Version '$Version' contains characters unsafe for file names."
}
if ($NameSuffix -ne "" -and $NameSuffix -notmatch "^-[0-9A-Za-z\-]+$") {
    throw "NameSuffix '$NameSuffix' must look like -unbranded-smoke."
}

$InstallerName = "StenaDAW-$Version$NameSuffix-Setup.exe"
$PortableName  = "StenaDAW-$Version$NameSuffix-portable.zip"

function Write-Hashes {
    # Hash every shippable file in dist/ (not the hash files themselves).
    $files = Get-ChildItem -Path $DistDir -File |
        Where-Object { $_.Name -notin @("SHA256SUMS.txt", "sizes.json") } |
        Sort-Object Name
    if (-not $files) { throw "No files in $DistDir to hash." }
    $sumLines = @()
    $sizes = [ordered]@{}
    foreach ($f in $files) {
        if ($f.Length -le 0) { throw "File $($f.FullName) is empty (0 bytes) - refusing to hash a broken artifact." }
        $hash = (Get-FileHash -Path $f.FullName -Algorithm SHA256).Hash.ToLower()
        # sha256sum-compatible format: "<hash>  <filename>"
        $sumLines += "$hash  $($f.Name)"
        $sizes[$f.Name] = [ordered]@{ bytes = $f.Length; sha256 = $hash }
        Write-Host ("  {0}  {1:N1} MB  {2}" -f $f.Name, ($f.Length / 1MB), $hash)
    }
    Set-Content -Path (Join-Path $DistDir "SHA256SUMS.txt") -Value $sumLines -Encoding ASCII
    ($sizes | ConvertTo-Json -Depth 3) |
        Set-Content -Path (Join-Path $DistDir "sizes.json") -Encoding UTF8
    Write-Host "Wrote $DistDir/SHA256SUMS.txt and $DistDir/sizes.json"
}

if (-not (Test-Path $DistDir)) { New-Item -ItemType Directory -Path $DistDir | Out-Null }

if ($HashOnly) {
    Write-Host "HashOnly mode: recomputing hashes over $DistDir"
    Write-Hashes
    exit 0
}

# ---- Locate CPack config ---------------------------------------------------
$cpackConfig = Join-Path $BuildDir "CPackConfig.cmake"
if (-not (Test-Path $cpackConfig)) {
    $found = Get-ChildItem -Path "conanbuild" -Recurse -Filter "CPackConfig.cmake" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($found) {
        $cpackConfig = $found.FullName
        Write-Host "CPackConfig.cmake found at $cpackConfig (not under $BuildDir)"
    } else {
        throw "CPackConfig.cmake not found under $BuildDir or conanbuild/. Did cmake --preset default run?"
    }
}

if (-not (Get-Command cpack -ErrorAction SilentlyContinue)) {
    throw "cpack not on PATH. It ships with CMake (Conan tool-require) - is the venv/conan environment active?"
}
# CPack's INNOSETUP generator needs ISCC.exe (Inno Setup 6).
$iscc = Get-Command iscc -ErrorAction SilentlyContinue
if (-not $iscc) {
    $known = "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
    if (Test-Path $known) {
        $env:PATH = "$env:PATH;C:\Program Files (x86)\Inno Setup 6"
        Write-Host "ISCC found at $known (added to PATH for this script)"
    } else {
        throw "Inno Setup 6 (ISCC.exe) not found. Install it before packaging (workflow step does this)."
    }
}

# ---- Run CPack into a raw subfolder, then rename ----------------------------
$rawDir = Join-Path $DistDir "cpack-raw"
if (Test-Path $rawDir) { Remove-Item $rawDir -Recurse -Force }
New-Item -ItemType Directory -Path $rawDir | Out-Null

foreach ($generator in @("INNOSETUP", "ZIP")) {
    Write-Host "Running cpack -G $generator ..."
    & cpack -G $generator -C Release --config $cpackConfig -B $rawDir
    if ($LASTEXITCODE -ne 0) { throw "cpack -G $generator failed with exit code $LASTEXITCODE." }
}

$rawInstaller = Get-ChildItem -Path $rawDir -Recurse -Filter "*.exe" |
    Sort-Object Length -Descending | Select-Object -First 1
$rawZip = Get-ChildItem -Path $rawDir -Recurse -Filter "*.zip" |
    Sort-Object Length -Descending | Select-Object -First 1
if (-not $rawInstaller) { throw "CPack INNOSETUP produced no .exe under $rawDir." }
if (-not $rawZip) { throw "CPack ZIP produced no .zip under $rawDir." }
Write-Host "CPack outputs: $($rawInstaller.Name) ($($rawInstaller.Length) bytes), $($rawZip.Name) ($($rawZip.Length) bytes)"

Copy-Item $rawInstaller.FullName (Join-Path $DistDir $InstallerName) -Force
Copy-Item $rawZip.FullName (Join-Path $DistDir $PortableName) -Force
Remove-Item $rawDir -Recurse -Force

# ---- Verify -----------------------------------------------------------------
foreach ($name in @($InstallerName, $PortableName)) {
    $path = Join-Path $DistDir $name
    if (-not (Test-Path $path)) { throw "Expected artifact missing: $path" }
    if ((Get-Item $path).Length -le 0) { throw "Artifact is empty: $path" }
}

# Portable ZIP must contain the application exe (not just data files).
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path (Join-Path $DistDir $PortableName)).Path)
try {
    $exeEntries = @($zip.Entries | Where-Object { $_.FullName -match "\.exe$" })
    Write-Host "Portable ZIP contains $($zip.Entries.Count) entries, $($exeEntries.Count) exe(s):"
    foreach ($e in $exeEntries) { Write-Host "  $($e.FullName)" }
    if ($exeEntries.Count -eq 0) { throw "Portable ZIP contains no .exe - packaging is broken." }
    $branded = @($exeEntries | Where-Object { $_.FullName -match "zrythm" })
    if ($branded.Count -gt 0) {
        Write-Host "::warning::Exe inside portable ZIP still carries the upstream name ($($branded[0].FullName)). Rebrand incomplete - do not distribute as Stena DAW until fixed."
    }
} finally {
    $zip.Dispose()
}

Write-Host "Artifacts:"
Write-Hashes
Write-Host "PACKAGE_OK"
