#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The script talks to GitHub only through gh, replaced here by a function that records each
# request. A function takes precedence over the gh executable.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:protect = Join-Path $script:root "Protect-MainBranch.ps1"

    function global:gh {
        $line = $args -join " "
        $global:LASTEXITCODE = 0
        $body = $null
        $at = [array]::IndexOf($args, "--input")
        if ($at -ge 0) { $body = Get-Content $args[$at + 1] -Raw | ConvertFrom-Json }
        $global:ghCalls += [pscustomobject]@{ Line = $line; Body = $body }

        if ($line -like "repo view*") { return '{"nameWithOwner":"o/r","defaultBranchRef":{"name":"main"}}' }
        if ($line -eq "api repos/o/r/branches/main/protection") {
            if ($global:ghProtected) { return '{}' }
            $global:LASTEXITCODE = 1
            return "gh: Branch not protected (HTTP 404)"
        }
        if ($line -like "api repos/o/r/rulesets?*") { return $global:ghRulesets }
        return '{}'
    }

    function script:Get-Writes { @($global:ghCalls | Where-Object { $_.Body }) }
}

AfterAll {
    Remove-Item function:\gh
    Remove-Variable ghCalls, ghProtected, ghRulesets -Scope Global
}

Describe "Protect-MainBranch with the <Starter> workflow" -ForEach @(
    @{ Starter = "starter" }, @{ Starter = "starter-js" }
) {
    BeforeEach {
        $global:ghCalls = @()
        $global:ghProtected = $false
        $global:ghRulesets = '[]'
        $script:repo = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory "$script:repo/.github/workflows" -Force | Out-Null
        Copy-Item "$script:root/$Starter/.github/workflows/ci.yaml" "$script:repo/.github/workflows/ci.yaml"
    }

    It "creates the ruleset and requires the CI and GitGuardian checks" {
        & $script:protect -TargetDir $script:repo

        $writes = Get-Writes
        $writes[0].Line | Should -BeLike "api -X POST repos/o/r/rulesets *"
        $writes[0].Body.rules.type | Should -Be "deletion", "non_fast_forward", "pull_request"
        $writes[1].Body.required_status_checks.checks.context |
            Should -Be "changes", "build", "sonarqube-analysis", "GitGuardian Security Checks"
    }

    It "does not require a job the repo has removed, or GitGuardian when skipped" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw).Replace("  sonarqube-analysis:", "  other:") | Set-Content $ci

        & $script:protect -TargetDir $script:repo -SkipGitGuardian

        (Get-Writes)[1].Body.required_status_checks.checks.context | Should -Be "changes", "build"
    }

    It "updates an existing ruleset instead of creating a second one" {
        $global:ghRulesets = '[{"id":7,"name":"main"}]'

        & $script:protect -TargetDir $script:repo

        (Get-Writes)[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
    }

    It "leaves existing protection alone without -Force" {
        $global:ghProtected = $true

        & $script:protect -TargetDir $script:repo -WarningAction SilentlyContinue

        Get-Writes | Should -HaveCount 0
    }

    It "writes nothing with -WhatIf" {
        & $script:protect -TargetDir $script:repo -WhatIf

        Get-Writes | Should -HaveCount 0
    }
}
