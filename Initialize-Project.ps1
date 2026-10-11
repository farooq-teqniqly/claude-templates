<#
.SYNOPSIS
    Bootstraps a new (or existing) repo with the claude-templates .NET baseline.

.DESCRIPTION
    Copies the starter files (build props, hooks, .editorconfig, .claude skills and
    commands) and the baseline CLAUDE conventions into a target repo, replacing the
    {{PROJECT_NAME}} placeholder. Existing files in the target are never overwritten;
    they are reported and skipped. Optionally composes the DDD and PM modules.

.PARAMETER TargetDir
    Root of the repo to bootstrap. Must exist.

.PARAMETER ProjectName
    Solution/project prefix used to replace {{PROJECT_NAME}} (e.g. "Trakmark"). Must be a
    valid .NET assembly/namespace prefix: letters, digits, underscores and dots, starting
    with a letter or underscore.

.PARAMETER IncludeDdd
    Also copy CLAUDE-domain-driven-design.md and import it from CLAUDE.md.

.PARAMETER IncludePm
    Also copy CLAUDE-product-manager.md and import it from CLAUDE.md. Use this only when
    PM review behavior should be always on.

.PARAMETER IncludeBlazorUi
    Also copy CLAUDE-blazor-ui.md and import it from CLAUDE.md. Implies -IncludeDdd: the
    module cross-references it for the outcome types editable-row actions call into. Also
    ensures the target's Directory.Packages.props pins bunit and the Blazor component
    packages (added if missing, even when the file already existed).

.EXAMPLE
    .\Initialize-Project.ps1 -TargetDir C:\src\other\my-new-app -ProjectName MyNewApp -IncludeDdd
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $TargetDir,

    # The name becomes the assembly and namespace prefix (<Name>.Domain), the .slnx
    # filename, and part of the SonarCloud project key, so it must be a valid .NET
    # identifier path. Rejecting it here beats letting a typo, a space or a '$'
    # propagate silently into every generated file and surface at first build.
    [Parameter(Mandatory = $true)]
    [ValidateScript({
        if ($_ -match '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$') {
            $true
        } else {
            throw "ProjectName '$_' is not a valid .NET assembly/namespace prefix. Use letters, digits, underscores and dots, starting with a letter or underscore (e.g. 'Trakmark' or 'Contoso.Billing')."
        }
    })]
    [string] $ProjectName,
    [switch] $IncludeDdd,
    [switch] $IncludePm,
    [switch] $IncludeBlazorUi
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($IncludeBlazorUi) {
    $IncludeDdd = $true
}

if (-not (Test-Path $TargetDir -PathType Container)) {
    Write-Error "Target directory not found: $TargetDir"
    exit 1
}
$TargetDir = (Resolve-Path $TargetDir).Path
$templateRoot = $PSScriptRoot
$starter = Join-Path $templateRoot "starter"

$copied = @()
$skipped = @()

function Copy-IfAbsent {
    param([string] $Source, [string] $Destination)
    if (Test-Path $Destination) {
        $script:skipped += $Destination
        return
    }
    $destDirName = Split-Path $Destination -Parent
    if (-not (Test-Path $destDirName)) {
        New-Item -ItemType Directory -Path $destDirName -Force | Out-Null
    }

    # Starter files may carry the {{PROJECT_NAME}} token (CI workflows reference
    # "<name>.slnx"). Substitute it in place; files without the token are copied
    # byte-for-byte so hook scripts keep their LF endings untouched.
    $content = Get-Content $Source -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    if ($content -and $content.Contains("{{PROJECT_NAME}}")) {
        # String.Replace, not -replace: the latter treats the replacement as a regex
        # substitution string, so a name containing $1, $& or ${x} would be rewritten.
        $content = $content.Replace("{{PROJECT_NAME}}", $ProjectName)
        [System.IO.File]::WriteAllText($Destination, $content, (New-Object System.Text.UTF8Encoding($false)))
    } else {
        Copy-Item $Source $Destination
    }
    $script:copied += $Destination
}

# Opt-in modules need extra package pins. Directory.Packages.props is copied verbatim and
# never overwritten, so conditional entries are inserted into the target's copy instead:
# idempotent, and it also works when the file pre-existed. Reuse this for other flags.
function Add-PackageVersion {
    param([string] $PackageId, [string] $Version)
    $propsPath = Join-Path $TargetDir "Directory.Packages.props"
    if (-not (Test-Path $propsPath)) {
        $script:skipped += "$propsPath (add <PackageVersion Include=`"$PackageId`" Version=`"$Version`" /> manually)"
        return
    }
    $bytes = [System.IO.File]::ReadAllBytes($propsPath)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $text = [System.IO.File]::ReadAllText($propsPath)
    # Ignore commented-out entries; tolerate any attribute order, quote style and line wrapping.
    $live = [regex]::Replace($text, "<!--.*?-->", "", [System.Text.RegularExpressions.RegexOptions]::Singleline)
    $idPattern = "<PackageVersion\b[^>]*\b(?:Include|Update)\s*=\s*[`"']$([regex]::Escape($PackageId))[`"']"
    if ($live -match $idPattern) {
        return
    }
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $closeIndex = $text.LastIndexOf("</ItemGroup>")
    $lineStart = if ($closeIndex -ge 0) { $text.LastIndexOf("`n", $closeIndex) + 1 } else { -1 }
    # Insert only when the closing tag sits on its own line; a one-line <ItemGroup></ItemGroup>
    # (or no group at all) is left for a human rather than risking invalid XML.
    if ($closeIndex -lt 0 -or $text.Substring($lineStart, $closeIndex - $lineStart).Trim().Length -gt 0) {
        $script:skipped += "$propsPath (no insertable <ItemGroup>; add <PackageVersion Include=`"$PackageId`" Version=`"$Version`" /> manually)"
        return
    }
    $indent = $text.Substring($lineStart, $closeIndex - $lineStart) + "    "
    $single = "$indent<PackageVersion Include=`"$PackageId`" Version=`"$Version`" />"
    # CSharpier wraps XML elements wider than 100 columns; emit the wrapped form so a
    # freshly bootstrapped repo passes `csharpier check` without a reformat.
    $entry = if ($single.Length -le 100) {
        $single
    } else {
        @("$indent<PackageVersion", "$indent    Include=`"$PackageId`"", "$indent    Version=`"$Version`"", "$indent/>") -join $eol
    }
    $text = $text.Insert($lineStart, $entry + $eol)
    [System.IO.File]::WriteAllText($propsPath, $text, (New-Object System.Text.UTF8Encoding($hasBom)))
    $script:copied += "$propsPath (added $PackageId $Version)"
}

# 1. Starter files (build props, hooks, editorconfig, .claude payload).
Get-ChildItem -Path $starter -Recurse -File -Force | ForEach-Object {
    $relative = $_.FullName.Substring($starter.Length).TrimStart("\")
    Copy-IfAbsent -Source $_.FullName -Destination (Join-Path $TargetDir $relative)
}

# 2. Baseline conventions, with placeholder replacement.
$baselineDest = Join-Path $TargetDir "CLAUDE-baseline.md"
if (Test-Path $baselineDest) {
    $skipped += $baselineDest
} else {
    $baseline = Get-Content (Join-Path $templateRoot "CLAUDE-baseline-dotnet.md") -Raw
    $baseline = $baseline.Replace("{{PROJECT_NAME}}", $ProjectName)
    [System.IO.File]::WriteAllText($baselineDest, $baseline, (New-Object System.Text.UTF8Encoding($false)))
    $copied += $baselineDest
}

# 3. Optional modules.
if ($IncludeDdd) {
    Copy-IfAbsent -Source (Join-Path $templateRoot "CLAUDE-domain-driven-design.md") -Destination (Join-Path $TargetDir "CLAUDE-domain-driven-design.md")
}
if ($IncludePm) {
    Copy-IfAbsent -Source (Join-Path $templateRoot "CLAUDE-product-manager.md") -Destination (Join-Path $TargetDir "CLAUDE-product-manager.md")
}
if ($IncludeBlazorUi) {
    Copy-IfAbsent -Source (Join-Path $templateRoot "CLAUDE-blazor-ui.md") -Destination (Join-Path $TargetDir "CLAUDE-blazor-ui.md")
    $blazorPackages = [ordered]@{
        "bunit" = "2.9.0"
        "Microsoft.AspNetCore.Components.Web" = "10.0.10"
        "Microsoft.AspNetCore.Components.WebAssembly" = "10.0.10"
        "Microsoft.AspNetCore.Components.WebAssembly.DevServer" = "10.0.10"
    }
    foreach ($id in $blazorPackages.Keys) {
        Add-PackageVersion -PackageId $id -Version $blazorPackages[$id]
    }
}

# 4. CLAUDE.md that imports the baseline (and modules), plus a project section stub.
$claudeMd = Join-Path $TargetDir "CLAUDE.md"
if (Test-Path $claudeMd) {
    $skipped += "$claudeMd (add '@CLAUDE-baseline.md' import manually)"
} else {
    $lines = @(
        "# $ProjectName conventions",
        "",
        "Baseline conventions (imported below) come from farooq-teqniqly/claude-templates;",
        "update the template first, then re-sync the copy.",
        "",
        "@CLAUDE-baseline.md"
    )
    if ($IncludeDdd) { $lines += "@CLAUDE-domain-driven-design.md" }
    if ($IncludePm) { $lines += "@CLAUDE-product-manager.md" }
    if ($IncludeBlazorUi) { $lines += "@CLAUDE-blazor-ui.md" }
    $lines += @(
        "",
        "## What this is",
        "",
        "TODO: one paragraph on what $ProjectName is.",
        "",
        "## Project-specific rules",
        "",
        "TODO: rules that apply only to this repo. Do not duplicate baseline content here."
    )
    [System.IO.File]::WriteAllText($claudeMd, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    $copied += $claudeMd
}

# 5. Activate the versioned hooks when the target is a git repo.
if (Test-Path (Join-Path $TargetDir ".git")) {
    & git -C $TargetDir config core.hooksPath .githooks
    Write-Host "git core.hooksPath set to .githooks"
}

Write-Host ""
Write-Host "Copied $($copied.Count) file(s):" -ForegroundColor Green
$copied | ForEach-Object { Write-Host "  + $_" }
if ($skipped.Count -gt 0) {
    Write-Host "Skipped $($skipped.Count) existing file(s):" -ForegroundColor Yellow
    $skipped | ForEach-Object { Write-Host "  = $_" }
}
Write-Host ""
Write-Host "Next: fill in the TODO sections in CLAUDE.md, then run 'dotnet tool restore'."
