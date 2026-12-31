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

    The required checks are the changes, build and sonarqube-analysis jobs found in the
    repo's .github/workflows/ci.yaml, so a deleted job is never waited for, plus GitGuardian.

.PARAMETER TargetDir
    Root of the bootstrapped repo. Must be a clone with a GitHub remote.

.PARAMETER SkipGitGuardian
    Do not require the GitGuardian check. Use it when the GitGuardian app is not installed on
    the repo, or pull requests will wait for that check forever.

.PARAMETER Force
    Replace existing branch protection. Without it, existing protection is left as is.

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
    Push-Location $TargetDir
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

$ciPath = Join-Path $TargetDir ".github/workflows/ci.yaml"
if (-not (Test-Path $ciPath)) {
    throw "No .github/workflows/ci.yaml in '$TargetDir'. Bootstrap the repo first."
}
$ci = [System.IO.File]::ReadAllText($ciPath)

$checks = @()
foreach ($job in "changes", "build", "sonarqube-analysis") {
    if ($ci -match "(?m)^  $([regex]::Escape($job)):\s*$") {
        $checks += @{ context = $job; app_id = $actionsAppId }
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
if ($current.Code -eq 0) {
    if (-not $Force) {
        Write-Warning "'$branch' of $($repo.nameWithOwner) is already protected; nothing changed. Use -Force to replace it."
        return
    }
} elseif ($current.Text -notmatch "Branch not protected") {
    throw "Could not read the protection of '$branch':`n$($current.Text)"
}

$summary = "require a pull request and the checks: $(($checks | ForEach-Object { $_.context }) -join ', ')"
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

# A second run must update the ruleset: names are unique, so creating it again fails.
$existing = @(ConvertFrom-Json (Invoke-GhOrThrow @("api", "$api/rulesets?includes_parents=false")) |
    ForEach-Object { $_ } | Where-Object { $_.name -eq "main" })
if ($existing.Count -gt 0) {
    Send-Json "PUT" "$api/rulesets/$($existing[0].id)" $ruleset
} else {
    Send-Json "POST" "$api/rulesets" $ruleset
}

Send-Json "PUT" $protection @{
    required_status_checks = @{ strict = $true; checks = @($checks) }
    enforce_admins = $false
    required_pull_request_reviews = $null
    restrictions = $null
    allow_force_pushes = $false
    allow_deletions = $false
}

Write-Host "Protected '$branch' of $($repo.nameWithOwner): $summary."
