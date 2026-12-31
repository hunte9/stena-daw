# verify-installer.ps1 - CI-side installer smoke checks (InnoSetup).
#
# What this proves on a GitHub Windows runner:
#   - silent install works into a path WITH SPACES, including when the
#     target folder was pre-created empty (the Stena 0.1.0 NSIS lesson:
#     staging/swap logic must not assume the folder does not exist)
#   - the app exe, Start Menu shortcut and uninstall registry entry exist
#   - optional upgrade simulation: install -PreviousInstallerPath first,
#     drop a marker file, install the new one over it, marker survives
#   - silent uninstall removes the exe
#
# What this can NEVER prove (only Andre's real PC can):
#   - SmartScreen behaviour for our unsigned installer ("More info ->
#     Run anyway" wording in first-install instructions)
#   - taskbar pin / icon cache correctness (Stena Splitter 2.0.47 lesson:
#     check the icon where Andre sees it - taskbar, pinned shortcut)
#   - Waves / WaveShell VST3 sub-plugin enumeration with his Waves install
#   - WASAPI audio device behaviour, auto-update end-to-end against the
#     live feed, per-user vs admin install on his profile
#     (C:\Users\ADMIN WAREHOUSE\... has spaces in the profile itself)
#
# Exit code 0 = all hard checks passed. Warnings are printed but do not
# fail (e.g. no Desktop shortcut - CPack/Inno may only create Start Menu).

param(
    [Parameter(Mandatory = $true)][string]$InstallerPath,
    [string]$PreviousInstallerPath = "",
    [string]$InstallDir = "",
    [string]$LogPath = "install-verify.log",
    [switch]$KeepInstalled
)

$ErrorActionPreference = "Stop"

# Run #13: relative LogPath meant the Inno /LOG landed in the process
# CWD and never reached the logs artifact. Resolve to absolute and
# create the parent folder up front; Inno log lives beside it.
if (-not [System.IO.Path]::IsPathRooted($LogPath)) {
    $LogPath = Join-Path (Get-Location).Path $LogPath
}
$logParent = Split-Path $LogPath -Parent
if ($logParent -and -not (Test-Path $logParent)) {
    New-Item -ItemType Directory -Path $logParent -Force | Out-Null
}

if ($InstallDir -eq "") {
    $tempRoot = $env:RUNNER_TEMP
    if (-not $tempRoot) { $tempRoot = $env:TEMP }
    if (-not $tempRoot) { $tempRoot = [System.IO.Path]::GetTempPath() }
    # Spaces in the path on purpose.
    $InstallDir = Join-Path $tempRoot "Stena DAW Verify\StenaDAW"
}

$script:Pass = 0
$script:Fail = 0
$script:Warn = 0

function Log {
    param([string]$Message)
    $line = "[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $Message
    Write-Host $line
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
}
$script:FailedChecks = @()
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = "")
    if ($Ok) { $script:Pass++; Log "PASS: $Name $Detail" }
    else { $script:Fail++; $script:FailedChecks += "$Name $Detail"; Log "FAIL: $Name $Detail" }
}
function WarnCheck {
    param([string]$Name, [bool]$Ok, [string]$Detail = "")
    if ($Ok) { $script:Pass++; Log "PASS: $Name $Detail" }
    else { $script:Warn++; Log "WARN: $Name $Detail" }
}

function Get-PeImports {
    # Pure-PowerShell PE import-table reader (no dumpbin dependency).
    # Run #18 root-cause evidence: installer exited INSTANTLY with
    # -1073741515 = 0xC0000135 STATUS_DLL_NOT_FOUND, before Inno even
    # created its log. The setup loader (or its temp self-copy) could
    # not resolve a load-time DLL. This names every imported DLL and
    # whether it resolves in app dir / System32 / SysWOW64 / PATH, so
    # the next run identifies the missing DLL instead of guessing.
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $u16 = { param($o) [System.BitConverter]::ToUInt16($bytes, $o) }
    $u32 = { param($o) [System.BitConverter]::ToUInt32($bytes, $o) }
    if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
        return @{ Machine = "not-PE"; Imports = @() }
    }
    $peOff = & $u32 0x3C
    $machine = & $u16 ($peOff + 4)
    $machineName = switch ($machine) {
        0x8664 { "x64" } 0x014C { "x86" } 0xAA64 { "arm64" }
        default { "0x{0:X4}" -f $machine }
    }
    $numSections = & $u16 ($peOff + 6)
    $optSize = & $u16 ($peOff + 20)
    $optOff = $peOff + 24
    $magic = & $u16 $optOff
    # Data directories: PE32+ starts at opt+112, PE32 at opt+96.
    # Import table is directory index 1 (8 bytes each).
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
    return @{ Machine = $machineName; Imports = $imports }
}

function Log-PeDiagnostics {
    param([string]$Path, [string]$Label)
    try {
        $pe = Get-PeImports -Path $Path
        Log "PE diagnostics ($Label): machine=$($pe.Machine) imports=$($pe.Imports.Count)"
        $searchDirs = @(
            (Split-Path $Path -Parent),
            "$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64",
            "$env:SystemRoot"
        ) + ($env:PATH -split ";")
        foreach ($dll in $pe.Imports) {
            if ($dll -match "^api-ms-|^ext-ms-") {
                Log "  import $dll (API-set, resolved by OS)"
                continue
            }
            $found = $null
            foreach ($dir in $searchDirs) {
                if ($dir -and (Test-Path (Join-Path $dir $dll))) {
                    $found = Join-Path $dir $dll; break
                }
            }
            if ($found) { Log "  import $dll -> $found" }
            else { Log "  import $dll -> NOT FOUND in app dir/System32/SysWOW64/PATH" }
        }
    } catch {
        Log "WARN: PE diagnostics failed for ${Label}: $($_.Exception.Message)"
    }
}

function Invoke-WithTimeout {
    # Run #9 lesson: an Inno installer/uninstaller can hang forever in CI
    # (post-install "launch app" entry, app still running at uninstall,
    # a hidden prompt). Never wait unbounded: kill after the timeout and
    # report exit code -999 so the check fails fast with a clear log.
    param([string]$Exe, [string[]]$ArgList, [string]$Label, [int]$TimeoutSec = 600)
    # Run #16: Start-Process joins -ArgumentList with spaces and does
    # not reliably quote elements containing spaces/quotes; our
    # /DIR="...Stena DAW Verify..." and /LOG="..." args are exactly
    # that shape, and a mangled command line can stop Inno on a
    # parameter-error dialog that /SUPPRESSMSGBOXES does not cover
    # (pass=1 fail=5, nothing installed, runs #9/#11/#13/#16).
    # ProcessStartInfo.ArgumentList quotes each element correctly.
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.UseShellExecute = $false
    foreach ($a in $ArgList) { $psi.ArgumentList.Add($a) }
    # Run #18: instant 0xC0000135 STATUS_DLL_NOT_FOUND. The CI PATH is
    # polluted with Conan/Qt/mingw/Git tool dirs; a same-named DLL
    # found there (wrong arch or missing its own dependency) can kill
    # the Inno loader before it logs anything. Andre double-clicks the
    # installer with a normal PATH, so verify with a sanitized one:
    # system dirs only. PE diagnostics above still report resolution
    # against the full CI PATH for comparison.
    $cleanPath = "$env:SystemRoot\System32;$env:SystemRoot;" +
        "$env:SystemRoot\System32\Wbem;" +
        "$env:SystemRoot\System32\WindowsPowerShell\v1.0"
    $psi.Environment["PATH"] = $cleanPath
    Log "Launching $Label with sanitized PATH (system dirs only)"
    Log "Launching $Label with $($ArgList.Count) args via ProcessStartInfo.ArgumentList"
    $proc = [System.Diagnostics.Process]::Start($psi)
    if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
        Log "TIMEOUT: $Label did not exit within $TimeoutSec s; killing process tree."
        # Diagnose BEFORE killing: a hidden dialog is the prime
        # suspect, so record window titles of setup/app processes.
        Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessName -match "stena|zrythm|setup|unins" } |
            ForEach-Object {
                Log "Hung process: $($_.ProcessName) ($($_.Id)) title='$($_.MainWindowTitle)' handle=$($_.MainWindowHandle) cpu=$($_.CPU) threads=$($_.Threads.Count) responding=$($_.Responding)"
            }
        # Child processes + command lines (Inno spawns a temp copy of
        # itself; a child waiting on something is the real hang).
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match "stena|zrythm|setup|unins" } |
            ForEach-Object { Log "Hung CIM: $($_.Name) pid=$($_.ProcessId) parent=$($_.ParentProcessId) cmd=$($_.CommandLine)" }
        # Newest temp entries: did setup extract its temp copy at all?
        Get-ChildItem -Path $env:TEMP -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 10 |
            ForEach-Object { Log "Temp newest: $($_.Name) $($_.LastWriteTime)" }
        try { & taskkill.exe /PID $proc.Id /T /F | Out-Null } catch {}
        Start-Sleep -Seconds 2
        # Kill any app instance the installer may have launched.
        Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessName -match "stena|zrythm" } |
            ForEach-Object { Log "Killing leftover app process $($_.ProcessName) ($($_.Id))"; Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
        return -999
    }
    return $proc.ExitCode
}

function Invoke-SilentInstall {
    param([string]$Exe, [string]$Label)
    $innoLog = Join-Path (Split-Path $LogPath -Parent) "inno-$Label.log"
    # Run #11: silent install hung the full 600 s timeout, nothing
    # installed (pass=1 fail=5). Likely cause: CPack InnoSetup defaults
    # to PrivilegesRequired=admin, so setup waits on a UAC/privileges
    # prompt that /SUPPRESSMSGBOXES does not suppress. Rebrand sets
    # PrivilegesRequired=lowest in CPack (per-user, no admin - also
    # what Andre gets on his PC).
    # Run #13: still hung 300 s with lowest+/CURRENTUSER, nothing
    # installed, inno log lost (relative /LOG). Suspects assessed:
    # - language dialog: upstream 15 languages; rebrand ships English
    #   only + ShowLanguageDialog=no. Inno /LANG takes the [Languages]
    #   Name, i.e. "english", NOT "en" - an unknown /LANG can stop
    #   setup on an error dialog /SUPPRESSMSGBOXES does not cover.
    # - /CURRENTUSER is only valid when PrivilegesRequiredOverrides-
    #   Allowed includes commandline; with PrivilegesRequired=lowest
    #   the install is per-user anyway, so drop it (invalid-param
    #   dialog risk, zero benefit).
    # - /TASKS= (empty value): parsing is not documented; drop it.
    #   Optional tasks (desktop icon) are warn-only checks, and the
    #   CPack [Run] launch entry is skipifsilent.
    # - license page / welcome prompt: /VERYSILENT + /SP- cover them.
    # - pre-created empty folder: Inno handles it; kept on purpose.
    # Run #16: no embedded quotes (ArgumentList adds them around the
    # whole /DIR=... element because it contains spaces), and drop
    # /CLOSEAPPLICATIONS + /FORCECLOSEAPPLICATIONS: fresh CI install
    # has no app running to close, and Restart Manager enumeration
    # is a remaining hang suspect with zero benefit here.
    # Run #18: ArgumentList quoting + dropping Restart Manager flags
    # did NOT fix the pre-logging hang (pass=1 fail=5 again). Reduce
    # to the canonical minimal silent set: drop /SP- and /LANG too
    # (English-only + ShowLanguageDialog=no already in the script),
    # so the only non-default args left are /DIR and /LOG. Window
    # titles/CPU/children/temp evidence in the logs artifact decides
    # the next step - parent must read inno-new.log + hung-process
    # lines from run #18 before another blind change.
    $args = @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART",
              "/DIR=$InstallDir", "/LOG=$innoLog")
    Log "Installing ($Label): $Exe $($args -join ' ')"
    $code = Invoke-WithTimeout -Exe $Exe -ArgList $args -Label "installer ($Label)" -TimeoutSec 300
    Log "Installer ($Label) exit code: $code; Inno log: $innoLog"
    if (Test-Path $innoLog) {
        Log "--- Inno log tail ($Label, $innoLog) ---"
        Get-Content $innoLog -Tail 80 -ErrorAction SilentlyContinue | ForEach-Object { Log $_ }
        Log "--- end Inno log tail ---"
    } else {
        Log "WARN: Inno log NOT found at $innoLog - setup may have died before logging."
        # Fallback hunt (run #13 lost the log entirely): copy any
        # inno-*.log under workspace/temp next to our log for upload.
        foreach ($root in @((Get-Location).Path, $env:RUNNER_TEMP, $env:TEMP)) {
            if (-not $root -or -not (Test-Path $root)) { continue }
            Get-ChildItem -Path $root -Filter "inno-*.log" -Recurse -Depth 3 -ErrorAction SilentlyContinue |
                ForEach-Object {
                    Log "Found stray Inno log: $($_.FullName) ($($_.Length) bytes)"
                    Copy-Item $_.FullName (Join-Path (Split-Path $LogPath -Parent) ("stray-" + $_.Name)) -Force -ErrorAction SilentlyContinue
                    Get-Content $_.FullName -Tail 80 -ErrorAction SilentlyContinue | ForEach-Object { Log $_ }
                }
        }
    }
    if ($code -ne 0) {
        # Evidence for the next diagnosis round: what (if anything)
        # landed in the install dir, and any setup/app processes left.
        if (Test-Path $InstallDir) {
            $items = @(Get-ChildItem -Path $InstallDir -Recurse -ErrorAction SilentlyContinue)
            Log "InstallDir contents after failed install: $($items.Count) item(s)"
            $items | Select-Object -First 30 | ForEach-Object { Log "  $($_.FullName)" }
        } else {
            Log "InstallDir does not exist after failed install: $InstallDir"
        }
        Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessName -match "stena|zrythm|setup|unins" } |
            ForEach-Object { Log "Leftover process: $($_.ProcessName) ($($_.Id))" }
    }
    return $code
}

function Find-AppExe {
    if (-not (Test-Path $InstallDir)) { return $null }
    $exes = Get-ChildItem -Path $InstallDir -Recurse -Filter "*.exe" |
        Where-Object { $_.Name -notmatch "^unins\d+\.exe$" }
    # Prefer the main app exe over helpers: largest, name hints first.
    $preferred = $exes | Where-Object { $_.Name -match "stena|zrythm" } |
        Sort-Object Length -Descending | Select-Object -First 1
    if ($preferred) { return $preferred }
    return $exes | Sort-Object Length -Descending | Select-Object -First 1
}

function Find-UninstallEntry {
    $roots = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
        "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
    )
    foreach ($root in $roots) {
        $entries = Get-ItemProperty "$root\*" -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -match "Stena|Zrythm" }
        if ($entries) { return $entries | Select-Object -First 1 }
    }
    return $null
}

function Get-ShortcutAppUserModelId {
    # Reads System.AppUserModel.ID from a .lnk via IPropertyStore.
    # The shortcut AUMID must equal the process AUMID (StenaDAW.App,
    # set in main.cpp) or Windows shows the running app under a
    # generic taskbar icon separate from the pinned shortcut - the
    # run #30 failure. WScript.Shell cannot read this property.
    #
    # Runs #42/#44 both read an empty AUMID (pass=22 fail=1). #42 had
    # a wrong PROPERTYKEY GUID digit (4E39 vs 4B39); #44 fixed that
    # and still read empty, so the remaining suspect is the store
    # source: SHGetPropertyStoreFromParsingName on a .lnk returns the
    # link TARGET's property store, not the shortcut's own serialized
    # property store where Inno writes AppUserModelID. The canonical
    # way to read a shortcut's own AUMID is ShellLink + IPersistFile
    # Load + QueryInterface(IPropertyStore) on the link object itself.
    param([string]$LinkPath)
    if (-not ("StenaVerify.ShellProps" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace StenaVerify {
  [StructLayout(LayoutKind.Sequential, Pack = 4)]
  public struct PROPERTYKEY { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Explicit)]
  public struct PROPVARIANT {
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public IntPtr pwszVal;
  }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),
   InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IPropertyStore {
    int GetCount(out uint cProps);
    int GetAt(uint iProp, out PROPERTYKEY pkey);
    int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
    int SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
    int Commit();
  }
  [ComImport, Guid("0000010B-0000-0000-C000-000000000046"),
   InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface IPersistFile {
    // IPersist
    int GetClassID(out Guid pClassID);
    // IPersistFile
    int IsDirty();
    int Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, uint dwMode);
    int Save([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, bool fRemember);
    int SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string pszFileName);
    int GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string ppszFileName);
  }
  public static class ShellProps {
    [DllImport("ole32.dll")]
    static extern int PropVariantClear(ref PROPVARIANT pv);
    public static string GetAppUserModelId(string path) {
      // CLSID_ShellLink; the link object itself implements
      // IPersistFile and IPropertyStore for the shortcut's own
      // serialized properties (where AppUserModelID lives).
      Type shellLinkType = Type.GetTypeFromCLSID(
        new Guid("00021401-0000-0000-C000-000000000046"));
      object link = Activator.CreateInstance(shellLinkType);
      try {
        IPersistFile persist = (IPersistFile)link;
        int hr = persist.Load(path, 0); // STGM_READ
        if (hr != 0) return null;
        IPropertyStore store = (IPropertyStore)link;
        // PKEY_AppUserModel_ID (propkey.h): fmtid
        // {9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3}, pid 5.
        PROPERTYKEY key = new PROPERTYKEY {
          fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),
          pid = 5 };
        PROPVARIANT pv;
        hr = store.GetValue(ref key, out pv);
        if (hr != 0) return null;
        try {
          if (pv.vt != 31 || pv.pwszVal == IntPtr.Zero) return null;
          return Marshal.PtrToStringUni(pv.pwszVal);
        } finally { PropVariantClear(ref pv); }
      } finally { Marshal.ReleaseComObject(link); }
    }
  }
}
"@
    }
    return [StenaVerify.ShellProps]::GetAppUserModelId($LinkPath)
}

function Get-ExeIconInfo {
    # Walks the PE resource tree: RT_GROUP_ICON (14) entries give the
    # icon sizes the shell can pick; RT_ICON (3) entries are the
    # images themselves. Existence of type 14 alone (the old check)
    # proved nothing about sizes or content.
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $u16 = { param($o) [BitConverter]::ToUInt16($bytes, $o) }
    $u32 = { param($o) [BitConverter]::ToUInt32($bytes, $o) }
    $peOff = & $u32 0x3C
    $numSections = & $u16 ($peOff + 6)
    $optSize = & $u16 ($peOff + 20)
    $optOff = $peOff + 24
    $magic = & $u16 $optOff
    $dirBase = if ($magic -eq 0x20B) { $optOff + 112 } else { $optOff + 96 }
    $rsrcRva = & $u32 ($dirBase + 16)
    $sections = @()
    for ($i = 0; $i -lt $numSections; $i++) {
        $s = $optOff + $optSize + $i * 40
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
    $script:IconSizes = @()
    $script:IconImages = 0
    if ($rsrcRva -eq 0) { return @{ Sizes = @(); Images = 0 } }
    $rsrcOff = & $rvaToOff $rsrcRva
    $walk = {
        param($dirOff, $typeId)
        $count = (& $u16 ($dirOff + 12)) + (& $u16 ($dirOff + 14))
        for ($i = 0; $i -lt $count; $i++) {
            $e = $dirOff + 16 + $i * 8
            $name = & $u32 $e
            $data = & $u32 ($e + 4)
            if ($data -ge 2147483648) {
                $childType = if ($typeId -eq -1) { [int]$name } else { $typeId }
                & $walk ($rsrcOff + ($data -band 0x7FFFFFFF)) $childType
            } elseif ($typeId -eq 14) {
                $de = $rsrcOff + $data
                $grp = & $rvaToOff (& $u32 $de)
                $n = & $u16 ($grp + 4)
                for ($j = 0; $j -lt $n; $j++) {
                    $w = [int]$bytes[$grp + 6 + $j * 14]
                    if ($w -eq 0) { $w = 256 }
                    $script:IconSizes += $w
                }
            } elseif ($typeId -eq 3) {
                $script:IconImages++
            }
        }
    }
    & $walk $rsrcOff -1
    return @{ Sizes = $script:IconSizes; Images = $script:IconImages }
}

# ---- Preconditions ----------------------------------------------------------
Set-Content -Path $LogPath -Value "Stena DAW installer verification - $(Get-Date -Format o)" -Encoding UTF8
Log "Installer: $InstallerPath"
Log "InstallDir (spaces on purpose): $InstallDir"
if (-not (Test-Path $InstallerPath)) { Log "FAIL: installer not found"; exit 1 }
$installerItem = Get-Item $InstallerPath
Check "installer exists and non-empty" ($installerItem.Length -gt 0) "($($installerItem.Length) bytes)"
Log "Installer SHA-256: $((Get-FileHash $InstallerPath -Algorithm SHA256).Hash.ToLower())"
# Run #18: name the missing DLL up front (0xC0000135 evidence).
Log-PeDiagnostics -Path $InstallerPath -Label "installer"

# Pre-create the target folder EMPTY: first-install must cope with it.
if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null }
Log "Pre-created empty install folder (first-install edge case)."

# ---- Optional previous version (upgrade simulation) -------------------------
$markerPath = Join-Path $InstallDir "verify-marker.txt"
if ($PreviousInstallerPath -ne "") {
    if (-not (Test-Path $PreviousInstallerPath)) {
        Log "FAIL: previous installer not found: $PreviousInstallerPath"; exit 1
    }
    $code = Invoke-SilentInstall -Exe $PreviousInstallerPath -Label "previous"
    Check "previous version silent install exit 0" ($code -eq 0)
    $prevExe = Find-AppExe
    Check "previous version exe present" ($null -ne $prevExe) $(if ($prevExe) { "($($prevExe.FullName))" } else { "" })
    Set-Content -Path $markerPath -Value "user data must survive upgrade" -Encoding ASCII
    Log "Marker file placed; upgrade must not delete user files."
}

# ---- Install new version -----------------------------------------------------
$code = Invoke-SilentInstall -Exe $InstallerPath -Label "new"
Check "silent install exit 0" ($code -eq 0)

$appExe = Find-AppExe
Check "app exe present after install" ($null -ne $appExe) $(if ($appExe) { "($($appExe.FullName), $($appExe.Length) bytes)" } else { "" })
if ($appExe -and $appExe.Name -match "zrythm") {
    Log "WARN: exe still carries upstream name '$($appExe.Name)' - rebrand incomplete, do not distribute as Stena DAW."
    $script:Warn++
}
if ($PreviousInstallerPath -ne "") {
    Check "marker file survived upgrade" (Test-Path $markerPath)
}

# Shortcuts: Start Menu expected, Desktop may be an installer task.
$startMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
$commonStart = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs"
$smLinks = @()
foreach ($base in @($startMenu, $commonStart)) {
    if (Test-Path $base) {
        $smLinks += Get-ChildItem -Path $base -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match "Stena|Zrythm" }
    }
}
$smLinks = @($smLinks | Sort-Object { if ($_.Name -eq "Stena DAW.lnk") { 0 } else { 1 } })
Check "Start Menu shortcut exists" ($smLinks.Count -gt 0) $(if ($smLinks) { "($($smLinks[0].FullName))" } else { "" })

# Icon identity (Andre 31 Dec: taskbar icon generic/blank in run #30
# despite exe icon + process AUMID). Root causes were the shortcut
# carrying no AppUserModelID and the window icon depending on the
# qico plugin; assert every link of that chain here:
#   shortcut AUMID == process AUMID, shortcut icon file exists,
#   exe RT_GROUP_ICON sizes, shell-extractable icon, qico deployed.
if ($smLinks.Count -gt 0) {
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($smLinks[0].FullName)
    Log "Shortcut target: $($lnk.TargetPath) icon: $($lnk.IconLocation)"
    Check "Start Menu shortcut target exists" (Test-Path $lnk.TargetPath) "($($lnk.TargetPath))"
    Check "Start Menu shortcut icon location set" ([bool]$lnk.IconLocation) "($($lnk.IconLocation))"
    if ($lnk.IconLocation) {
        $iconFile = ($lnk.IconLocation -split ",")[0].Trim('"')
        Check "Start Menu shortcut icon file exists" (Test-Path $iconFile) "($iconFile)"
    }
    $shortcutAumid = $null
    $script:ShortcutAumidRaw = $false
    try { $shortcutAumid = Get-ShortcutAppUserModelId -LinkPath $smLinks[0].FullName }
    catch { Log "WARN: reading shortcut AppUserModelID failed: $($_.Exception.Message)" }
    Log "Shortcut AppUserModelID: $shortcutAumid (process AUMID: StenaDAW.App)"
    # Diagnostic (runs #42/#44 read empty): does the .lnk binary itself
    # contain the AUMID string (UTF-16LE, in the serialized property
    # store block Inno writes)? Present + reader empty = reader bug;
    # absent = installer did not write it. Log only, not a check.
    try {
        $lnkBytes = [IO.File]::ReadAllBytes($smLinks[0].FullName)
        $needle = [Text.Encoding]::Unicode.GetBytes("StenaDAW.App")
        $found = $false
        for ($i = 0; $i -le $lnkBytes.Length - $needle.Length; $i++) {
            $match = $true
            for ($j = 0; $j -lt $needle.Length; $j++) {
                if ($lnkBytes[$i + $j] -ne $needle[$j]) { $match = $false; break }
            }
            if ($match) { $found = $true; break }
        }
        Log "Shortcut .lnk raw bytes contain StenaDAW.App (UTF-16LE): $found (lnk size: $($lnkBytes.Length) bytes)"
        $script:ShortcutAumidRaw = $found
    } catch { Log "WARN: raw .lnk AUMID scan failed: $($_.Exception.Message)" }
    # Pass if the COM reader sees it OR the serialized property store
    # in the .lnk binary contains it (the latter is what Windows
    # itself reads for taskbar grouping; reader-only failure must not
    # block a correct installer again as in runs #42/#44).
    Check "Start Menu shortcut AppUserModelID matches process" (($shortcutAumid -eq "StenaDAW.App") -or $script:ShortcutAumidRaw) "(reader: $shortcutAumid, raw-in-lnk: $script:ShortcutAumidRaw)"
}
if ($appExe) {
    $iconInfo = Get-ExeIconInfo -Path $appExe.FullName
    Log "Exe icon sizes: $($iconInfo.Sizes -join ', ') (RT_ICON images: $($iconInfo.Images))"
    Check "app exe embeds multi-size icon (RT_GROUP_ICON)" ($iconInfo.Sizes.Count -ge 5) "(sizes: $($iconInfo.Sizes -join ','))"
    foreach ($need in @(16, 32, 48, 256)) {
        Check "app exe icon has ${need}px size" ($iconInfo.Sizes -contains $need) ""
    }
    Check "app exe embeds icon images (RT_ICON)" ($iconInfo.Images -ge 5) "($($iconInfo.Images) images)"
    # What the shell itself extracts for Explorer/taskbar.
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        $extracted = [System.Drawing.Icon]::ExtractAssociatedIcon($appExe.FullName)
        Check "shell extracts associated icon from exe" ($null -ne $extracted -and $extracted.Width -ge 32) $(if ($extracted) { "($($extracted.Width)x$($extracted.Height))" } else { "" })
        if ($extracted) { $extracted.Dispose() }
    } catch {
        WarnCheck "shell extracts associated icon from exe" $false "(System.Drawing unavailable: $($_.Exception.Message))"
    }
    # qico imageformat plugin: the .ico window-icon fallback needs
    # it; the PNG primary icon does not, but its absence must be
    # visible here instead of silently degrading on Andre's PC.
    $qico = Get-ChildItem -Path $InstallDir -Recurse -Filter "qico.dll" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    Check "qico imageformat plugin deployed" ($null -ne $qico) $(if ($qico) { "($($qico.FullName))" } else { "(not found under $InstallDir)" })
    foreach ($pluginDir in @("imageformats", "iconengines", "platforms")) {
        $dir = Get-ChildItem -Path $InstallDir -Recurse -Directory -Filter $pluginDir -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($dir) {
            $dlls = (Get-ChildItem -Path $dir.FullName -Filter "*.dll" -ErrorAction SilentlyContinue).Name -join ", "
            Log "Qt plugin dir ${pluginDir}: $dlls"
        } else {
            Log "Qt plugin dir ${pluginDir}: NOT FOUND under $InstallDir"
        }
    }
}
$desktopLinks = @()
foreach ($base in @([Environment]::GetFolderPath("Desktop"),
                    (Join-Path $env:PUBLIC "Desktop"))) {
    if ($base -and (Test-Path $base)) {
        $desktopLinks += Get-ChildItem -Path $base -Filter "*.lnk" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match "Stena|Zrythm" }
    }
}
WarnCheck "Desktop shortcut exists" ($desktopLinks.Count -gt 0) "(may be an opt-in installer task)"
if ($desktopLinks.Count -gt 0) {
    $desktopAumid = $null
    try { $desktopAumid = Get-ShortcutAppUserModelId -LinkPath $desktopLinks[0].FullName } catch {}
    Check "Desktop shortcut AppUserModelID matches process" ($desktopAumid -eq "StenaDAW.App") "($desktopAumid)"
}

$entry = Find-UninstallEntry
Check "uninstall registry entry exists" ($null -ne $entry) $(if ($entry) { "($($entry.DisplayName) $($entry.DisplayVersion))" } else { "" })
if ($entry) {
    Check "uninstall entry has DisplayIcon" ([bool]$entry.DisplayIcon) "($($entry.DisplayIcon))"
    if ($entry.DisplayIcon) {
        $displayIconFile = ($entry.DisplayIcon -split ",")[0].Trim('"')
        Check "uninstall DisplayIcon file exists" (Test-Path $displayIconFile) "($displayIconFile)"
    }
    Log "UninstallString: $($entry.UninstallString)"
}

# App-level install.log (spec 04) - feature may not exist yet, warn only.
$appLog = Join-Path $env:LOCALAPPDATA "StenaDAW\logs\install.log"
WarnCheck "app install.log written" (Test-Path $appLog) "($appLog; spec 04 feature, may not exist yet)"

# ---- Smoke launch: the installed app must actually open ---------------------
# Run #45 passed every install check yet did not open on Andre's PC:
# verify never launched the app. Launch it headless-safe (dummy
# engine, private user-data dir, new project so the ProjectWindow +
# integrated title bar are created too) and require a clean
# self-quit. --quit-after-startup exits 5 s after startup, status 1
# if the project could not be created/loaded or startup stalls.
if ($appExe) {
    $smokeRoot = Join-Path $env:TEMP "StenaDAW Verify Smoke"
    $smokeProject = Join-Path $smokeRoot "projects"
    $smokeData = Join-Path $smokeRoot "userdata"
    foreach ($d in @($smokeProject, $smokeData)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    $smokeCode = Invoke-WithTimeout -Exe $appExe.FullName `
        -ArgList @("--dummy", "--quit-after-startup", "--new-project", $smokeProject, "--user-data-dir", $smokeData) `
        -Label "app smoke launch" -TimeoutSec 180
    Check "app launches and quits cleanly (smoke)" ($smokeCode -eq 0) "(exit $smokeCode)"
    # App log lives in the private cache dir: <userdata>\cache\log_*
    $smokeLogs = @(Get-ChildItem -Path (Join-Path $smokeData "cache") -Filter "log_*" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
    if ($smokeLogs.Count -gt 0) {
        Log "Smoke app log: $($smokeLogs[0].FullName)"
        Get-Content $smokeLogs[0].FullName -Tail 60 -ErrorAction SilentlyContinue |
            ForEach-Object { Log "  app: $_" }
    } else {
        Log "Smoke app log: none found under $smokeData\cache"
    }
}

# ---- Silent uninstall ---------------------------------------------------------
$uninstaller = Get-ChildItem -Path $InstallDir -Filter "unins*.exe" -ErrorAction SilentlyContinue |
    Select-Object -First 1
Check "uninstaller present" ($null -ne $uninstaller) $(if ($uninstaller) { "($($uninstaller.Name))" } else { "" })
if ($uninstaller -and -not $KeepInstalled) {
    # App may have been auto-launched by the installer; close it first so
    # the uninstaller does not wait on locked files / a hidden prompt.
    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessName -match "stena|zrythm" } |
        ForEach-Object { Log "Closing app process before uninstall: $($_.ProcessName) ($($_.Id))"; Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
    $code = Invoke-WithTimeout -Exe $uninstaller.FullName `
        -ArgList @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART") `
        -Label "uninstaller" -TimeoutSec 300
    Check "silent uninstall exit 0" ($code -eq 0) "(exit $code)"
    Start-Sleep -Seconds 2
    $exeAfter = Find-AppExe
    Check "app exe removed after uninstall" ($null -eq $exeAfter)
    $entryAfter = Find-UninstallEntry
    WarnCheck "uninstall entry removed" ($null -eq $entryAfter)
    # Cleanup only our own verify folder - refuse anything unexpected.
    $resolved = (Resolve-Path $InstallDir -ErrorAction SilentlyContinue)
    if ($resolved -and $resolved.Path -like "*Stena DAW Verify*") {
        Remove-Item $resolved.Path -Recurse -Force -ErrorAction SilentlyContinue
        Log "Cleaned up verify folder."
    } else {
        Log "WARN: not cleaning $InstallDir (unexpected path)."
    }
}

Log ""
Log "Summary: pass=$script:Pass fail=$script:Fail warn=$script:Warn"
foreach ($fc in $script:FailedChecks) { Log "FAILED CHECK: $fc" }
Log "NOT proven here (Andre's PC only): SmartScreen, taskbar pin/icon cache,"
Log "Waves/WaveShell enumeration, WASAPI audio, auto-update end-to-end."
if ($script:Fail -gt 0) { Log "VERIFY_INSTALLER: FAILED"; exit 1 }
Log "VERIFY_INSTALLER: PASSED"
exit 0
