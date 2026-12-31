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
            if ($global:ghProtected) { return $global:ghProtectionBody }
            $global:LASTEXITCODE = 1
            return $global:ghProtectionError
        }
        # One object per line, as gh prints them for --paginate with --jq.
        if ($line -like "api --paginate repos/o/r/rulesets?*") { return $global:ghRulesets }
        return '{}'
    }

    function script:Get-Writes { @($global:ghCalls | Where-Object { $_.Body }) }
}

AfterAll {
    Remove-Item function:\gh
    Remove-Variable ghCalls, ghProtected, ghProtectionBody, ghProtectionError, ghRulesets -Scope Global
}

Describe "Protect-MainBranch with the <Starter> workflow" -ForEach @(
    @{ Starter = "starter" }, @{ Starter = "starter-js" }
) {
    BeforeEach {
        $global:ghCalls = @()
        $global:ghProtected = $false
        $global:ghRulesets = @()
        $global:ghProtectionBody = '{"required_status_checks":{"contexts":["build","worker-tests"]}}'
        $global:ghProtectionError = "gh: Branch not protected (HTTP 404)"
        $script:repo = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory "$script:repo/.github/workflows" -Force | Out-Null
        Copy-Item "$script:root/$Starter/.github/workflows/ci.yaml" "$script:repo/.github/workflows/ci.yaml"
    }

    It "creates the ruleset and requires the CI and GitGuardian checks" {
        & $script:protect -TargetDir $script:repo

        $writes = Get-Writes
        $writes[0].Line | Should -BeLike "api -X POST repos/o/r/rulesets *"
        $writes[0].Body.rules.type | Should -Be "deletion", "non_fast_forward", "pull_request"
        $writes[0].Body.bypass_actors | Should -HaveCount 0
        $writes[0].Body.rules[2].parameters.required_approving_review_count | Should -Be 0
        $writes[1].Line | Should -BeLike "api -X PUT repos/o/r/branches/main/protection *"
        $writes[1].Body.required_status_checks.checks.context |
            Should -Be "changes", "build", "workflow-lint", "sonarqube-analysis", "GitGuardian Security Checks"
        $writes[1].Body.required_status_checks.checks.app_id | Should -Be 15368, 15368, 15368, 15368, 46505
        $writes[1].Body.required_status_checks.strict | Should -BeTrue
        $writes[1].Body.enforce_admins | Should -BeFalse
    }

    It "does not require a job the repo has removed, or GitGuardian when skipped" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw).Replace("  sonarqube-analysis:", "  other:") | Set-Content $ci

        & $script:protect -TargetDir $script:repo -SkipGitGuardian -WarningVariable warnings -WarningAction SilentlyContinue

        (Get-Writes)[1].Body.required_status_checks.checks.context | Should -Be "changes", "build", "workflow-lint"
        "$warnings" | Should -BeLike "*No 'sonarqube-analysis' job*"
    }

    It "requires a job whose line has a trailing comment" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw) -replace "(?m)^  build:", "  build: # compile" | Set-Content $ci

        & $script:protect -TargetDir $script:repo

        (Get-Writes)[1].Body.required_status_checks.checks.context | Should -Contain "build"
    }

    It "finds jobs at another indentation" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw) -replace "(?m)^( +)", '$1$1' | Set-Content $ci

        & $script:protect -TargetDir $script:repo

        (Get-Writes)[1].Body.required_status_checks.checks.context |
            Should -Be "changes", "build", "workflow-lint", "sonarqube-analysis", "GitGuardian Security Checks"
    }

    It "ignores a key named like a job outside the jobs mapping" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        $text = (Get-Content $ci -Raw).Replace("  sonarqube-analysis:", "  other:")
        "env:`n  sonarqube-analysis: x`n$text" | Set-Content $ci

        & $script:protect -TargetDir $script:repo -WarningAction SilentlyContinue

        (Get-Writes)[1].Body.required_status_checks.checks.context |
            Should -Not -Contain "sonarqube-analysis"
    }

    It "reads ci.yaml from the PowerShell location when -TargetDir is relative" {
        Push-Location $script:repo
        try { & $script:protect -TargetDir . } finally { Pop-Location }

        Get-Writes | Should -HaveCount 2
    }

    It "fails without a ci.yaml" {
        Remove-Item "$script:repo/.github/workflows/ci.yaml"

        { & $script:protect -TargetDir $script:repo } | Should -Throw "*Bootstrap the repo first*"
        Get-Writes | Should -HaveCount 0
    }

    It "fails when the protection cannot be read" {
        $global:ghProtectionError = "gh: Server Error (HTTP 500)"

        { & $script:protect -TargetDir $script:repo } | Should -Throw "*Could not read the protection*"
        Get-Writes | Should -HaveCount 0
    }

    It "leaves an existing ruleset alone without -Force and still adds protection" {
        $global:ghRulesets = '{"id":7,"name":"main"}'

        & $script:protect -TargetDir $script:repo -WarningAction SilentlyContinue

        $writes = @(Get-Writes)
        $writes | Should -HaveCount 1
        $writes[0].Line | Should -BeLike "api -X PUT repos/o/r/branches/main/protection *"
    }

    It "leaves existing protection alone without -Force and still adds the ruleset" {
        $global:ghProtected = $true

        & $script:protect -TargetDir $script:repo -WarningAction SilentlyContinue

        $writes = @(Get-Writes)
        $writes | Should -HaveCount 1
        $writes[0].Line | Should -BeLike "api -X POST repos/o/r/rulesets *"
    }

    It "writes nothing without -Force when both already exist" {
        $global:ghProtected = $true
        $global:ghRulesets = '{"id":7,"name":"main"}'

        & $script:protect -TargetDir $script:repo -WarningAction SilentlyContinue

        Get-Writes | Should -HaveCount 0
    }

    It "replaces both with -Force and names the checks it removes" {
        $global:ghProtected = $true
        $global:ghRulesets = '{"id":7,"name":"main"}'

        & $script:protect -TargetDir $script:repo -Force -WarningVariable warnings -WarningAction SilentlyContinue

        $writes = @(Get-Writes)
        $writes[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
        $writes[1].Line | Should -BeLike "api -X PUT repos/o/r/branches/main/protection *"
        "$warnings" | Should -BeLike "*required checks: worker-tests.*"
    }

    It "finds the ruleset on a later page" {
        $global:ghRulesets = @('{"id":1,"name":"other"}', '{"id":7,"name":"main"}')

        & $script:protect -TargetDir $script:repo -Force

        (Get-Writes)[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
        @($global:ghCalls.Line -like "api --paginate *rulesets?*") | Should -HaveCount 1
    }

    It "replaces protection that has <Case> with -Force" -ForEach @(
        @{ Case = "null required checks"; Body = '{"required_status_checks":null}' }
        @{ Case = "no required checks key"; Body = '{"enforce_admins":{"enabled":false}}' }
    ) {
        $global:ghProtected = $true
        $global:ghProtectionBody = $Body

        & $script:protect -TargetDir $script:repo -Force -WarningAction SilentlyContinue

        (Get-Writes)[1].Line | Should -BeLike "api -X PUT repos/o/r/branches/main/protection *"
    }

    It "writes nothing with -WhatIf" {
        & $script:protect -TargetDir $script:repo -WhatIf

        Get-Writes | Should -HaveCount 0
    }
}
