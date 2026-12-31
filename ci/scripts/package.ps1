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

# ROOT CAUSE (runs #9-#18): CPack DOES produce a real Inno installer at
# the rawDir ROOT (StenaDAW-<upstream>-win64.exe, build log run #18 line
# "package: .../cpack-raw/StenaDAW-2.0.0-alpha.10+...-win64.exe
# generated"), but this script searched RECURSIVELY for the largest .exe
# and picked the staged app binary instead
# (_CPack_Packages/win64/INNOSETUP/.../bin/StenaDAW.exe, 81,134,080
# bytes, Qt6 imports) over the compressed installer. Renamed to
# -Setup.exe it died instantly with 0xC0000135 (Qt DLLs not beside it)
# in every verify run. CPack puts finished packages at the -B root and
# staging under _CPack_Packages/ - select ROOT files only, never recurse.
$rootFiles = Get-ChildItem -Path $rawDir -File
Write-Host "CPack root outputs:"
foreach ($f in $rootFiles) { Write-Host "  $($f.Name) ($($f.Length) bytes)" }
$rawInstaller = $rootFiles | Where-Object { $_.Extension -eq ".exe" } |
    Sort-Object Length -Descending | Select-Object -First 1
$rawZip = $rootFiles | Where-Object { $_.Extension -eq ".zip" } |
    Sort-Object Length -Descending | Select-Object -First 1
if (-not $rawInstaller) { throw "CPack INNOSETUP produced no .exe at $rawDir root (staging under _CPack_Packages does not count)." }
if (-not $rawZip) { throw "CPack ZIP produced no .zip at $rawDir root." }
if ($rawInstaller.Name -in @("StenaDAW.exe", "zrythm.exe")) {
    throw "Selected installer '$($rawInstaller.Name)' is the app binary, not an installer - refusing to package."
}
Write-Host "CPack outputs: $($rawInstaller.Name) ($($rawInstaller.Length) bytes), $($rawZip.Name) ($($rawZip.Length) bytes)"

Copy-Item $rawInstaller.FullName (Join-Path $DistDir $InstallerName) -Force
Copy-Item $rawZip.FullName (Join-Path $DistDir $PortableName) -Force
Remove-Item $rawDir -Recurse -Force

function Get-PeImports {
    # Pure-PowerShell PE import reader (same approach as
    # verify-installer.ps1). Used to prove the Setup.exe is an Inno
    # loader, not the Qt application binary (runs #9-#18 root cause).
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $u16 = { param($o) [System.BitConverter]::ToUInt16($bytes, $o) }
    $u32 = { param($o) [System.BitConverter]::ToUInt32($bytes, $o) }
    if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
        return @()
    }
    $peOff = & $u32 0x3C
    $numSections = & $u16 ($peOff + 6)
    $optSize = & $u16 ($peOff + 20)
    $optOff = $peOff + 24
    $magic = & $u16 $optOff
    $dirBase = if ($magic -eq 0x20B) { $optOff + 112 } else { $optOff + 96 }
    $importRva = & $u32 ($dirBase + 8)
    $sections = @()
    $secOff = $optOff + $optSize
    for ($i = 0; $i -lt $numSections; $i++) {
        $s = $secOff + ($i * 40)
        $sections += @{
            VSize = & $u32 ($s + 8); VAddr = & $u32 ($s + 12)
            RawSize = & $u32 ($s + 16); RawPtr = & $u32 ($s + 20)
        }
    }
    $rvaToOff = {
        param($rva)
        foreach ($sec in $sections) {
            $span = [Math]::Max($sec.VSize, $sec.RawSize)
            if ($rva -ge $sec.VAddr -and $rva -lt ($sec.VAddr + $span)) {
                return $sec.RawPtr + ($rva - $sec.VAddr)
            }
        }
        return $rva
    }
    $imports = @()
    if ($importRva -ne 0) {
        $descOff = & $rvaToOff $importRva
        while ($true) {
            $nameRva = & $u32 ($descOff + 12)
            if ($nameRva -eq 0) { break }
            $nameOff = & $rvaToOff $nameRva
            $end = $nameOff
            while ($bytes[$end] -ne 0) { $end++ }
            $imports += [System.Text.Encoding]::ASCII.GetString(
                $bytes, $nameOff, $end - $nameOff)
            $descOff += 20
        }
    }
    return $imports
}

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
    # Installer must not BE the app: compare size + SHA-256 against
    # every exe in the portable payload (runs #9-#18 shipped the app
    # binary renamed as Setup.exe; verify died 0xC0000135 on Qt DLLs).
    $setupPath = Join-Path $DistDir $InstallerName
    $setupItem = Get-Item $setupPath
    $setupHash = (Get-FileHash -Path $setupPath -Algorithm SHA256).Hash
    foreach ($e in $exeEntries) {
        if ($e.Length -eq $setupItem.Length) {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("stenadaw-pkgcheck-" + $e.Name)
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $tmp, $true)
            try {
                $entryHash = (Get-FileHash -Path $tmp -Algorithm SHA256).Hash
            } finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
            if ($entryHash -eq $setupHash) {
                throw "Setup.exe is byte-identical to payload exe $($e.FullName) - that is the app, not an installer. Refusing to package."
            }
        }
    }
} finally {
    $zip.Dispose()
}

# Installer PE imports must be system-only: an Inno loader imports
# kernel32/user32/etc., never Qt. Any Qt6*/non-system import means we
# grabbed the application binary again - fail here, not in verify.
$setupPath = Join-Path $DistDir $InstallerName
$imports = @(Get-PeImports -Path $setupPath)
Write-Host "Installer PE imports ($($imports.Count)): $($imports -join ', ')"
if ($imports.Count -eq 0) { throw "Installer has no PE import table - not a valid Windows executable." }
$qtImports = @($imports | Where-Object { $_ -match "^Qt6" })
if ($qtImports.Count -gt 0) {
    throw "Installer imports Qt DLLs ($($qtImports -join ', ')) - this is the app binary, not an Inno installer. Refusing to package."
}
$nonSystem = @($imports | Where-Object {
    $_ -notmatch "^(api-ms-|ext-ms-)" -and
    $_ -notmatch "^(KERNEL32|USER32|GDI32|SHELL32|ADVAPI32|ole32|OLEAUT32|COMCTL32|WS2_32|WINMM|IMM32|dwmapi|dbghelp|PSAPI|VERSION|SHLWAPI|RPCRT4|SETUPAPI|CRYPT32|WININET|WINHTTP|URLMON|UxTheme|d3d11|dxgi|d2d1|DWrite|dcomp|CFGMGR32|MSVCP140.*|VCRUNTIME140.*|ucrtbase)\.dll$"
})
if ($nonSystem.Count -gt 0) {
    throw "Installer imports non-system DLLs ($($nonSystem -join ', ')) - expected an Inno loader with system imports only. Refusing to package."
}
# Inno signature: setup loaders carry the Inno Setup marker strings.
$setupBytes = [System.IO.File]::ReadAllBytes((Resolve-Path $setupPath).Path)
$setupText = [System.Text.Encoding]::ASCII.GetString($setupBytes)
if ($setupText -notmatch "Inno Setup") {
    throw "Installer contains no 'Inno Setup' signature - not an Inno installer. Refusing to package."
}
Write-Host "Installer identity OK: Inno signature present, system-only imports, not the app binary."

Write-Host "Artifacts:"
Write-Hashes
Write-Host "PACKAGE_OK"
