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

        if ($line -like "repo view*") {
            return @{ nameWithOwner = "o/r"; defaultBranchRef = @{ name = "main" }
                squashMergeAllowed = $global:ghSquash } | ConvertTo-Json -Compress
        }
        if ($line -eq "api repos/o/r/branches/main/protection") {
            if ($global:ghProtected) { return $global:ghProtection }
            $global:LASTEXITCODE = 1
            return $global:ghProtectionError
        }
        # One object per line, as gh prints them for --paginate with --jq.
        if ($line -like "api --paginate repos/o/r/rulesets?*") { return $global:ghRulesets }
        if ($line -eq "api repos/o/r/rulesets/7") { return $global:ghRuleset }
        return '{}'
    }

    function script:Get-Writes { @($global:ghCalls | Where-Object { $_.Body }) }
    function script:Get-RequiredChecks {
        $rule = (Get-Writes)[0].Body.rules | Where-Object { $_.type -eq "required_status_checks" }
        $rule.parameters.required_status_checks
    }
}

AfterAll {
    Remove-Item function:\gh
    Remove-Variable ghCalls, ghProtected, ghProtection, ghProtectionError, ghRulesets, ghRuleset, ghSquash -Scope Global
}

Describe "Protect-MainBranch with the <Starter> workflow" -ForEach @(
    @{ Starter = "starter" }, @{ Starter = "starter-js" }
) {
    BeforeEach {
        $global:ghCalls = @()
        $global:ghProtected = $false
        $global:ghProtection = '{"required_status_checks":{"checks":[{"context":"build"},{"context":"worker-tests"}]}}'
        $global:ghRulesets = @()
        $global:ghRuleset = '{"rules":[{"type":"deletion"},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build"},{"context":"worker-tests"}]}}]}'
        $global:ghSquash = $true
        $global:ghProtectionError = "gh: Branch not protected (HTTP 404)"
        $script:repo = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory "$script:repo/.github/workflows" -Force | Out-Null
        Copy-Item "$script:root/$Starter/.github/workflows/*.yaml" "$script:repo/.github/workflows"
        $script:expected = @("changes", "build", "workflow-lint", "sonarqube-analysis")
        if ($Starter -eq "starter") { $script:expected += "docs-lint", "attribution" }
        $script:expected += "GitGuardian Security Checks"
    }

    It "creates one squash-only ruleset that requires the CI and GitGuardian checks" {
        & $script:protect -TargetDir $script:repo -WarningVariable warnings

        $writes = @(Get-Writes)
        $writes | Should -HaveCount 1
        $writes[0].Line | Should -BeLike "api -X POST repos/o/r/rulesets *"
        $writes[0].Body.rules.type |
            Should -Be "deletion", "non_fast_forward", "pull_request", "required_status_checks"
        $writes[0].Body.bypass_actors | Should -HaveCount 0
        $writes[0].Body.enforcement | Should -Be "active"
        $writes[0].Body.target | Should -Be "branch"
        $writes[0].Body.conditions.ref_name.include | Should -Be "~DEFAULT_BRANCH"
        $writes[0].Body.rules[2].parameters.required_approving_review_count | Should -Be 0
        $writes[0].Body.rules[2].parameters.allowed_merge_methods | Should -Be "squash"
        $writes[0].Body.rules[3].parameters.strict_required_status_checks_policy | Should -BeFalse
        (Get-RequiredChecks).context | Should -Be $script:expected
        (Get-RequiredChecks)[-1].integration_id | Should -Be 46505
        @((Get-RequiredChecks) | Select-Object -SkipLast 1).integration_id | Sort-Object -Unique | Should -Be 15368
        $warnings | Should -BeNullOrEmpty
    }

    It "does not require a job the repo has removed, or GitGuardian when skipped" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw).Replace("  sonarqube-analysis:", "  other:") | Set-Content $ci
        "docs-lint", "pr-description" | ForEach-Object {
            Remove-Item "$script:repo/.github/workflows/$_.yaml" -ErrorAction SilentlyContinue
        }

        & $script:protect -TargetDir $script:repo -SkipGitGuardian -WarningVariable warnings -WarningAction SilentlyContinue

        (Get-RequiredChecks).context | Should -Be "changes", "build", "workflow-lint"
        "$warnings" | Should -BeLike "*No 'sonarqube-analysis' job*"
    }

    It "requires a job whose line has a trailing comment" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw) -replace "(?m)^  build:", "  build: # compile" | Set-Content $ci

        & $script:protect -TargetDir $script:repo

        (Get-RequiredChecks).context | Should -Contain "build"
    }

    It "finds jobs at another indentation" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw) -replace "(?m)^( +)", '$1$1' | Set-Content $ci

        & $script:protect -TargetDir $script:repo

        (Get-RequiredChecks).context | Should -Be $script:expected
    }

    It "requires a job whose key is quoted with <Quote>" -ForEach @(@{ Quote = '"' }, @{ Quote = "'" }) {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        (Get-Content $ci -Raw) -replace "(?m)^  build:", "  ${Quote}build${Quote}:" | Set-Content $ci

        & $script:protect -TargetDir $script:repo

        (Get-RequiredChecks).context | Should -Be $script:expected
    }

    It "ignores a key named like a job outside the jobs mapping" {
        $ci = "$script:repo/.github/workflows/ci.yaml"
        $text = (Get-Content $ci -Raw).Replace("  sonarqube-analysis:", "  other:")
        "env:`n  sonarqube-analysis: x`n$text" | Set-Content $ci

        & $script:protect -TargetDir $script:repo -WarningAction SilentlyContinue

        (Get-RequiredChecks).context | Should -Not -Contain "sonarqube-analysis"
    }

    It "reads ci.yaml from the PowerShell location when -TargetDir is relative" {
        Push-Location $script:repo
        try { & $script:protect -TargetDir . } finally { Pop-Location }

        Get-Writes | Should -HaveCount 1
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

    It "leaves an existing ruleset alone without -Force" {
        $global:ghRulesets = '{"id":7,"name":"main"}'

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        Get-Writes | Should -HaveCount 0
        "$warnings" | Should -BeLike "*already exists*"
    }

    It "warns about classic protection and leaves it in place" {
        $global:ghProtected = $true

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        $writes = @(Get-Writes)
        $writes | Should -HaveCount 1
        $writes[0].Line | Should -BeLike "api -X POST repos/o/r/rulesets *"
        "$warnings" | Should -BeLike "*classic branch protection*"
        "$warnings" | Should -BeLike "*only after the ruleset is in place*"
        "$warnings" | Should -BeLike "*will not require: worker-tests.*"
    }

    It "advises keeping classic protection when the existing ruleset is left as is" {
        $global:ghProtected = $true
        $global:ghRulesets = '{"id":7,"name":"main"}'

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        Get-Writes | Should -HaveCount 0
        "$warnings" | Should -BeLike "*Do not remove it*-Force*"
        "$warnings" | Should -Not -BeLike "*Remove it in the repository settings*"
    }

    It "accepts classic protection that requires no checks" {
        $global:ghProtected = $true
        $global:ghProtection = "{}"

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        Get-Writes | Should -HaveCount 1
        "$warnings" | Should -Not -BeLike "*will not require*"
        "$warnings" | Should -BeLike "*does not carry over*approvals, code owner review*"
    }

    It "accepts classic protection whose required checks are null" {
        $global:ghProtected = $true
        $global:ghProtection = '{"required_status_checks":null}'

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        Get-Writes | Should -HaveCount 1
        "$warnings" | Should -Not -BeLike "*will not require*"
    }

    It "names classic checks listed only as contexts" {
        $global:ghProtected = $true
        $global:ghProtection = '{"required_status_checks":{"contexts":["build","worker-tests"]}}'

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        "$warnings" | Should -BeLike "*will not require: worker-tests.*"
    }

    It "names a classic check pinned to another app, but not one any app may report" {
        $global:ghProtected = $true
        $global:ghProtection = '{"required_status_checks":{"checks":[{"context":"build","app_id":99},{"context":"changes","app_id":-1},{"context":"workflow-lint","app_id":15368}],"contexts":["build","changes","workflow-lint"]}}'

        & $script:protect -TargetDir $script:repo -WarningVariable warnings -WarningAction SilentlyContinue

        "$warnings" | Should -BeLike "*will not require: build (from app 99).*"
    }

    It "names a ruleset check pinned to another app when replacing" {
        $global:ghRulesets = '{"id":7,"name":"main"}'
        $global:ghRuleset = '{"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build","integration_id":99},{"context":"changes","integration_id":15368}]}}]}'

        & $script:protect -TargetDir $script:repo -Force -WarningVariable warnings -WarningAction SilentlyContinue

        "$warnings" | Should -BeLike "*removes the required checks: build (from app 99).*"
    }

    It "replaces the ruleset with -Force and names the checks it removes" {
        $global:ghRulesets = '{"id":7,"name":"main"}'

        & $script:protect -TargetDir $script:repo -Force -WarningVariable warnings -WarningAction SilentlyContinue

        (Get-Writes)[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
        "$warnings" | Should -BeLike "*approvals and bypass actors*"
        "$warnings" | Should -BeLike "*removes the required checks: worker-tests.*"
    }

    It "sends the same ruleset when replacing as when creating" {
        & $script:protect -TargetDir $script:repo
        $global:ghRulesets = '{"id":7,"name":"main"}'
        & $script:protect -TargetDir $script:repo -Force -WarningAction SilentlyContinue

        $writes = @(Get-Writes)
        $writes | Should -HaveCount 2
        ConvertTo-Json $writes[1].Body -Depth 10 | Should -Be (ConvertTo-Json $writes[0].Body -Depth 10)
    }

    It "replaces a ruleset whose list of required checks is empty" {
        $global:ghRulesets = '{"id":7,"name":"main"}'
        $global:ghRuleset = '{"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[]}}]}'

        & $script:protect -TargetDir $script:repo -Force -WarningAction SilentlyContinue

        (Get-Writes)[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
    }

    It "replaces a ruleset that requires no checks" {
        $global:ghRulesets = '{"id":7,"name":"main"}'
        $global:ghRuleset = '{"rules":[{"type":"deletion"}]}'

        & $script:protect -TargetDir $script:repo -Force -WarningAction SilentlyContinue

        (Get-Writes)[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
    }

    It "finds the ruleset on a later page" {
        $global:ghRulesets = @('{"id":1,"name":"other"}', '{"id":7,"name":"main"}')

        & $script:protect -TargetDir $script:repo -Force -WarningAction SilentlyContinue

        (Get-Writes)[0].Line | Should -BeLike "api -X PUT repos/o/r/rulesets/7 *"
        @($global:ghCalls.Line -like "api --paginate *rulesets?*") | Should -HaveCount 1
    }

    It "writes nothing when the repo does not allow squash merging" {
        $global:ghSquash = $false

        { & $script:protect -TargetDir $script:repo } | Should -Throw "*does not allow squash merging*"
        Get-Writes | Should -HaveCount 0
    }

    It "writes nothing with -WhatIf" {
        & $script:protect -TargetDir $script:repo -WhatIf

        Get-Writes | Should -HaveCount 0
    }
}
