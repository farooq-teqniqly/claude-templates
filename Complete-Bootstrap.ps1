<#
.SYNOPSIS
    Checks the tools a bootstrapped repo needs, then sets up its triage labels and skills plugin.

.DESCRIPTION
    Companion to Initialize-Project.ps1. Before bootstrapping, run it with -CheckOnly: it writes
    nothing and lists everything that is missing. After bootstrapping, run it without:
      - creates the triage labels that the skills use and the GitHub repo lacks;
      - installs the mattpocock-skills plugin for the repo, from the marketplace pinned in this
        template's starter/.claude/settings.json, unless it is already installed.
    It is safe to run again. The same checks run first, and nothing is written if one fails.

.PARAMETER TargetDir
    Root of the repo. Must be a clone with a GitHub remote, on which you are an administrator.

.PARAMETER Stack
    "dotnet" (default) or "js", as for Initialize-Project.ps1. Selects which SDK to check.

.PARAMETER CheckOnly
    Run the checks and stop.

.EXAMPLE
    .\Complete-Bootstrap.ps1 -TargetDir C:\src\my\my-api -Stack js -CheckOnly

.EXAMPLE
    .\Complete-Bootstrap.ps1 -TargetDir C:\src\my\my-api -Stack js
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)][string] $TargetDir,

    [ValidateSet("dotnet", "js")]
    [string] $Stack = "dotnet",

    [switch] $CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$plugin = "mattpocock-skills@mattpocock"
$labels = [ordered]@{
    "needs-triage"    = "Maintainer needs to evaluate this issue"
    "needs-info"      = "Waiting on reporter for more information"
    "ready-for-agent" = "Fully specified, ready for an AFK agent"
    "ready-for-human" = "Requires human implementation"
    "wontfix"         = "Will not be actioned"
}

# Returns the exit code, stdout and stderr. Under "Stop", Windows PowerShell 5.1 turns redirected
# native stderr into a terminating error, so the preference is relaxed around the call.
function Invoke-Native {
    param([string] $Command, [string[]] $Arguments, [string] $Directory = $TargetDir)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    Push-Location -LiteralPath $Directory
    try {
        $output = @(& $Command @Arguments 2>&1)
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        $ErrorActionPreference = $previous
    }
    $stderr = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    $stdout = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    return @{ Code = $code; Text = ($stdout -join "`n"); Error = (($stderr | ForEach-Object { "$_" }) -join "`n") }
}

function Invoke-NativeOrThrow {
    param([string] $Command, [string[]] $Arguments)
    $result = Invoke-Native $Command $Arguments
    if ($result.Code -ne 0) {
        throw "$Command $($Arguments -join ' ') failed (exit $($result.Code)):`n$($result.Text)`n$($result.Error)"
    }
    return $result.Text
}

function Test-Tool {
    param([string] $Name)
    [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

# Windows PowerShell 5.1 emits a JSON array as one object, so it is unrolled here.
function ConvertFrom-JsonList {
    param([string] $Json)
    (ConvertFrom-Json $Json) | ForEach-Object { $_ }
}

$TargetDir = (Resolve-Path -LiteralPath $TargetDir).ProviderPath

# 1. Checks. All of them run, so that one pass lists everything to fix.
$problems = @()
$repo = $null

if (-not (Test-Tool "claude")) { $problems += "claude is not on PATH (https://code.claude.com/docs)" }

if (-not (Test-Tool "git")) {
    $problems += "git is not on PATH (https://git-scm.com/downloads)"
} else {
    # The hooks and skill scripts run in git's shell, whose PATH can differ from this one: on Windows
    # it adds ~/bin, and "bash" here may be WSL's. So ask that shell.
    $shellTools = [ordered]@{
        "bash"       = "comes with Git for Windows"
        "curl"       = "https://curl.se/download.html"
        "jq"         = "https://jqlang.org/download/"
        "actionlint" = "https://github.com/rhysd/actionlint/releases"
        "shellcheck" = "https://github.com/koalaman/shellcheck/releases"
    }
    foreach ($tool in $shellTools.Keys) {
        $found = Invoke-Native "git" @("-c", "alias.probe=!command -v $tool", "probe")
        if ($found.Code -ne 0) { $problems += "$tool is not on the PATH of git's shell ($($shellTools[$tool]))" }
    }
}

if ($Stack -eq "js") {
    if (-not (Test-Tool "node") -or -not (Test-Tool "npm")) {
        $problems += "node and npm are not both on PATH (https://nodejs.org)"
    } else {
        $version = (Invoke-Native "node" @("--version")).Text.Trim()
        # The Worker app types need 22.19.0; one floor for every app type keeps the check simple.
        if ($version -notmatch '^v(\d+\.\d+\.\d+)' -or [version]$Matches[1] -lt [version]"22.19.0") {
            $problems += "Node.js 22.19.0 or newer is needed, found '$version'"
        }
    }
} elseif (-not (Test-Tool "dotnet")) {
    $problems += "dotnet is not on PATH (https://dotnet.microsoft.com/download)"
} else {
    # Run next to the starter's global.json, this fails unless an SDK that satisfies it is installed.
    $sdk = Invoke-Native "dotnet" @("--version") (Join-Path $PSScriptRoot "starter")
    if ($sdk.Code -ne 0) { $problems += "no installed .NET SDK satisfies starter/global.json (https://dotnet.microsoft.com/download)" }
}

if (-not (Test-Tool "gh")) {
    $problems += "gh is not on PATH (https://cli.github.com)"
} else {
    $view = Invoke-Native "gh" @("repo", "view", "--json", "nameWithOwner,viewerPermission")
    if ($view.Code -ne 0) {
        $problems += "gh cannot read the GitHub repo of '$TargetDir' (not signed in, or no GitHub remote?): $($view.Error)"
    } else {
        $repo = ConvertFrom-Json $view.Text
        if ($repo.viewerPermission -ne "ADMIN") {
            $problems += "you need admin rights on $($repo.nameWithOwner), and have '$($repo.viewerPermission)'"
        }
    }
}

if ($problems.Count -gt 0) {
    throw "Fix these first:`n" + (($problems | ForEach-Object { "  - $_" }) -join "`n")
}
Write-Host "All checks passed for $($repo.nameWithOwner)."
if ($CheckOnly) { return }

$settingsPath = Join-Path $TargetDir ".claude/settings.json"
if (-not (Test-Path -LiteralPath $settingsPath)) {
    throw "No .claude/settings.json in '$TargetDir'. Run Initialize-Project.ps1 first."
}

# 2. Triage labels. GitHub compares label names without case, as -notcontains does.
$listed = Invoke-NativeOrThrow "gh" @("api", "--paginate", "repos/$($repo.nameWithOwner)/labels?per_page=100", "--jq", ".[].name")
$present = @($listed -split "\r?\n")
foreach ($name in @($labels.Keys | Where-Object { $present -notcontains $_ })) {
    if (-not $PSCmdlet.ShouldProcess($repo.nameWithOwner, "create label '$name'")) { continue }
    [void](Invoke-NativeOrThrow "gh" @("label", "create", $name, "--repo", $repo.nameWithOwner, "--description", $labels[$name]))
    Write-Host "Created label '$name'."
}

# 3. Skills plugin. A user-wide install already covers the repo.
$installed = @(ConvertFrom-JsonList (Invoke-NativeOrThrow "claude" @("plugin", "list", "--json")) | Where-Object {
        $_.id -eq $plugin -and ($_.scope -eq "user" -or
            ($_.PSObject.Properties["projectPath"] -and $_.projectPath -eq $TargetDir))
    })
if ($installed.Count -gt 0) {
    Write-Host "Plugin $plugin is already installed ($($installed[0].scope) scope)."
} elseif ($PSCmdlet.ShouldProcess($TargetDir, "install plugin $plugin for the project")) {
    $marketplaces = @(ConvertFrom-JsonList (Invoke-NativeOrThrow "claude" @("plugin", "marketplace", "list", "--json")))
    $known = @($marketplaces | Where-Object { $_.name -eq "mattpocock" })
    # The source comes from the template: the target's own settings.json may predate the bootstrap
    # and name any repo.
    $starterSettings = Join-Path $PSScriptRoot "starter/.claude/settings.json"
    $source = (ConvertFrom-Json ([System.IO.File]::ReadAllText($starterSettings))).extraKnownMarketplaces.mattpocock.source
    if ($known.Count -eq 0) {
        [void](Invoke-NativeOrThrow "claude" @("plugin", "marketplace", "add", "$($source.repo)@$($source.ref)"))
    } elseif (-not $known[0].PSObject.Properties["repo"] -or $known[0].repo -ne $source.repo) {
        throw "The marketplace 'mattpocock' is registered from another source than $($source.repo), so its plugin was not installed."
    }
    [void](Invoke-NativeOrThrow "claude" @("plugin", "install", $plugin, "--scope", "project"))
    Write-Host "Installed plugin $plugin for the project."
}
