# audit-conan-recipes.ps1 - AUDIT GATE for the conan-center-index fork.
#
# WHY THIS EXISTS
#   The submodule ext/conan-center-index (branch zrythm_fixes) carries a
#   custom Qt recipe fork plus 14 other recipes. Conan recipes are arbitrary
#   Python that runs on the build machine at `conan install` time. Per
#   audit/AUDIT.md (2026-12-30) these recipes are the biggest unaudited
#   surface and MUST be audited before the first conan install.
#
# WHAT THIS DOES (static analysis only - it never executes recipe code)
#   1. Verifies the expected recipe set (qt + 14) exists in the index and
#      that tools/export_conan_recipes.py does not reference extra recipes.
#   2. Scans every .py file inside those recipe folders for red flags:
#      process execution, dynamic code, network access outside Conan's own
#      download helpers, encoded blobs, credential environment access,
#      writes outside build/package folders, curl/wget-style fetchers.
#   3. Lists every URL the recipes reference (source downloads should be
#      the only network traffic; unknown hosts warn loudly).
#
# EXIT CODES
#   0 = pass (warnings allowed, read them)
#   1 = hard red flags found that are not allowlisted -> build must stop
#   2 = structural problem (missing recipe, missing index, bad allowlist)
#
# ALLOWLIST (ci/scripts/audit-allowlist.txt)
#   A finding is downgraded to ALLOWED only by an explicit, justified entry:
#       recipe | rule-id | path-substring | snippet-substring | justification
#   snippet-substring may be * to match any snippet in that file.
#   Entries without a justification are ignored (and reported).
#   Workflow for a human reviewer: read the flagged code, decide it is
#   benign, add an entry saying WHY, commit. Never allowlist blindly.
#
# This gate is conservative by design: the first real run will probably
# fail on legitimate recipe code (e.g. subprocess used to probe a tool).
# That is the point - a human reads those lines once, allowlists with
# justification, and every later change to those lines re-triggers review
# only if the snippet text changes.

param(
    [string]$IndexPath = "ext/conan-center-index",
    [string]$ExportScript = "tools/export_conan_recipes.py",
    [string]$AllowlistPath = "ci/scripts/audit-allowlist.txt",
    [string]$ReportPath = "audit-report.txt"
)

$ErrorActionPreference = "Stop"

# Expected set from AUDIT.md: qt 6.12.1 + 14 others exported by
# tools/export_conan_recipes.py. If upstream adds a recipe, this list must
# be updated deliberately after auditing the new recipe - that friction is
# intentional.
$ExpectedRecipes = @(
    "qt", "mpg123", "libjpeg-turbo", "wayland", "xkbcommon", "zix", "lv2",
    "serd", "sord", "sratom", "lilv", "scnlib", "json-schema-validator",
    "nlohmann_json", "wavpack"
)

# Hosts that are normal source-download origins for these recipes.
# Anything else only warns (recipes legitimately fetch from many places),
# but the full URL list is printed so a human can eyeball it.
$KnownHosts = @(
    "github.com", "raw.githubusercontent.com", "objects.githubusercontent.com",
    "download.qt.io", "code.qt.io", "www.mpg123.de", "sourceforge.net",
    "downloads.sourceforge.net", "gitlab.freedesktop.org", "wayland.freedesktop.org",
    "drobilla.net", "lv2plug.in", "www.ijg.org", "libjpeg-turbo.org",
    "www.wavpack.com", "json-schema.org", "www.boost.org"
)

# Rule table: Id, Severity (HARD = fail unless allowlisted, WARN = loud
# warning), Regex, Explanation. Regexes are matched per line, case-insensitive.
$Rules = @(
    @{ Id = "exec-subprocess"; Severity = "HARD"
       Pattern = "\bsubprocess\b|\bos\.system\s*\(|\bos\.popen\s*\(|\bPopen\s*\("
       Why = "spawns arbitrary processes; legitimate recipes should use self.run() with fixed argv" }
    @{ Id = "exec-dynamic"; Severity = "HARD"
       Pattern = "\beval\s*\(|\bexec\s*\(|__import__\s*\(|importlib\.import_module"
       Why = "dynamic code execution / dynamic import hides what actually runs" }
    @{ Id = "exec-shell-fetch"; Severity = "HARD"
       Pattern = "\bcurl\b|\bwget\b|Invoke-WebRequest|Invoke-Expression|\biex\b|certutil|bitsadmin|Start-BitsTransfer"
       Why = "shell-level downloaders bypass Conan source verification (checksums)" }
    @{ Id = "net-raw"; Severity = "HARD"
       Pattern = "\bsocket\b|urllib|http\.client|ftplib|telnetlib|smtplib|\brequests\s*\."
       Why = "raw network access outside conan.tools download helpers" }
    @{ Id = "blob-encoded"; Severity = "HARD"
       Pattern = "base64\.b64decode|base64\.urlsafe_b64decode|codecs\.decode|bytes\.fromhex|marshal\.loads|pickle\.loads"
       Why = "decoded/serialized blobs hide payloads from review" }
    @{ Id = "blob-longstring"; Severity = "HARD"
       Pattern = "[A-Za-z0-9+/]{300,}={0,2}"
       Why = "very long base64-looking literal (possible embedded payload)" }
    @{ Id = "cred-env"; Severity = "HARD"
       Pattern = "environ[^\n]{0,60}(TOKEN|SECRET|PASSWORD|PASSWD|AWS_|GITHUB|API_?KEY|CREDENTIAL|PRIVATE)"
       Why = "reads credential-looking environment variables; build env must hold no credentials" }
    @{ Id = "cred-registry"; Severity = "HARD"
       Pattern = "\bwinreg\b|ctypes\.windll|SetEnvironmentVariable"
       Why = "touches Windows registry / native APIs directly" }
    @{ Id = "write-outside"; Severity = "HARD"
       Pattern = "expanduser|Path\.home\s*\(|['""]C:\\\\(Windows|Users)|['""]/(etc|usr|home)/"
       Why = "references paths outside the build/package folders" }
    @{ Id = "env-access"; Severity = "WARN"
       Pattern = "os\.environ|os\.getenv|environ\.get"
       Why = "reads environment variables (check what and why)" }
    # NOTE: double backtick in the pattern below is a literal backtick in a
    # PowerShell double-quoted string; a single one escapes the closing
    # paren and made this rule match every self.run() call (fixed 2026-12-30).
    @{ Id = "run-shell-meta"; Severity = "WARN"
       Pattern = "self\.run\s*\([^)]*(\|\||&&|;|\$\(|``)"
       Why = "self.run() with shell metacharacters - verify the full command" }
    @{ Id = "yaml-unsafe"; Severity = "WARN"
       Pattern = "yaml\.load\s*\((?![^)]*SafeLoader)"
       Why = "yaml.load without SafeLoader can construct arbitrary objects" }
    @{ Id = "compile-builtin"; Severity = "WARN"
       Pattern = "(?<![\w.])compile\s*\("
       Why = "compile() builtin - check it is not building code from data" }
)

$script:Findings = @()   # each: Recipe, Rule, Severity, File, Line, Snippet, Why, Allowed, Justification
$script:Urls = @()
$script:StructuralErrors = @()
$script:Warnings = @()

function Add-Finding {
    param($Recipe, $Rule, $File, $Line, $Snippet)
    $script:Findings += [pscustomobject]@{
        Recipe = $Recipe; Rule = $Rule.Id; Severity = $Rule.Severity
        File = $File; Line = $Line; Snippet = $Snippet.Trim()
        Why = $Rule.Why; Allowed = $false; Justification = ""
    }
}

# ---- Load allowlist -------------------------------------------------------
$Allowlist = @()
if (Test-Path $AllowlistPath) {
    $lineNo = 0
    foreach ($raw in Get-Content $AllowlistPath) {
        $lineNo++
        $line = $raw.Trim()
        if ($line -eq "" -or $line.StartsWith("#")) { continue }
        $parts = $line -split "\|", 5
        if ($parts.Count -lt 5) {
            $script:StructuralErrors += "Allowlist line $lineNo malformed (need 5 pipe-separated fields): $line"
            continue
        }
        $entry = [pscustomobject]@{
            Recipe = $parts[0].Trim(); Rule = $parts[1].Trim()
            PathPart = $parts[2].Trim(); SnippetPart = $parts[3].Trim()
            Justification = $parts[4].Trim()
        }
        if ($entry.Justification -eq "") {
            $script:Warnings += "Allowlist line $lineNo has no justification and was IGNORED: $line"
            continue
        }
        $Allowlist += $entry
    }
} else {
    $script:Warnings += "No allowlist found at $AllowlistPath (fine for a first run; every hard finding will fail the gate)."
}

# ---- Structural checks ----------------------------------------------------
if (-not (Test-Path $IndexPath)) {
    Write-Host "AUDIT GATE: index not found at $IndexPath - was the submodule checked out?"
    exit 2
}
$RecipesRoot = Join-Path $IndexPath "recipes"
if (-not (Test-Path $RecipesRoot)) {
    Write-Host "AUDIT GATE: $RecipesRoot not found - unexpected index layout."
    exit 2
}

foreach ($recipe in $ExpectedRecipes) {
    $dir = Join-Path $RecipesRoot $recipe
    if (-not (Test-Path $dir)) {
        $script:StructuralErrors += "Expected recipe folder missing: $dir"
        continue
    }
    $conanfiles = Get-ChildItem -Path $dir -Recurse -Filter "conanfile.py" -ErrorAction SilentlyContinue
    if (-not $conanfiles) {
        $script:StructuralErrors += "Recipe '$recipe' has no conanfile.py under $dir"
    }
}

# Cross-check the export script: it must not pull in recipes we have not
# audited, and every expected recipe should be mentioned in it.
if (Test-Path $ExportScript) {
    $exportText = Get-Content $ExportScript -Raw
    $referenced = [regex]::Matches($exportText, "recipes[/\\]([A-Za-z0-9_.\-]+)") |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    foreach ($ref in $referenced) {
        if ($ExpectedRecipes -notcontains $ref) {
            $script:StructuralErrors += "Export script references unaudited recipe '$ref'. Audit it, then add it to ExpectedRecipes in this script."
        }
    }
    foreach ($recipe in $ExpectedRecipes) {
        if ($exportText -notmatch [regex]::Escape($recipe)) {
            $script:Warnings += "Expected recipe '$recipe' is not mentioned in $ExportScript - export list may have changed; verify manually."
        }
    }
} else {
    $script:Warnings += "Export script not found at $ExportScript - cannot cross-check recipe list."
}

# ---- Scan recipe python files ---------------------------------------------
$filesScanned = 0
foreach ($recipe in $ExpectedRecipes) {
    $dir = Join-Path $RecipesRoot $recipe
    if (-not (Test-Path $dir)) { continue }
    $pyFiles = Get-ChildItem -Path $dir -Recurse -Filter "*.py" -ErrorAction SilentlyContinue
    foreach ($file in $pyFiles) {
        $filesScanned++
        # Normalise to forward slashes so allowlist path-substrings match
        # the same way on Windows and Linux.
        $rel = $file.FullName.Substring((Get-Location).Path.Length).TrimStart("\", "/") -replace "\\", "/"
        $lines = Get-Content $file.FullName
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $text = $lines[$i]
            # Skip pure comment lines for code rules (URLs still collected).
            $isComment = $text.TrimStart().StartsWith("#")
            if (-not $isComment) {
                foreach ($rule in $Rules) {
                    if ($text -match $rule.Pattern) {
                        Add-Finding -Recipe $recipe -Rule $rule -File $rel -Line ($i + 1) -Snippet $text
                    }
                }
            }
            foreach ($m in [regex]::Matches($text, "https?://[^\s'""\)\]]+")) {
                $script:Urls += [pscustomobject]@{ Recipe = $recipe; Url = $m.Value; File = $rel; Line = $i + 1 }
            }
        }
    }
}

# ---- Apply allowlist -------------------------------------------------------
foreach ($finding in $script:Findings) {
    foreach ($entry in $Allowlist) {
        if ($entry.Recipe -ne $finding.Recipe) { continue }
        if ($entry.Rule -ne $finding.Rule) { continue }
        # Literal substring match (not -like): snippets contain [ ] etc.
        # that are wildcard syntax and would break or over-match.
        if ($finding.File.IndexOf($entry.PathPart, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        if ($entry.SnippetPart -ne "*" -and
            $finding.Snippet.IndexOf($entry.SnippetPart, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        $finding.Allowed = $true
        $finding.Justification = $entry.Justification
        break
    }
}

# ---- Report ----------------------------------------------------------------
$report = New-Object System.Collections.Generic.List[string]
function Out-Line { param([string]$Text) $report.Add($Text); Write-Host $Text }

Out-Line "================ CONAN RECIPE AUDIT GATE ================"
Out-Line "Index:        $IndexPath"
Out-Line "Recipes:      $($ExpectedRecipes.Count) expected ($($ExpectedRecipes -join ', '))"
Out-Line "Files scanned: $filesScanned python files"
Out-Line ""

if ($script:StructuralErrors.Count -gt 0) {
    Out-Line "--- STRUCTURAL ERRORS ($($script:StructuralErrors.Count)) ---"
    foreach ($e in $script:StructuralErrors) { Out-Line "  [ERROR] $e" }
    Out-Line ""
}
if ($script:Warnings.Count -gt 0) {
    Out-Line "--- WARNINGS ($($script:Warnings.Count)) ---"
    foreach ($w in $script:Warnings) { Out-Line "  [WARN] $w" }
    Out-Line ""
}

$hard = @($script:Findings | Where-Object { $_.Severity -eq "HARD" -and -not $_.Allowed })
$allowed = @($script:Findings | Where-Object { $_.Allowed })
$warn = @($script:Findings | Where-Object { $_.Severity -eq "WARN" -and -not $_.Allowed })

Out-Line "--- HARD RED FLAGS, NOT ALLOWLISTED ($($hard.Count)) ---"
foreach ($f in $hard) {
    Out-Line "  [HARD] $($f.Recipe) rule=$($f.Rule) $($f.File):$($f.Line)"
    Out-Line "         $($f.Snippet)"
    Out-Line "         why: $($f.Why)"
}
Out-Line ""
Out-Line "--- WARNING FINDINGS ($($warn.Count)) ---"
foreach ($f in $warn) {
    Out-Line "  [WARN] $($f.Recipe) rule=$($f.Rule) $($f.File):$($f.Line)"
    Out-Line "         $($f.Snippet)"
}
Out-Line ""
Out-Line "--- ALLOWLISTED FINDINGS ($($allowed.Count)) ---"
foreach ($f in $allowed) {
    Out-Line "  [ALLOWED] $($f.Recipe) rule=$($f.Rule) $($f.File):$($f.Line)"
    Out-Line "         $($f.Snippet)"
    Out-Line "         justification: $($f.Justification)"
}
Out-Line ""
Out-Line "--- URLS REFERENCED BY RECIPES ($($script:Urls.Count)) ---"
foreach ($u in ($script:Urls | Sort-Object Url -Unique)) {
    $hostName = ""
    try { $hostName = ([uri]$u.Url).Host } catch { $hostName = "?" }
    $tag = if ($KnownHosts -contains $hostName) { "known-host" } else { "UNKNOWN-HOST - verify" }
    Out-Line "  [$tag] $($u.Recipe): $($u.Url)  ($($u.File):$($u.Line))"
}
Out-Line ""
Out-Line "Summary: structural=$($script:StructuralErrors.Count) hard=$($hard.Count) warn=$($warn.Count) allowed=$($allowed.Count)"

Set-Content -Path $ReportPath -Value $report -Encoding UTF8
Write-Host "Audit report written to $ReportPath"

if ($script:StructuralErrors.Count -gt 0) {
    Write-Host "AUDIT GATE: FAILED (structural). Fix the index/export list before building."
    exit 2
}
if ($hard.Count -gt 0) {
    Write-Host "AUDIT GATE: FAILED ($($hard.Count) hard red flags). A human must read each flagged line;"
    Write-Host "if benign, add a justified entry to $AllowlistPath and re-run. Do NOT bypass this gate."
    exit 1
}
Write-Host "AUDIT GATE: PASSED (warnings above still deserve a read)."
exit 0
