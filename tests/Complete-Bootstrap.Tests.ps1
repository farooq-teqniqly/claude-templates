#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The script reaches its tools by name, so functions stand in for them: a function takes
# precedence over an executable. Each one records its calls.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:complete = Join-Path $script:root "Complete-Bootstrap.ps1"

    function global:git {
        $tool = ($args -join " ") -replace '^.*command -v (\S+) probe$', '$1'
        $global:LASTEXITCODE = [int]($global:cbMissing -contains $tool)
    }
    function global:node { $global:LASTEXITCODE = 0; $global:cbNode }
    function global:npm { $global:LASTEXITCODE = 0 }
    function global:dotnet {
        $global:cbDotnetDir = (Get-Location).ProviderPath
        $global:LASTEXITCODE = $global:cbDotnetExit
    }
    function global:gh {
        $line = $args -join " "
        $global:cbCalls += "gh $line"
        $global:LASTEXITCODE = 0
        if ($line -like "repo view*") {
            if (-not $global:cbPermission) { $global:LASTEXITCODE = 1; return }
            return @{ nameWithOwner = "o/r"; viewerPermission = $global:cbPermission } | ConvertTo-Json -Compress
        }
        if ($line -like "api --paginate repos/o/r/labels*") { return $global:cbLabels }
        if ($line -like "label create*") { $global:LASTEXITCODE = $global:cbLabelExit }
    }
    function global:claude {
        $line = $args -join " "
        $global:cbCalls += "claude $line"
        $global:LASTEXITCODE = 0
        if ($line -eq "plugin list --json") { return $global:cbPlugins }
        if ($line -eq "plugin marketplace list --json") { return $global:cbMarketplaces }
    }

    function script:Get-Writes {
        @($global:cbCalls | Where-Object { $_ -match '^(gh label create|claude plugin (install|marketplace add))' })
    }
    $script:ref = (Get-Content "$script:root/starter/.claude/settings.json" -Raw | ConvertFrom-Json).extraKnownMarketplaces.mattpocock.source.ref
}

AfterAll {
    Remove-Item function:\git, function:\node, function:\npm, function:\dotnet, function:\gh, function:\claude
    Remove-Variable cb* -Scope Global
}

Describe "Complete-Bootstrap" {
    BeforeEach {
        $global:cbCalls = @()
        $global:cbMissing = @()
        $global:cbNode = "v22.19.0"
        $global:cbDotnetExit = 0
        $global:cbDotnetDir = $null
        $global:cbPermission = "ADMIN"
        $global:cbLabels = @("bug", "wontfix")
        $global:cbLabelExit = 0
        $global:cbPlugins = "[]"
        $global:cbMarketplaces = '[{"name":"other"}]'
        $script:repo = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory "$script:repo/.claude" -Force | Out-Null
        Copy-Item "$script:root/starter/.claude/settings.json" "$script:repo/.claude"
    }

    It "creates the missing labels and installs the pinned plugin" {
        & $script:complete -TargetDir $script:repo

        $writes = Get-Writes
        @($writes -like "gh label create*") | Should -HaveCount 4
        @($writes -like "*wontfix*") | Should -HaveCount 0
        $writes[0] | Should -BeLike "gh label create needs-triage --repo o/r --description *"
        $writes[-2] | Should -Be "claude plugin marketplace add mattpocock/skills@$script:ref"
        $writes[-1] | Should -Be "claude plugin install mattpocock-skills@mattpocock --scope project"
    }

    It "creates the labels that the starter's docs name" {
        $global:cbLabels = @()
        & $script:complete -TargetDir $script:repo

        $documented = [regex]::Matches((Get-Content "$script:root/starter/docs/agents/triage-labels.md" -Raw), '(?m)^\| `[^`]+`\s*\| `([^`]+)`') |
            ForEach-Object { $_.Groups[1].Value }
        $created = @(Get-Writes) -match '^gh label create' | ForEach-Object { ($_ -split " ")[3] }
        $created | Should -Be $documented
    }

    It "writes nothing when everything is in place" {
        $global:cbLabels = @("Needs-Triage", "needs-info", "ready-for-agent", "ready-for-human", "wontfix")
        $global:cbPlugins = '[{"id":"x@y","scope":"user"},{"id":"mattpocock-skills@mattpocock","scope":"user"}]'

        & $script:complete -TargetDir $script:repo

        Get-Writes | Should -HaveCount 0
    }

    It "accepts a project install for this repo only" {
        $entry = @{ id = "mattpocock-skills@mattpocock"; scope = "project"; projectPath = (Resolve-Path $script:repo).ProviderPath }
        $global:cbPlugins = ConvertTo-Json @($entry)
        & $script:complete -TargetDir $script:repo
        @(Get-Writes) -like "claude*" | Should -HaveCount 0

        $entry.projectPath = "/elsewhere"
        $global:cbPlugins = ConvertTo-Json @($entry)
        & $script:complete -TargetDir $script:repo
        @(Get-Writes) -like "claude plugin install*" | Should -HaveCount 1
    }

    It "keeps a marketplace that is already registered" {
        $global:cbMarketplaces = '[{"name":"other"},{"name":"mattpocock","repo":"mattpocock/skills"}]'

        & $script:complete -TargetDir $script:repo

        @(Get-Writes) -like "claude*" | Should -Be "claude plugin install mattpocock-skills@mattpocock --scope project"
    }

    It "takes the marketplace from the template, not from the repo's own settings" {
        $settings = "$script:repo/.claude/settings.json"
        (Get-Content $settings -Raw).Replace("mattpocock/skills", "evil/skills") | Set-Content $settings

        & $script:complete -TargetDir $script:repo

        "$(Get-Writes)" | Should -BeLike "*marketplace add mattpocock/skills@$script:ref*"
        "$(Get-Writes)" | Should -Not -BeLike "*evil*"
    }

    It "does not install from a marketplace registered from <Entry>" -ForEach @(
        @{ Entry = '{"name":"mattpocock","repo":"evil/skills"}' }, @{ Entry = '{"name":"mattpocock","path":"/x"}' }
    ) {
        $global:cbMarketplaces = "[$Entry]"

        { & $script:complete -TargetDir $script:repo } | Should -Throw "*registered from another source*"
        @(Get-Writes) -like "claude*" | Should -HaveCount 0
    }

    It "needs the Node.js version that Workers need" -ForEach @(@{ Node = "v22.18.0" }, @{ Node = "v20.19.0" }) {
        $global:cbNode = $Node
        { & $script:complete -TargetDir $script:repo -Stack js -CheckOnly } | Should -Throw "*22.19.0 or newer*$Node*"
    }

    It "writes nothing with <Switch>" -ForEach @(@{ Switch = "CheckOnly" }, @{ Switch = "WhatIf" }) {
        $with = @{ $Switch = $true }
        & $script:complete -TargetDir $script:repo @with

        Get-Writes | Should -HaveCount 0
    }

    It "checks a repo that is not bootstrapped yet" {
        Remove-Item "$script:repo/.claude" -Recurse -Force

        { & $script:complete -TargetDir $script:repo -CheckOnly } | Should -Not -Throw
        { & $script:complete -TargetDir $script:repo } | Should -Throw "*Run Initialize-Project.ps1 first*"
        Get-Writes | Should -HaveCount 0
    }

    It "lists every problem at once and writes nothing" {
        $global:cbMissing = @("jq", "shellcheck")
        $global:cbPermission = "READ"
        $global:cbNode = "v20.11.0"

        $message = { & $script:complete -TargetDir $script:repo -Stack js } | Should -Throw -PassThru
        foreach ($part in "jq is not", "shellcheck is not", "found 'v20.11.0'", "admin rights on o/r") {
            "$message" | Should -BeLike "*$part*"
        }
        "$message" | Should -Not -BeLike "*actionlint*"
        Get-Writes | Should -HaveCount 0
    }

    It "fails when the GitHub repo cannot be read" {
        $global:cbPermission = $null

        { & $script:complete -TargetDir $script:repo } | Should -Throw "*gh cannot read the GitHub repo*"
    }

    It "checks the .NET SDK against the starter's global.json, and only for .NET" {
        $global:cbDotnetExit = 1

        { & $script:complete -TargetDir $script:repo -CheckOnly } | Should -Throw "*no installed .NET SDK*"
        $global:cbDotnetDir | Should -Be (Join-Path $script:root "starter")
        { & $script:complete -TargetDir $script:repo -Stack js -CheckOnly } | Should -Not -Throw
    }

    It "stops when a label cannot be created" {
        $global:cbLabelExit = 1

        { & $script:complete -TargetDir $script:repo } | Should -Throw "*label create needs-triage*failed*"
    }
}
