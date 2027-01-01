#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Runs the pr-review-loop skill's scripts against a stub gh that serves canned API responses.
# Needs bash, jq and GNU timeout.

BeforeAll {
    $script:Skill = Join-Path (Split-Path $PSScriptRoot -Parent) "starter/.claude/skills/pr-review-loop"
    $script:Sha = "a" * 40

    function Write-Lf([string] $Path, [string] $Text) {
        New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
        [System.IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"))
    }

    # Runs through a git alias, so on Windows this finds Git's bash and not WSL's.
    # A limit in seconds kills a script that hangs, which then exits with 124.
    function Invoke-Script([string] $Name, [string] $Arguments, [int] $LimitSeconds = 0) {
        $savedPath = $env:PATH
        $env:PATH = (Join-Path $script:dir "bin") + [System.IO.Path]::PathSeparator + $env:PATH
        try {
            $path = (Join-Path $script:dir "skill/$Name").Replace("\", "/")
            $limit = if ($LimitSeconds) { "timeout -k 5 $LimitSeconds " } else { "" }
            $output = & git -c "alias.run=!${limit}bash '$path' $Arguments" run 2>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        } finally {
            $env:PATH = $savedPath
        }
    }

    function Set-Response([string] $Name, $Value) {
        Write-Lf (Join-Path $script:dir "api/$Name.json") (ConvertTo-Json -InputObject $Value -Depth 9)
    }

    # Pads a canned response with trailing spaces inside its last line, to an exact size.
    function Expand-Response([string] $Name, [int] $Length) {
        $path = Join-Path $script:dir "api/$Name.json"
        $text = [System.IO.File]::ReadAllText($path).TrimEnd()
        $last = $text.Length - 1
        Write-Lf $path ($text.Substring(0, $last) + (" " * ($Length - $text.Length)) + $text[$last])
    }

    function New-Run([string] $Name, [string] $Status = "completed", $Conclusion = "success") {
        @{ name = $Name; status = $Status; conclusion = $Conclusion }
    }
}

Describe "pr-review-loop scripts" {
    BeforeEach {
        $script:dir = Join-Path ([System.IO.Path]::GetTempPath()) ("loop-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $script:dir | Out-Null
        Copy-Item $script:Skill (Join-Path $script:dir "skill") -Recurse
        $api = (Join-Path $script:dir "api").Replace("\", "/")
        Write-Lf (Join-Path $script:dir "bin/gh") @"
#!/usr/bin/env bash
filter=
while [ `$# -gt 0 ]; do
  case "`$1" in
  --jq) filter=`$2; shift ;;
  user) file=user ;;
  */pulls/*/comments) file=inline ;;
  */pulls/*)
    file=pull
    # A second read of the head sees the push, when a test sets one up.
    if [ -e '$api/pull-read' ] && [ -e '$api/pushed.json' ]; then file=pushed; fi
    touch '$api/pull-read'
    ;;
  */actions/runs*) file=workflows ;;
  */issues/*/comments)
    file=comments
    # comments-<n>.json, when a test sets it up, answers the nth read.
    echo x >>'$api/comment-reads'
    n=`$(wc -l <'$api/comment-reads' | tr -d ' ')
    if [ -e '$api/comments-'"`$n.json" ]; then file=comments-`$n; fi
    ;;
  */check-runs) file=runs ;;
  */statuses) file=statuses ;;
  */commits/*) file=commit ;;
  esac
  shift
done
if [ -n "`$filter" ]; then jq -r "`$filter" '$api'/`$file.json; else cat '$api'/`$file.json; fi
"@
        if (-not $IsWindows) { & chmod +x (Join-Path $script:dir "bin/gh") }

        $qodo = @{ login = "qodo-code-review[bot]"; type = "Bot" }
        $script:assessed = "Assessed commit <a href=`"https://github.com/o/r/commit/$script:Sha`">aaaaaaa</a>"
        Set-Response user @{ login = "me" }
        Set-Response pull @{ head = @{ sha = $script:Sha } }
        Set-Response commit @{ commit = @{ committer = @{ date = "2026-01-01T00:00:00Z" } } }
        Set-Response statuses @()
        Set-Response workflows @{ workflow_runs = @(@{ name = "CI"; status = "completed" }) }
        Set-Response comments @(@{ user = $qodo; updated_at = "2026-01-02T00:00:00Z"; body = "Code Review by Qodo $script:assessed" })
        Set-Response runs @{ check_runs = @(
            (New-Run "build"), (New-Run "sonarqube-analysis"),
            (New-Run "SonarCloud Code Analysis"), (New-Run "GitGuardian Security Checks")) }
        Set-Response inline @(
            @{ id = 1; user = $qodo; path = "a.js"; line = 3; in_reply_to_id = $null; body = "<b>Open</b> finding: a &lt; b" }
            @{ id = 2; user = $qodo; path = "b.js"; line = 4; in_reply_to_id = $null; body = "Answered finding" }
            @{ id = 3; user = @{ login = "me"; type = "User" }; path = "b.js"; line = 4; in_reply_to_id = 2; body = "Fixed" })
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "stops waiting once every reviewer and check has reported" {
        $r = Invoke-Script "wait-for-bots.sh" "7 30 0"

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "Everything has reported"
    }

    # In Git Bash a here-string hangs on 65,536 to about 65,660 characters. The next test only
    # catches one on Windows; this one also does in CI, which runs on Linux.
    It "uses no here-string in <_>" -ForEach "wait-for-bots.sh", "bot-findings.sh" {
        Get-Content (Join-Path $script:Skill $_) -Raw | Should -Not -Match '<<<'
    }

    It "finishes when the <Response> response is just over 64 KB" -ForEach @(
        @{ Response = "comments" }, @{ Response = "workflows" }, @{ Response = "runs" }, @{ Response = "statuses" }
    ) {
        Expand-Response $Response 65600

        $r = Invoke-Script "wait-for-bots.sh" "7 30 0" -LimitSeconds 60

        $r.ExitCode | Should -Be 0 -Because "124 means it hung. Output: $($r.Output)"
        $r.Output | Should -Match "Everything has reported"
    }

    It "does not report an all-clear when jq fails on the <Response> response" -ForEach @(
        @{ Response = "comments" }, @{ Response = "workflows" }, @{ Response = "runs" }, @{ Response = "statuses" }
    ) {
        Write-Lf (Join-Path $script:dir "api/$Response.json") "not json"

        $r = Invoke-Script "wait-for-bots.sh" "7 0 0"

        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "a GitHub read failed"
    }

    It "names what is missing on timeout: <Case>" -ForEach @(
        @{ Case = "a check still running"; Missing = "check build: in_progress"; Setup = {
            Set-Response runs @{ check_runs = @((New-Run "build" "in_progress" $null), (New-Run "sonarqube-analysis" "completed" "skipped"), (New-Run "GitGuardian Security Checks")) } } }
        @{ Case = "Qodo has not assessed the head commit"; Missing = "Qodo assessment"; Setup = {
            Set-Response comments @(@{ user = @{ login = "qodo-code-review[bot]"; type = "Bot" }; body = "Code Review by Qodo" }) } }
        @{ Case = "SonarCloud has not posted its result"; Missing = "SonarCloud Code Analysis: not started"; Setup = {
            Set-Response runs @{ check_runs = @((New-Run "sonarqube-analysis"), (New-Run "GitGuardian Security Checks")) } } }
        @{ Case = "Qodo is still reviewing"; Missing = "Qodo review still running"; Setup = {
            $qodo = @{ login = "qodo-code-review[bot]"; type = "Bot" }
            Set-Response comments @(
                @{ user = $qodo; body = "Code Review by Qodo $script:assessed" }
                @{ user = $qodo; body = "`n<h3>Qodo is busy working</h3>" }) } }
        @{ Case = "no workflow has started"; Missing = "no workflow run has started"; Setup = {
            Set-Response workflows @{ workflow_runs = @() } } }
        @{ Case = "a workflow has jobs still to create"; Missing = "workflow CI: in_progress"; Setup = {
            Set-Response workflows @{ workflow_runs = @(@{ name = "CI"; status = "in_progress" }) } } }
    ) {
        & $Setup

        $r = Invoke-Script "wait-for-bots.sh" "7 0 0"

        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match $Missing
        $r.Output | Should -Match "reviewers\.txt"
    }

    It "needs two all-clears in a row, so a busy comment in between restarts the count" {
        $qodo = @{ login = "qodo-code-review[bot]"; type = "Bot" }
        Set-Response "comments-2" @(
            @{ user = $qodo; body = "Code Review by Qodo $script:assessed" }
            @{ user = $qodo; body = "`n<h3>Qodo is busy working</h3>" })

        $r = Invoke-Script "wait-for-bots.sh" "7 30 0"

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "at $script:Sha"
        @(Get-Content (Join-Path $script:dir "api/comment-reads")) | Should -HaveCount 4
    }

    It "confirms a first all-clear that comes at the timeout with one extra poll" {
        $r = Invoke-Script "wait-for-bots.sh" "7 0 0"

        $r.ExitCode | Should -Be 0 -Because $r.Output
        @(Get-Content (Join-Path $script:dir "api/comment-reads")) | Should -HaveCount 2
    }

    It "times out when the extra poll is not clear" {
        Set-Response "comments-2" @(
            @{ user = @{ login = "qodo-code-review[bot]"; type = "Bot" }; body = "Code Review by Qodo $script:assessed" }
            @{ user = @{ login = "qodo-code-review[bot]"; type = "Bot" }; body = "`n<h3>Qodo is busy working</h3>" })

        $r = Invoke-Script "wait-for-bots.sh" "7 0 0"

        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "Qodo review still running"
        @(Get-Content (Join-Path $script:dir "api/comment-reads")) | Should -HaveCount 2
    }

    It "times out when the timeout has a leading zero" {
        Set-Response runs @{ check_runs = @((New-Run "build" "in_progress" $null)) }

        $r = Invoke-Script "wait-for-bots.sh" "7 08 1" -LimitSeconds 60

        $r.ExitCode | Should -Be 1 -Because "124 means it never timed out. Output: $($r.Output)"
        $r.Output | Should -Match "check build: in_progress"
    }

    It "rejects the timeout <_>" -ForEach "8m", "-1", "9223372036854775808" {
        $r = Invoke-Script "wait-for-bots.sh" "7 $_ 0" -LimitSeconds 60

        $r.ExitCode | Should -Be 2
        $r.Output | Should -Match "must be a whole number"
    }

    It "leaves room for the extra poll within the shell timeout that SKILL.md gives" {
        $text = Get-Content (Join-Path $script:Skill "wait-for-bots.sh") -Raw
        $timeout = [int][regex]::Match($text, '(?m)^timeout="\$\{2:-(\d+)\}"').Groups[1].Value
        $interval = [int][regex]::Match($text, '(?m)^interval="\$\{3:-(\d+)\}"').Groups[1].Value
        $skill = Get-Content (Join-Path $script:Skill "SKILL.md") -Raw
        $shell = 60 * [int][regex]::Match($skill, 'a (\d+)-minute timeout').Groups[1].Value

        $timeout | Should -BeGreaterThan 0
        $interval | Should -BeGreaterThan 0
        # The last check before the deadline sleeps, polls, sleeps and polls again. Allow each
        # poll 30 seconds of GitHub reads.
        $timeout + 2 * ($interval + 30) | Should -BeLessOrEqual $shell
    }

    It "accepts a finished review that quotes the busy heading" {
        Set-Response comments @(@{ user = @{ login = "qodo-code-review[bot]"; type = "Bot" }
                body = "Code Review by Qodo $script:assessed`n> <h3>Qodo is busy working</h3>" })

        $r = Invoke-Script "wait-for-bots.sh" "7 30 0"

        $r.ExitCode | Should -Be 0 -Because $r.Output
    }

    It "does not wait for a reviewer that is not in reviewers.txt" {
        Write-Lf (Join-Path $script:dir "skill/reviewers.txt") "# none yet`n"
        Set-Response comments @()
        Set-Response runs @{ check_runs = @((New-Run "build"), (New-Run "sonarqube-analysis")) }

        $r = Invoke-Script "wait-for-bots.sh" "7 30 0"

        $r.ExitCode | Should -Be 0 -Because $r.Output
    }

    It "lists only unanswered findings, as plain text" {
        $r = Invoke-Script "bot-findings.sh" "7"

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "a\.js:3 \(comment 1\)"
        $r.Output | Should -Match "Open finding: a < b"
        $r.Output | Should -Not -Match "Answered finding"
        $r.Output | Should -Match "build\s+completed\s+success"
    }

    It "lists a reviewer's follow-up to an answered thread, with the id to reply to" {
        $qodo = @{ login = "qodo-code-review[bot]"; type = "Bot" }
        Set-Response inline @(
            @{ id = 2; user = $qodo; path = "b.js"; line = 4; in_reply_to_id = $null; body = "Answered finding" }
            @{ id = 3; user = @{ login = "me"; type = "User" }; path = "b.js"; line = 4; in_reply_to_id = 2; body = "Fixed" }
            @{ id = 4; user = $qodo; path = "b.js"; line = 4; in_reply_to_id = 2; body = "Still broken" })

        $r = Invoke-Script "bot-findings.sh" "7"

        $r.Output | Should -Match "b\.js:4 \(comment 2\)\s+Still broken"
        $r.Output | Should -Not -Match "Answered finding"
    }

    It "fails when a push lands while it reads the inline comments" {
        # The stub serves the pushed head from the second read on.
        Set-Response pushed @{ head = @{ sha = "b" * 40 } }
        $gh = Join-Path $script:dir "bin/gh"
        $text = [System.IO.File]::ReadAllText($gh).Replace("file=inline ;;", "file=inline; touch '$((Join-Path $script:dir "api").Replace("\", "/"))/pull-read' ;;")
        Write-Lf $gh $text

        $r = Invoke-Script "bot-findings.sh" "7"

        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "STALE: the head moved"
    }

    It "fails when a push lands while it reads" {
        Set-Response pushed @{ head = @{ sha = "b" * 40 } }

        $r = Invoke-Script "bot-findings.sh" "7"

        $r.ExitCode | Should -Be 1
        $r.Output | Should -Match "STALE: the head moved"
    }
}
