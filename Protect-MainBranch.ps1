<#
.SYNOPSIS
    Protects the default branch of a bootstrapped repo on GitHub.

.DESCRIPTION
    Run after the bootstrap files have been pushed: once protected, the branch takes changes
    only through pull requests. Creates one ruleset named "main" with no bypass:
      - pull request required (no approvals), squash merge only;
      - no force push, no deletion;
      - required status checks. The branch need not be up to date before merging.
    An existing "main" ruleset is left as is unless -Force is passed. Classic branch
    protection is never changed; the script warns when the branch has it.

    The required checks are the changes, build, workflow-lint and sonarqube-analysis jobs found
    in the repo's .github/workflows/ci.yaml, docs-lint from docs-lint.yaml and attribution from
    pr-description.yaml when those files exist, so a deleted job is never waited for, plus
    GitGuardian.

.PARAMETER TargetDir
    Root of the bootstrapped repo. Must be a clone with a GitHub remote.

.PARAMETER SkipGitGuardian
    Do not require the GitGuardian check. Use it when the GitGuardian app is not installed on
    the repo, or pull requests will wait for that check forever.

.PARAMETER Force
    Replace an existing ruleset named "main". The whole ruleset is overwritten with this
    script's values: other rules and required checks are removed, and settings such as
    required approvals and bypass actors are reset.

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

# Job IDs are the keys one level under the top-level jobs: mapping, at whatever indentation.
function Get-JobId {
    param([string] $Path)
    $inJobs = $false
    $jobIndent = $null
    foreach ($line in [System.IO.File]::ReadAllText($Path) -split "\r?\n") {
        if ($line -match '^\s*(#.*)?$') { continue }
        if ($line -match '^\S') {
            $inJobs = $line -match '^jobs:\s*(#.*)?$'
            continue
        }
        if (-not $inJobs) { continue }
        $indent = $line.Length - $line.TrimStart(' ').Length
        if ($null -eq $jobIndent) { $jobIndent = $indent }
        if ($indent -eq $jobIndent -and $line -match '^ +(["'']?)([\w-]+)\1:\s*(#.*)?$') { $Matches[2] }
    }
}

# Under StrictMode, reading a property that a response omits throws.
function Get-Property {
    param($InputObject, [string] $Name)
    if ($InputObject -and $InputObject.PSObject.Properties[$Name]) { $InputObject.$Name }
}

# Names the existing checks the proposed ones will not enforce: a missing name, or a name pinned
# to another app. An app ID that is absent or -1 means any app may report the check.
function Get-Unenforced {
    param($Existing, [string] $AppProperty, $Proposed)
    foreach ($check in $Existing) {
        $match = @($Proposed | Where-Object { $_.context -eq $check.context })
        $app = Get-Property $check $AppProperty
        if ($match.Count -eq 0) {
            $check.context
        } elseif ($app -gt 0 -and $app -ne $match[0].integration_id) {
            "$($check.context) (from app $app)"
        }
    }
}

# .NET file APIs resolve a relative path against the process directory, not this location.
$TargetDir = (Resolve-Path -LiteralPath $TargetDir).ProviderPath
$ciPath = Join-Path $TargetDir ".github/workflows/ci.yaml"
if (-not (Test-Path -LiteralPath $ciPath)) {
    throw "No .github/workflows/ci.yaml in '$TargetDir'. Bootstrap the repo first."
}

$expected = @(@{ Path = $ciPath; Jobs = "changes", "build", "workflow-lint", "sonarqube-analysis" })
# A repo may have neither of these, so a missing file is not worth a warning.
foreach ($optional in @(@{ File = "docs-lint.yaml"; Job = "docs-lint" }, @{ File = "pr-description.yaml"; Job = "attribution" })) {
    $path = Join-Path $TargetDir ".github/workflows/$($optional.File)"
    if (Test-Path -LiteralPath $path) { $expected += @{ Path = $path; Jobs = @($optional.Job) } }
}

$checks = @()
foreach ($workflow in $expected) {
    $jobIds = @(Get-JobId $workflow.Path)
    foreach ($job in $workflow.Jobs) {
        if ($jobIds -ccontains $job) {
            $checks += @{ context = $job; integration_id = $actionsAppId }
        } else {
            Write-Warning "No '$job' job found in $($workflow.Path), so it will not be required."
        }
    }
}
if (-not $SkipGitGuardian) {
    $checks += @{ context = "GitGuardian Security Checks"; integration_id = $gitGuardianAppId }
}
if ($checks.Count -eq 0) { throw "No checks to require: none of the expected jobs are in the workflows." }
$names = @($checks | ForEach-Object { $_.context })

$repo = ConvertFrom-Json (Invoke-GhOrThrow @("repo", "view", "--json", "nameWithOwner,defaultBranchRef,squashMergeAllowed"))
$api = "repos/$($repo.nameWithOwner)"
$branch = $repo.defaultBranchRef.name
if (-not $repo.squashMergeAllowed) {
    throw "$($repo.nameWithOwner) does not allow squash merging, so a squash-only rule would block every pull request. Enable it in the repository settings first."
}

# Classic protection applies on top of a ruleset, so its rules stay in force.
$classic = Invoke-Gh @("api", "$api/branches/$branch/protection")
if ($classic.Code -ne 0 -and $classic.Text -notmatch "Branch not protected") {
    throw "Could not read the protection of '$branch':`n$($classic.Text)"
}

# Ruleset names are unique, so an existing one is updated, never created again.
# The list is paginated; --jq prints one object per line across all the pages.
$listed = Invoke-GhOrThrow @("api", "--paginate", "$api/rulesets?includes_parents=false&per_page=100",
    "--jq", ".[] | {id, name}")
$existing = @($listed -split "\n" | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json $_ } |
    Where-Object { $_.name -eq "main" })
$hasRuleset = $existing.Count -gt 0

# Classic protection may hold the only required checks (an earlier version of this script put
# them there), so removing it is advised only once this run's ruleset replaces it.
if ($classic.Code -eq 0) {
    $advice = if ($hasRuleset -and -not $Force) {
        "Do not remove it yet: this run leaves the existing ruleset 'main' unchanged, and it may not require the same checks. Run with -Force first."
    } else {
        $required = Get-Property (ConvertFrom-Json $classic.Text) "required_status_checks"
        $old = @(Get-Property $required "checks" | Where-Object { $_ })
        # "contexts" is the older form of the list, with names only.
        $listedNames = @($old | ForEach-Object { $_.context })
        $old += @(Get-Property $required "contexts" | Where-Object { $_ -and $listedNames -notcontains $_ } |
            ForEach-Object { [pscustomobject]@{ context = $_ } })
        $unrequired = @(Get-Unenforced $old "app_id" $checks)
        $text = "Remove it in the repository settings only after the ruleset is in place, if the ruleset is to replace it." +
            " The ruleset does not carry over classic requirements such as approvals, code owner review, resolved" +
            " conversations, signed commits, an up-to-date branch or push restrictions; keep classic protection if you" +
            " still need any of them."
        if ($unrequired.Count -gt 0) { $text += " It requires checks the ruleset will not require: $($unrequired -join ', ')." }
        $text
    }
    Write-Warning "'$branch' of $($repo.nameWithOwner) also has classic branch protection, which still applies. $advice"
}

if ($hasRuleset -and -not $Force) {
    Write-Warning "Ruleset 'main' already exists on $($repo.nameWithOwner); left as is, so check its rules and required checks. Use -Force to replace it."
    return
}

$verb = if ($hasRuleset) { "replace" } else { "create" }
$actions = @("$verb ruleset 'main' (pull request, squash only)", "require the checks: $($names -join ', ')")
if ($hasRuleset) {
    $current = ConvertFrom-Json (Invoke-GhOrThrow @("api", "$api/rulesets/$($existing[0].id)"))
    $old = @($current.rules | Where-Object { $_.type -eq "required_status_checks" } |
        ForEach-Object { $_.parameters.required_status_checks })
    $dropped = @(Get-Unenforced $old "integration_id" $checks)
    $lost = ""
    if ($dropped.Count -gt 0) { $lost = " This removes the required checks: $($dropped -join ', ')." }
    Write-Warning "-Force overwrites the whole ruleset 'main' with this script's values: other rules are removed, and settings such as approvals and bypass actors are reset.$lost"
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
                allowed_merge_methods = @("squash")
                required_approving_review_count = 0
                dismiss_stale_reviews_on_push = $false
                require_code_owner_review = $false
                require_last_push_approval = $false
                required_review_thread_resolution = $false
            }
        },
        @{
            type = "required_status_checks"
            parameters = @{
                strict_required_status_checks_policy = $false
                required_status_checks = @($checks)
            }
        }
    )
}

if ($hasRuleset) {
    Send-Json "PUT" "$api/rulesets/$($existing[0].id)" $ruleset
} else {
    Send-Json "POST" "$api/rulesets" $ruleset
}

Write-Host "Updated '$branch' of $($repo.nameWithOwner): $summary."
