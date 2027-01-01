#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Checks on the workflows the starters ship. GitHub Actions cannot run here, so the gating and
# pinning tests read the YAML; the PR description check runs its real script.

BeforeDiscovery {
    $root = Split-Path $PSScriptRoot -Parent
    $workflows = Get-ChildItem "$root/starter/.github/workflows", "$root/starter-js/.github/workflows" -File |
        ForEach-Object { @{ Name = $_.FullName.Substring($root.Length + 1).Replace("\", "/"); Path = $_.FullName } }
    $ci = $workflows | Where-Object { $_.Name -like "*/ci.yaml" }
}

Describe "Starter workflow <Name>" -ForEach $workflows {
    BeforeAll { $script:text = Get-Content $Path -Raw }

    It "pins every action to a commit" {
        [regex]::Matches($script:text, '(?m)uses: (\S+)') |
            ForEach-Object { $_.Groups[1].Value | Should -Match '@[0-9a-f]{40}$' }
    }

    It "leaves no token behind in a checkout" {
        $checkouts = [regex]::Matches($script:text, 'uses: actions/checkout@').Count
        [regex]::Matches($script:text, 'persist-credentials: false').Count | Should -Be $checkouts
    }

    It "runs no package install scripts" {
        # Every npm command but run and test must be one of these, so no alias or override slips by.
        $allowed = @(
            'npm ci --ignore-scripts'
            'npm install --global --ignore-scripts "markdownlint-cli2@${MARKDOWNLINT_CLI2_VERSION}"'
        )
        [regex]::Matches($script:text, '(?m)\bnpm (?!run |test\b).*$') |
            ForEach-Object { $_.Value | Should -BeIn $allowed }
    }

    It "grants no permissions by default" {
        $script:text | Should -Match '(?m)^permissions: \{\}$'
    }
}

Describe "Starter workflow <Name> gating" -ForEach $ci {
    BeforeAll { $script:text = Get-Content $Path -Raw }

    It "runs the build when change detection fails, because a skipped check passes" {
        $script:text | Should -Not -Match "outputs\.code == 'true'"
        [regex]::Matches($script:text, "!cancelled\(\) && needs\.changes\.outputs\.code != 'false'").Count |
            Should -Be 2 -Because "build and workflow-lint are gated on it"
    }

    It "runs on every push to main, docs-only ones included" {
        $script:text | Should -Match '(?m)^  push:\n    branches: \[main\]\n  pull_request:'
    }

    It "treats a shell script anywhere as code, in CI and in pre-push" {
        $hook = Get-Content (Join-Path (Split-Path $Path -Parent) "../../.githooks/pre-push") -Raw
        $pattern = [regex]::Match($hook, "(?m)^code_pattern='(.+)'$").Groups[1].Value

        $script:text | Should -Match ([regex]::Escape('- "**/*.sh"'))
        "tools/deploy.sh" | Should -Match $pattern
        "docs/notes.md" | Should -Not -Match $pattern
    }

    It "skips the Sonar job for Dependabot, which cannot read its token, and still tests" {
        $script:text | Should -Match "head\.repo\.full_name == github\.repository && github\.actor != 'dependabot\[bot\]'"
        $script:text | Should -Match "head\.repo\.full_name != github\.repository \|\| github\.actor == 'dependabot\[bot\]'"
    }

    It "cancels superseded runs on pull requests only" {
        $script:text | Should -Match "github\.event_name == 'pull_request' && github\.ref \|\| github\.run_id"
        $script:text | Should -Match "cancel-in-progress: \`$\{\{ github\.event_name == 'pull_request' \}\}"
    }
}

Describe "PR description check" {
    BeforeAll {
        $workflow = Join-Path (Split-Path $PSScriptRoot -Parent) "starter/.github/workflows/pr-description.yaml"
        $script:check = Join-Path ([System.IO.Path]::GetTempPath()) ("prdesc-" + [guid]::NewGuid().ToString("N") + ".sh")
        # The run block is the last thing in the file; drop its ten-space indent.
        $run = ((Get-Content $workflow -Raw) -split "run: \|\n")[1] -replace '(?m)^ {10}', ''
        [System.IO.File]::WriteAllText($script:check, $run)

        function Invoke-Check([string] $Body) {
            $env:PR_BODY = $Body
            try {
                $output = & git -c "alias.check=!sh '$($script:check.Replace("\", "/"))'" check 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
            } finally {
                Remove-Item Env:PR_BODY
            }
        }
    }
    AfterAll { Remove-Item $script:check -ErrorAction SilentlyContinue }

    It "rejects <Case>" -ForEach @(
        @{ Case = "a generated-with line"; Body = "Adds x.`n`n$([char]::ConvertFromUtf32(0x1F916)) Generated with [Claude Code](https://claude.com/claude-code)" }
        @{ Case = "a co-author trailer"; Body = "Adds x.`n`nCo-Authored-By: Claude <noreply@anthropic.com>" }
        @{ Case = "a claude[bot] co-author"; Body = "Adds x.`n`nCo-Authored-By: claude[bot] <1+claude[bot]@users.noreply.github.com>" }
        @{ Case = "a session link"; Body = "Adds x.`n`nhttps://claude.ai/code/session_1" }
    ) {
        $r = Invoke-Check $Body

        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "default tool attribution"
    }

    It "accepts <Case>" -ForEach @(
        @{ Case = "the project attribution line"; Body = "Adds x.`n`n*Created by Farooq et Machina<sup>TM</sup>*" }
        @{ Case = "prose that mentions the tool"; Body = "Rejects lines generated with Claude Code." }
        @{ Case = "a human co-author named Claude"; Body = "Adds x.`n`nCo-Authored-By: Claude Dupont <claude@example.com>" }
        @{ Case = "an empty description"; Body = " " }
    ) {
        $r = Invoke-Check $Body

        $r.ExitCode | Should -Be 0 -Because $r.Output
    }
}
