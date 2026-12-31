<#
.SYNOPSIS
    Protects the default branch of a bootstrapped repo on GitHub.

.DESCRIPTION
    Run after the bootstrap files have been pushed: once protected, the branch takes changes
    only through pull requests. Applies two layers:
      - a ruleset named "main": pull request required (no approvals), no force push, no
        deletion, no bypass;
      - branch protection: required status checks, branch up to date before merging.
        Administrators can override a failing check.
    Each layer is handled on its own: a missing one is created, an existing one is left as
    is unless -Force is passed.

    The required checks are the changes, build, workflow-lint and sonarqube-analysis jobs found in the
    repo's .github/workflows/ci.yaml, so a deleted job is never waited for, plus GitGuardian.

.PARAMETER TargetDir
    Root of the bootstrapped repo. Must be a clone with a GitHub remote.

.PARAMETER SkipGitGuardian
    Do not require the GitGuardian check. Use it when the GitGuardian app is not installed on
    the repo, or pull requests will wait for that check forever.

.PARAMETER Force
    Replace existing branch protection and an existing ruleset named "main". Protection
    settings this script does not set, including other required checks, are removed.

.EXAMPLE
    .\Protect-MainBranch.ps1 -TargetDir C:\src\my\my-api -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)][string] $TargetDir,
    [switch] $SkipGitGuardian,
    [switch] $Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# App IDs tie a required check to its publisher, so another app cannot satisfy it.
$actionsAppId = 15368
$gitGuardianAppId = 46505

# Returns the exit code and output. Under "Stop", Windows PowerShell 5.1 turns redirected
# native stderr into a terminating error, so the preference is relaxed around the call.
function Invoke-Gh {
    param([string[]] $Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    Push-Location -LiteralPath $TargetDir
    try {
        $output = & gh @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        $ErrorActionPreference = $previous
    }
    return @{ Code = $code; Text = (($output | ForEach-Object { "$_" }) -join "`n") }
}

function Invoke-GhOrThrow {
    param([string[]] $Arguments)
    $result = Invoke-Gh $Arguments
    if ($result.Code -ne 0) {
        throw "gh $($Arguments -join ' ') failed (exit $($result.Code)):`n$($result.Text)"
    }
    return $result.Text
}

function Send-Json {
    param([string] $Method, [string] $Endpoint, $Body)
    $file = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllText($file, (ConvertTo-Json $Body -Depth 10))
        [void](Invoke-GhOrThrow @("api", "-X", $Method, $Endpoint, "--input", $file))
    } finally {
        Remove-Item $file -WhatIf:$false
    }
}

# .NET file APIs resolve a relative path against the process directory, not this location.
$TargetDir = (Resolve-Path -LiteralPath $TargetDir).ProviderPath
$ciPath = Join-Path $TargetDir ".github/workflows/ci.yaml"
if (-not (Test-Path -LiteralPath $ciPath)) {
    throw "No .github/workflows/ci.yaml in '$TargetDir'. Bootstrap the repo first."
}
$ci = [System.IO.File]::ReadAllText($ciPath)

# Job IDs are the keys one level under the top-level jobs: mapping, at whatever indentation.
$jobIds = @()
$inJobs = $false
$jobIndent = $null
foreach ($line in $ci -split "\r?\n") {
    if ($line -match '^\s*(#.*)?$') { continue }
    if ($line -match '^\S') {
        $inJobs = $line -match '^jobs:\s*(#.*)?$'
        continue
    }
    if (-not $inJobs) { continue }
    $indent = $line.Length - $line.TrimStart(' ').Length
    if ($null -eq $jobIndent) { $jobIndent = $indent }
    if ($indent -eq $jobIndent -and $line -match '^ +([\w-]+):\s*(#.*)?$') { $jobIds += $Matches[1] }
}

$checks = @()
foreach ($job in "changes", "build", "workflow-lint", "sonarqube-analysis") {
    if ($jobIds -ccontains $job) {
        $checks += @{ context = $job; app_id = $actionsAppId }
    } else {
        Write-Warning "No '$job' job found in $ciPath, so it will not be required."
    }
}
if (-not $SkipGitGuardian) {
    $checks += @{ context = "GitGuardian Security Checks"; app_id = $gitGuardianAppId }
}
if ($checks.Count -eq 0) { throw "No checks to require: none of the expected jobs are in $ciPath." }

$repo = ConvertFrom-Json (Invoke-GhOrThrow @("repo", "view", "--json", "nameWithOwner,defaultBranchRef"))
$api = "repos/$($repo.nameWithOwner)"
$branch = $repo.defaultBranchRef.name
$protection = "$api/branches/$branch/protection"

# Branch protection is replaced as a whole, so look before writing.
$current = Invoke-Gh @("api", $protection)
if ($current.Code -ne 0 -and $current.Text -notmatch "Branch not protected") {
    throw "Could not read the protection of '$branch':`n$($current.Text)"
}
$isProtected = $current.Code -eq 0

# Ruleset names are unique, so an existing one is updated, never created again.
# The list is paginated; --jq prints one object per line across all the pages.
$listed = Invoke-GhOrThrow @("api", "--paginate", "$api/rulesets?includes_parents=false&per_page=100",
    "--jq", ".[] | {id, name}")
$existing = @($listed -split "\n" | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json $_ } |
    Where-Object { $_.name -eq "main" })
$hasRuleset = $existing.Count -gt 0

$writeRuleset = $Force -or -not $hasRuleset
$writeProtection = $Force -or -not $isProtected
if (-not $writeRuleset) {
    Write-Warning "Ruleset 'main' already exists on $($repo.nameWithOwner); left as is, so check that it requires a pull request. Use -Force to replace it."
}
if (-not $writeProtection) {
    Write-Warning "'$branch' of $($repo.nameWithOwner) already has branch protection; left as is, so its required checks are unchanged. Use -Force to replace it."
}
if (-not ($writeRuleset -or $writeProtection)) { return }

$actions = @()
if ($writeRuleset) {
    $verb = if ($hasRuleset) { "replace" } else { "create" }
    $actions += "$verb ruleset 'main' (pull request required)"
}
if ($writeProtection) {
    $names = @($checks | ForEach-Object { $_.context })
    $actions += "require the checks: $($names -join ', ')"
    if ($isProtected) {
        $settings = ConvertFrom-Json $current.Text
        $dropped = @()
        # Absent or null when the protection requires no checks.
        if ($settings.PSObject.Properties["required_status_checks"] -and $settings.required_status_checks) {
            $dropped = @($settings.required_status_checks.contexts | Where-Object { $names -notcontains $_ })
        }
        $lost = "protection settings this script does not set"
        if ($dropped.Count -gt 0) { $lost += ", and the required checks: $($dropped -join ', ')" }
        Write-Warning "-Force replaces the protection of '$branch', removing $lost."
    }
}
$summary = $actions -join "; "
if (-not $PSCmdlet.ShouldProcess("$($repo.nameWithOwner) '$branch'", $summary)) { return }

$ruleset = @{
    name = "main"
    target = "branch"
    enforcement = "active"
    bypass_actors = @()
    conditions = @{ ref_name = @{ include = @("~DEFAULT_BRANCH"); exclude = @() } }
    rules = @(
        @{ type = "deletion" },
        @{ type = "non_fast_forward" },
        @{
            type = "pull_request"
            parameters = @{
                required_approving_review_count = 0
                dismiss_stale_reviews_on_push = $false
                require_code_owner_review = $false
                require_last_push_approval = $false
                required_review_thread_resolution = $false
            }
        }
    )
}

if ($writeRuleset) {
    if ($hasRuleset) {
        Send-Json "PUT" "$api/rulesets/$($existing[0].id)" $ruleset
    } else {
        Send-Json "POST" "$api/rulesets" $ruleset
    }
}

if ($writeProtection) {
    Send-Json "PUT" $protection @{
        required_status_checks = @{ strict = $true; checks = @($checks) }
        enforce_admins = $false
        required_pull_request_reviews = $null
        restrictions = $null
        allow_force_pushes = $false
        allow_deletions = $false
    }
}

Write-Host "Updated '$branch' of $($repo.nameWithOwner): $summary."
