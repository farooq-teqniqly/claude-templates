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

    function Invoke-Commit([string] $Dir, [string] $Message = "test: commit") {
        $msg = Join-Path $Dir ".git/test-message"
        Write-Lf $msg $Message
        $savedPath = $env:PATH
        $env:PATH = (Join-Path $Dir ".git/bin") + [System.IO.Path]::PathSeparator + $env:PATH
        try {
            $output = & git -C $Dir commit -F $msg 2>&1 | Out-String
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
