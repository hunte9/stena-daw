# common.ps1 - shared helpers for Stena DAW CI scripts.
# Dot-source from workflow steps:  . ./ci/scripts/common.ps1
# ASCII only on purpose: safe under both pwsh 7 and Windows PowerShell 5.1.

$ErrorActionPreference = "Stop"

# Single build log at the repo root; workflow uploads it as an artifact.
if ($env:GITHUB_WORKSPACE) {
    $script:BuildLog = Join-Path $env:GITHUB_WORKSPACE "build-log.txt"
} else {
    $script:BuildLog = Join-Path (Get-Location).Path "build-log.txt"
}

function Write-LogLine {
    param([Parameter(Mandatory = $true)][string]$Message)
    $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Write-Host $line
    Add-Content -Path $script:BuildLog -Value $line -Encoding UTF8
}

# Run a command (usually a native exe), stream its stdout+stderr to the
# console AND append it to build-log.txt, then fail loudly on non-zero exit.
#
# Why not plain `cmd 2>&1 | Tee-Object` in every step? In PowerShell,
# redirecting a native command's stderr wraps each line in an ErrorRecord,
# and with $ErrorActionPreference=Stop the first stderr line (e.g. a CMake
# warning) aborts the step even when the command succeeds. So inside this
# function we relax the preference, stringify every line, and judge success
# purely by $LASTEXITCODE - the only reliable signal from native tools.
function Invoke-Logged {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Command
    )
    Write-LogLine "=== STEP: $Name ==="
    $prevPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $global:LASTEXITCODE = 0
    try {
        # 2>&1 stderr, 6>&1 Write-Host (information stream): both teed.
        & $Command 2>&1 6>&1 | ForEach-Object { "$_" } |
            Tee-Object -FilePath $script:BuildLog -Append
    } finally {
        $ErrorActionPreference = $prevPreference
    }
    if ($LASTEXITCODE -ne 0) {
        Write-LogLine "=== FAILED: $Name (exit code $LASTEXITCODE) ==="
        throw "Step '$Name' failed with exit code $LASTEXITCODE. See build-log.txt."
    }
    Write-LogLine "=== OK: $Name ==="
}
