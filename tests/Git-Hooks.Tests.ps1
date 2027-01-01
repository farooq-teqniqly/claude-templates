#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Runs the starter git hooks through real commits in throwaway repositories. The formatters
# and linters are stubs that log their arguments, so these tests need only git and sh; the
# last Describe checks the .NET hook against the real CSharpier.

BeforeDiscovery {
    $variants = @(
        @{ Name = "starter (.NET)"; Hook = "starter/.githooks/pre-commit"; Ext = "cs"; Formatter = "csharpier format" }
        @{ Name = "starter-js"; Hook = "starter-js/.githooks/pre-commit"; Ext = "js"; Formatter = "prettier" }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent
    $script:Attribution = "*Created by Farooq et Machina<sup>TM</sup>*"

    function Write-Lf([string] $Path, [string] $Text) {
        New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
        [System.IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"))
    }

    function New-HookRepo([string] $Hook) {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("hooks-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $dir = (Resolve-Path $dir).Path
        & git -C $dir init -q
        & git -C $dir config user.email "t@example.com"
        & git -C $dir config user.name "t"
        & git -C $dir config commit.gpgsign false
        & git -C $dir config core.autocrlf false
        & git -C $dir config core.hooksPath .git/test-hooks
        $hooks = Join-Path $dir ".git/test-hooks"
        New-Item -ItemType Directory -Path $hooks | Out-Null
        Copy-Item (Join-Path $script:RepoRoot $Hook) (Join-Path $hooks "pre-commit")
        Copy-Item (Join-Path $script:RepoRoot "starter/.githooks/commit-msg") $hooks
        if (-not $IsWindows) { & chmod +x "$hooks/pre-commit" "$hooks/commit-msg" }
        $dir
    }

    # Each stub logs one line per invocation; the formatters also append a marker to every
    # file they are given, so a test can see which files were formatted.
    function Add-Stubs([string] $Dir) {
        $format = "for f in `"`$@`"; do [ -f `"`$f`" ] && printf '// formatted\n' >>`"`$f`"; done; exit 0`n"
        $log = Join-Path $Dir ".git/tool.log"
        $logUnix = $log.Replace("\", "/")
        $stubs = @{
            ".git/bin/dotnet" = "#!/bin/sh`necho `"`$*`" >>'$logUnix'`n[ `"`$1 `$2`" = 'csharpier format' ] || exit 0`n$format"
            ".git/bin/actionlint" = "#!/bin/sh`necho `"actionlint `$*`" >>'$logUnix'`n"
            ".git/bin/shellcheck" = "#!/bin/sh`necho `"shellcheck `$*`" >>'$logUnix'`n"
            "node_modules/.bin/prettier" = "#!/bin/sh`necho `"prettier `$*`" >>'$logUnix'`n$format"
            "node_modules/.bin/eslint" = "#!/bin/sh`necho `"eslint `$*`" >>'$logUnix'`n"
        }
        foreach ($rel in $stubs.Keys) {
            $path = Join-Path $Dir $rel
            Write-Lf $path $stubs[$rel]
            if (-not $IsWindows) { & chmod +x $path }
        }
        Write-Lf (Join-Path $Dir ".git/info/exclude") "node_modules/`n"
    }

    function Invoke-Commit([string] $Dir, [string] $Message = "test: commit", [string[]] $Paths = @()) {
        $msg = Join-Path $Dir ".git/test-message"
        Write-Lf $msg $Message
        $savedPath = $env:PATH
        $env:PATH = (Join-Path $Dir ".git/bin") + [System.IO.Path]::PathSeparator + $env:PATH
        try {
            $output = & git -C $Dir commit -F $msg -- @Paths 2>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        } finally {
            $env:PATH = $savedPath
        }
    }

    function Get-ToolLog([string] $Dir) {
        $log = Join-Path $Dir ".git/tool.log"
        if (Test-Path $log) { @(Get-Content $log) } else { @() }
    }
}

Describe "pre-commit hook: <Name>" -ForEach $variants {
    BeforeEach {
        $script:dir = New-HookRepo $Hook
        Add-Stubs $script:dir
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "formats and commits a staged file whose name <Case>" -ForEach @(
        @{ Case = "is not ASCII"; Stem = "Caf$([char]0xE9)" }
        @{ Case = "contains a space"; Stem = "a file" }
        @{ Case = "contains glob characters"; Stem = "a[b]" }
        @{ Case = "starts with a dash"; Stem = "-a" }
    ) {
        $path = Join-Path $script:dir "$Stem.$Ext"
        Write-Lf $path "one`n"
        & git -C $script:dir add -A

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        [System.IO.File]::ReadAllText($path) | Should -BeExactly "one`n// formatted`n"
        (& git -C $script:dir status --porcelain) | Should -BeNullOrEmpty
    }

    It "formats every staged file in one formatter run" {
        1..3 | ForEach-Object { Write-Lf (Join-Path $script:dir "f$_.$Ext") "one`n" }
        & git -C $script:dir add -A

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $runs = @(Get-ToolLog $script:dir | Where-Object { $_.StartsWith($Formatter) })
        $runs.Count | Should -Be 1
        1..3 | ForEach-Object { $runs[0] | Should -Match "f$_\.$Ext" }
    }

    It "refuses a partially staged file and leaves the index and working tree alone" {
        $path = Join-Path $script:dir "a.$Ext"
        Write-Lf $path "staged`n"
        & git -C $script:dir add -A
        Write-Lf $path "staged`nheld back`n"

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "unstaged changes"
        $r.Output | Should -Match "a\.$Ext"
        (& git -C $script:dir show ":a.$Ext") | Should -BeExactly "staged"
        [System.IO.File]::ReadAllText($path) | Should -BeExactly "staged`nheld back`n"
    }

    It "ignores unstaged changes in a file that is not part of the commit" {
        $other = Join-Path $script:dir "other.$Ext"
        Write-Lf $other "one`n"
        & git -C $script:dir add -A
        (Invoke-Commit $script:dir).ExitCode | Should -Be 0
        Write-Lf $other "edited`n"
        Write-Lf (Join-Path $script:dir "a.$Ext") "one`n"
        & git -C $script:dir add -- "a.$Ext"

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        [System.IO.File]::ReadAllText($other) | Should -BeExactly "edited`n"
    }

    It "stops a commit by path that formatting changed, then commits it cleanly" {
        $path = Join-Path $script:dir "a.$Ext"
        Write-Lf $path "one`n"
        & git -C $script:dir add -A
        (Invoke-Commit $script:dir).ExitCode | Should -Be 0
        # Formats once only, as a real formatter does; the default stub appends on every run.
        $stub = if ($Ext -eq "cs") { ".git/bin/dotnet" } else { "node_modules/.bin/prettier" }
        Write-Lf (Join-Path $script:dir $stub) "#!/bin/sh`n[ `"`$1`" = tool ] && exit 0`nfor f in `"`$@`"; do [ -f `"`$f`" ] && printf 'formatted\n' >`"`$f`"; done; exit 0`n"
        Write-Lf $path "edited`n"

        $first = Invoke-Commit $script:dir -Paths "a.$Ext"
        $second = Invoke-Commit $script:dir -Paths "a.$Ext"

        $first.ExitCode | Should -Not -Be 0
        $first.Output | Should -Match "run the same commit again:\s+a\.$Ext"
        $second.ExitCode | Should -Be 0 -Because $second.Output
        (& git -C $script:dir show "HEAD:a.$Ext") | Should -BeExactly "formatted"
        (& git -C $script:dir status --porcelain) | Should -BeNullOrEmpty
    }

    It "commits a deletion without running the formatter" {
        Write-Lf (Join-Path $script:dir "a.$Ext") "one`n"
        & git -C $script:dir add -A
        (Invoke-Commit $script:dir).ExitCode | Should -Be 0
        Remove-Item (Join-Path $script:dir ".git/tool.log")
        & git -C $script:dir rm -q -- "a.$Ext"

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        Get-ToolLog $script:dir | Should -BeNullOrEmpty
    }

    It "aborts the commit when the formatter fails" {
        $stub = if ($Ext -eq "cs") { ".git/bin/dotnet" } else { "node_modules/.bin/prettier" }
        Write-Lf (Join-Path $script:dir $stub) "#!/bin/sh`n[ `"`$1`" = tool ] && exit 0`nexit 1`n"
        Write-Lf (Join-Path $script:dir "a.$Ext") "one`n"
        & git -C $script:dir add -A

        (Invoke-Commit $script:dir).ExitCode | Should -Not -Be 0
    }

    It "lints a staged workflow and a script with a non-ASCII name" {
        $name = "caf$([char]0xE9)"
        Write-Lf (Join-Path $script:dir ".github/workflows/$name.yaml") "name: x`n"
        Write-Lf (Join-Path $script:dir ".github/scripts/$name.sh") "#!/bin/sh`n"
        & git -C $script:dir add -A

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $log = (Get-ToolLog $script:dir) -join "`n"
        $log | Should -Match "actionlint .*\.yaml"
        $log | Should -Match "shellcheck .*\.sh"
    }
}

Describe "docs reminder: <Name>" -ForEach @(
    @{ Name = "starter (.NET)"; Hook = "starter/.githooks/pre-commit"; Config = "global.json" }
    @{ Name = "starter-js"; Hook = "starter-js/.githooks/pre-commit"; Config = "package.json" }
) {
    BeforeEach {
        $script:dir = New-HookRepo $Hook
        Add-Stubs $script:dir
        Write-Lf (Join-Path $script:dir "src/old/a.txt") "one`n"
        Write-Lf (Join-Path $script:dir "README.md") "one`n"
        & git -C $script:dir add -A
        (Invoke-Commit $script:dir).ExitCode | Should -Be 0
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "warns without blocking when a commit <Case> and stages no doc" -ForEach @(
        @{ Case = "adds a source directory"; Path = "src/new/b.txt"; Reason = "new directory src/new" }
        @{ Case = "removes a source directory"; Path = $null; Reason = "removed directory src/old" }
        @{ Case = "changes tooling"; Path = "<config>"; Reason = "tooling change" }
    ) {
        if ($Path) {
            Write-Lf (Join-Path $script:dir $Path.Replace("<config>", $Config)) "{}`n"
        } else {
            Remove-Item (Join-Path $script:dir "src/old") -Recurse
        }
        & git -C $script:dir add -A

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "warning: $Reason"
    }

    It "stays quiet when <Case>" -ForEach @(
        @{ Case = "a doc is staged too"; Files = @("src/new/b.txt", "README.md") }
        @{ Case = "the project's shape is unchanged"; Files = @("src/old/b.txt") }
    ) {
        $Files | ForEach-Object { Write-Lf (Join-Path $script:dir $_) "two`n" }
        & git -C $script:dir add -A

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Not -Match "warning:"
    }
}

Describe "pre-push hook: starter (.NET)" {
    BeforeEach {
        $script:dir = New-HookRepo "starter/.githooks/pre-commit"
        $hook = [System.IO.File]::ReadAllText((Join-Path $script:RepoRoot "starter/.githooks/pre-push"))
        $hookPath = Join-Path $script:dir ".git/test-hooks/pre-push"
        Write-Lf $hookPath $hook.Replace("{{PROJECT_NAME}}", "Demo")
        # Logs what is on disk where the tests run, and fails when the source says so.
        $log = (Join-Path $script:dir ".git/tool.log").Replace("\", "/")
        $stub = Join-Path $script:dir ".git/bin/dotnet"
        Write-Lf $stub "#!/bin/sh`necho `"`$* : `$(cat src/a.txt) : `$(ls src | tr '\n' ' ')`" >>'$log'`n! grep -q broken src/a.txt`n"
        if (-not $IsWindows) { & chmod +x $hookPath $stub }
        $script:remote = "$($script:dir)-remote"
        & git init -q --bare $script:remote
        & git -C $script:dir remote add origin $script:remote
        Write-Lf (Join-Path $script:dir "src/a.txt") "committed`n"
        & git -C $script:dir add -A
        & git -C $script:dir commit -q --no-verify -m "test: one"

        function Invoke-Push([string] $Dir) {
            $savedPath = $env:PATH
            $env:PATH = (Join-Path $Dir ".git/bin") + [System.IO.Path]::PathSeparator + $env:PATH
            try {
                $output = & git -C $Dir push origin HEAD:refs/heads/topic 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
            } finally {
                $env:PATH = $savedPath
            }
        }
    }
    AfterEach { Remove-Item $script:dir, $script:remote -Recurse -Force -ErrorAction SilentlyContinue }

    It "tests the pushed commit, not the working tree" {
        Write-Lf (Join-Path $script:dir "src/a.txt") "uncommitted`n"
        Write-Lf (Join-Path $script:dir "src/untracked.txt") "x`n"

        $r = Invoke-Push $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        Get-ToolLog $script:dir | Should -BeExactly "test Demo.slnx --configuration Release : committed : a.txt "
    }

    It "refuses a broken commit that the working tree has fixed, and cleans up" {
        Write-Lf (Join-Path $script:dir "src/a.txt") "broken`n"
        & git -C $script:dir commit -qa --no-verify -m "test: two"
        Write-Lf (Join-Path $script:dir "src/a.txt") "fixed`n"

        $r = Invoke-Push $script:dir

        $r.ExitCode | Should -Not -Be 0
        @(& git -C $script:dir worktree list).Count | Should -Be 1
    }

    It "skips the suite when only docs are pushed" {
        (Invoke-Push $script:dir).ExitCode | Should -Be 0
        Remove-Item (Join-Path $script:dir ".git/tool.log")
        Write-Lf (Join-Path $script:dir "README.md") "docs`n"
        & git -C $script:dir add -- README.md
        & git -C $script:dir commit -q --no-verify -m "docs: readme"

        $r = Invoke-Push $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "docs-only push"
        Get-ToolLog $script:dir | Should -BeNullOrEmpty
    }
}

Describe "pre-push hook: which pushes run the checks (<Name>)" -ForEach @(
    @{ Name = "starter"; Hook = "starter/.githooks/pre-push"; Tool = "dotnet" }
    @{ Name = "starter-js"; Hook = "starter-js/.githooks/pre-push"; Tool = "npm" }
) {
    BeforeEach {
        $script:dir = New-HookRepo $Hook
        Move-Item (Join-Path $script:dir ".git/test-hooks/pre-commit") (Join-Path $script:dir ".git/test-hooks/pre-push")
        $script:log = Join-Path $script:dir ".git/tool.log"
        $stub = Join-Path $script:dir ".git/bin/$Tool"
        Write-Lf $stub "#!/bin/sh`necho `"`$*`" >>'$($script:log.Replace("\", "/"))'`n"
        if (-not $IsWindows) { & chmod +x $stub }
        # `git remote add` sets no refs/remotes/origin/HEAD, unlike a clone.
        $script:remote = "$($script:dir)-remote"
        & git init -q --bare $script:remote
        & git -C $script:dir remote add origin $script:remote
        Write-Lf (Join-Path $script:dir "src/a.txt") "one`n"
        & git -C $script:dir add -A
        & git -C $script:dir commit -q --no-verify -m "test: one"
        & git -C $script:dir push -q --no-verify origin HEAD:refs/heads/main

        function Push-File([string] $Path) {
            Write-Lf (Join-Path $script:dir $Path) "two`n"
            & git -C $script:dir add -A
            & git -C $script:dir commit -q --no-verify -m "test: two"
            $savedPath = $env:PATH
            $env:PATH = (Join-Path $script:dir ".git/bin") + [System.IO.Path]::PathSeparator + $env:PATH
            try {
                $output = & git -C $script:dir push origin HEAD:refs/heads/topic 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
            } finally {
                $env:PATH = $savedPath
            }
        }
    }
    AfterEach { Remove-Item $script:dir, $script:remote -Recurse -Force -ErrorAction SilentlyContinue }

    It "skips a new docs-only branch when the remote has no HEAD ref" {
        $r = Push-File "README.md"

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "docs-only push"
        Get-ToolLog $script:dir | Should -BeNullOrEmpty
    }

    It "runs the checks when the only changed source file has a non-ASCII name" {
        # With a HEAD ref, as in a clone, the hook compares with main and not with the empty tree.
        & git -C $script:dir remote set-head origin main

        $r = Push-File "src/caf$([char]0xE9).txt"

        $r.ExitCode | Should -Be 0 -Because $r.Output
        Get-ToolLog $script:dir | Should -Not -BeNullOrEmpty
    }
}

Describe "pre-push hook: a branch deletion (<Name>)" -ForEach @(
    @{ Name = "starter"; Hook = "starter/.githooks/pre-push" }
    @{ Name = "starter-js"; Hook = "starter-js/.githooks/pre-push" }
) {
    BeforeAll {
        $script:dir = New-HookRepo $Hook
        $script:zero = "0" * 40
        # New-HookRepo installs the hook as pre-commit; this one runs under its own name.
        Move-Item (Join-Path $script:dir ".git/test-hooks/pre-commit") (Join-Path $script:dir ".git/test-hooks/pre-push")
        & git -C $script:dir commit -q --allow-empty --no-verify -m "test: one"
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "runs no checks when every ref is a deletion" {
        Push-Location $script:dir
        try {
            $refs = "(delete) $script:zero refs/heads/a $('a' * 40)`n(delete) $script:zero refs/heads/b $('b' * 40)`n"
            # From a file: a PowerShell pipe would add a CRLF line that git never sends.
            Write-Lf (Join-Path $script:dir ".git/refs-in") $refs
            $output = & sh -c 'sh .git/test-hooks/pre-push origin < .git/refs-in' 2>&1 | Out-String
            $code = $LASTEXITCODE
        } finally {
            Pop-Location
        }

        $code | Should -Be 0 -Because $output
        $output | Should -Match "branch deletion only"
        Get-ToolLog $script:dir | Should -BeNullOrEmpty
    }
}

Describe "commit-msg hook" {
    BeforeAll { $script:dir = New-HookRepo "starter/.githooks/pre-commit" }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }
    BeforeEach {
        Write-Lf (Join-Path $script:dir "notes.txt") ([guid]::NewGuid().ToString())
        & git -C $script:dir add -A
    }

    It "rejects <Case>" -ForEach @(
        @{ Case = "a Claude co-author trailer"; Text = "fix: a`n`nCo-Authored-By: Claude Opus <noreply@anthropic.com>" }
        @{ Case = "a generated-with line"; Text = "fix: a`n`n$([char]::ConvertFromUtf32(0x1F916)) Generated with [Claude Code](https://claude.com/claude-code)" }
        @{ Case = "a claude[bot] co-author"; Text = "fix: a`n`nCo-Authored-By: claude[bot] <1+claude[bot]@users.noreply.github.com>" }
        @{ Case = "a session link"; Text = "fix: a`n`nClaude-Session: https://claude.ai/code/session_1" }
        @{ Case = "a trailer on a revert commit"; Text = "Revert `"fix: a`"`n`nCo-Authored-By: Claude <noreply@anthropic.com>" }
    ) {
        $r = Invoke-Commit $script:dir $Text

        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "default tool attribution"
    }

    It "accepts <Case>" -ForEach @(
        @{ Case = "the project attribution line"; Text = "fix: a`n`n*Created by Farooq et Machina<sup>TM</sup>*" }
        @{ Case = "a human co-author"; Text = "fix: a`n`nCo-Authored-By: Ada <ada@example.com>" }
        @{ Case = "a human co-author named Claude"; Text = "fix: a`n`nCo-Authored-By: Claude Dupont <claude@example.com>" }
        @{ Case = "a co-author at a domain that only starts like Anthropic's"; Text = "fix: a`n`nCo-Authored-By: Jo <jo@anthropic.community>" }
        @{ Case = "prose that mentions a trailer"; Text = "docs: drop the Co-Authored-By: Claude rule" }
    ) {
        $r = Invoke-Commit $script:dir $Text

        $r.ExitCode | Should -Be 0 -Because $r.Output
    }

    It "still rejects a subject that is not a Conventional Commit" {
        $r = Invoke-Commit $script:dir "update stuff"

        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "Conventional Commits"
    }
}

Describe "Baselines and the commit-msg hook agree on attribution" {
    It "<_> prescribes the project attribution line and no Claude trailer" -ForEach @(
        "CLAUDE-baseline-dotnet.md", "CLAUDE-baseline-js.md"
    ) {
        $text = Get-Content (Join-Path $script:RepoRoot $_) -Raw

        $text | Should -Match ([regex]::Escape($script:Attribution))
        $text | Should -Not -Match "Co-Authored-By: Claude"
    }
}

Describe "pre-commit hook with the real CSharpier" {
    BeforeAll {
        $script:dir = New-HookRepo "starter/.githooks/pre-commit"
        New-Item -ItemType Directory -Path (Join-Path $script:dir ".config") | Out-Null
        Copy-Item (Join-Path $script:RepoRoot "starter/.config/dotnet-tools.json") (Join-Path $script:dir ".config")
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "commits every staged file formatted" {
        "-A", "B", "Caf$([char]0xE9)" | ForEach-Object {
            Write-Lf (Join-Path $script:dir "$_.cs") "class   X{   }`n"
        }
        & git -C $script:dir add -A

        $r = Invoke-Commit $script:dir

        $r.ExitCode | Should -Be 0 -Because $r.Output
        Get-ChildItem $script:dir -Filter *.cs | ForEach-Object {
            Get-Content $_.FullName -Raw | Should -Match "^class X \{ \}"
        }
        (& git -C $script:dir status --porcelain) | Should -BeNullOrEmpty
    }
}
