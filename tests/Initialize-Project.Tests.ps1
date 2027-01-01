#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeDiscovery {
    $ddd = @{
        Projects = @(
            "src/Demo.Domain", "src/Demo.Application", "src/Demo.Infrastructure",
            "tests/Demo.Domain.Tests", "tests/Demo.Application.Tests",
            "tests/Demo.Infrastructure.Tests", "tests/Demo.ArchitectureTests"
        )
        References = @{
            "src/Demo.Application" = @("Demo.Domain")
            "src/Demo.Infrastructure" = @("Demo.Application")
            "tests/Demo.Domain.Tests" = @("Demo.Domain")
            "tests/Demo.Application.Tests" = @("Demo.Application")
            "tests/Demo.Infrastructure.Tests" = @("Demo.Infrastructure")
            "tests/Demo.ArchitectureTests" = @("Demo.Domain", "Demo.Application", "Demo.Infrastructure")
        }
        Pins = @("TngTech.ArchUnitNET", "TngTech.ArchUnitNET.xUnitV3")
    }
    $none = @{
        Projects = @("src/Demo", "tests/Demo.Tests")
        References = @{ "tests/Demo.Tests" = @("Demo") }
        Pins = @()
    }

    # One row per flag permutation; a new flag only needs one more row.
    $permutations = @(
        @{ Name = "no flags"; Flags = @(); Layout = $none }
        @{ Name = "-IncludeDdd"; Flags = @("-IncludeDdd"); Layout = $ddd }
    )
}

BeforeAll {
    $script:ScriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) "Initialize-Project.ps1"

    function Invoke-Init([string] $Dir, [string[]] $Flags) {
        # Child process: the script calls `exit` on bad input and mutates the location.
        $initArgs = @("-NoProfile", "-File", $script:ScriptPath, "-TargetDir", $Dir, "-ProjectName", "Demo") + $Flags
        $output = & pwsh @initArgs 2>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    # Content hash of every file outside bin/obj, to prove a re-run changes nothing.
    function Get-Snapshot([string] $Dir) {
        Get-ChildItem $Dir -Recurse -File -Force |
            Where-Object { $_.FullName -notmatch '[\\/](bin|obj|\.git)[\\/]' } |
            Sort-Object FullName |
            ForEach-Object { "{0}|{1}" -f $_.FullName.Substring($Dir.Length), (Get-FileHash $_.FullName).Hash }
    }

    function New-TempDir {
        $d = Join-Path ([System.IO.Path]::GetTempPath()) ("init-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $d | Out-Null
        (Resolve-Path $d).Path
    }
}

Describe "Initialize-Project.ps1 with <Name>" -ForEach $permutations {
    BeforeAll {
        $script:dir = New-TempDir
        $script:first = Invoke-Init $script:dir $Flags
        $script:snapshot = Get-Snapshot $script:dir
        $script:second = Invoke-Init $script:dir $Flags
        $script:slnx = [xml](Get-Content (Join-Path $script:dir "Demo.slnx") -Raw)
        $script:props = Get-Content (Join-Path $script:dir "Directory.Packages.props") -Raw
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "exits successfully" {
        $script:first.ExitCode | Should -Be 0
    }

    It "creates <_> and lists it in the .slnx" -ForEach $Layout.Projects {
        $name = Split-Path $_ -Leaf
        (Join-Path $script:dir "$_/$name.csproj") | Should -Exist
        $paths = @($script:slnx.SelectNodes("//Project") | ForEach-Object { $_.GetAttribute("Path") })
        $paths | Should -Contain "$_/$name.csproj"
    }

    # One It per permutation (no -ForEach over possibly-empty collections: Pester 5.7.1 has no
    # -AllowNullOrEmptyForEach and fails discovery on an empty -ForEach).
    It "references exactly the expected projects" {
        foreach ($key in $Layout.References.Keys) {
            $name = Split-Path $key -Leaf
            $proj = [xml](Get-Content (Join-Path $script:dir "$key/$name.csproj") -Raw)
            $refs = @($proj.SelectNodes("//ProjectReference") | ForEach-Object { ($_.GetAttribute("Include") -split '[\\/]')[-1] })
            $refs | Should -Be @($Layout.References[$key] | ForEach-Object { "$_.csproj" }) -Because $key
        }
    }

    It "pins the expected packages in Directory.Packages.props" {
        foreach ($pin in $Layout.Pins) {
            $script:props | Should -Match ([regex]::Escape("Include=`"$pin`"")) -Because $pin
        }
    }

    It "leaves no Version attribute on any PackageReference" {
        $withVersion = Get-ChildItem $script:dir -Recurse -Filter *.csproj |
            Where-Object { $_.FullName -notmatch '[\\/](bin|obj)[\\/]' } |
            Where-Object { ([xml](Get-Content $_.FullName -Raw)).SelectNodes("//PackageReference[@Version]").Count -gt 0 }
        @($withVersion) | Should -BeNullOrEmpty
    }

    It "restores and builds without errors or NuGet CPM warnings" {
        $out = & dotnet build (Join-Path $script:dir "Demo.slnx") 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $out
        $out | Should -Not -Match "NU1008|NU1009|NU1506"
    }

    It "makes no changes on a second run and reports what was skipped" {
        $script:second.ExitCode | Should -Be 0
        $script:second.Output | Should -Match "Copied 0 file"
        $script:second.Output | Should -Match "Skipped \d+ existing"
        # The snapshot excludes bin/obj, so the build above does not disturb it.
        (Get-Snapshot $script:dir) | Should -Be $script:snapshot
    }
}

Describe "Initialize-Project.ps1 skills setup for <Name>" -ForEach @(
    @{ Name = ".NET"; Flags = @() }
    @{ Name = "-Stack js"; Flags = @("-Stack", "js", "-AppType", "api") }
) {
    BeforeAll {
        $script:dir = New-TempDir
        $script:result = Invoke-Init $script:dir $Flags
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "enables the mattpocock-skills plugin from a pinned marketplace" {
        $script:result.ExitCode | Should -Be 0 -Because $script:result.Output
        $settings = Get-Content (Join-Path $script:dir ".claude/settings.json") -Raw | ConvertFrom-Json
        $settings.enabledPlugins."mattpocock-skills@mattpocock" | Should -BeTrue
        $settings.extraKnownMarketplaces.mattpocock.source.repo | Should -Be "mattpocock/skills"
        $settings.extraKnownMarketplaces.mattpocock.source.ref | Should -Match "^[0-9a-f]{40}$"
    }

    It "points CLAUDE.md at agent docs that exist" {
        $claude = Get-Content (Join-Path $script:dir "CLAUDE.md") -Raw
        $claude | Should -Match "(?m)^## Agent skills$"
        $links = [regex]::Matches($claude, "docs/agents/[a-z-]+\.md") | ForEach-Object { $_.Value }
        $links | Should -HaveCount 3
        $links | ForEach-Object { Join-Path $script:dir $_ | Should -Exist }
    }

    It "scaffolds Markdown that passes its own docs-lint workflow" {
        $workflow = Get-Content (Join-Path $script:dir ".github/workflows/docs-lint.yaml") -Raw
        $version = [regex]::Match($workflow, 'MARKDOWNLINT_CLI2_VERSION: "([\d.]+)"').Groups[1].Value
        Push-Location $script:dir
        try {
            $out = & npx --yes "markdownlint-cli2@$version" 2>&1 | Out-String
        } finally {
            Pop-Location
        }

        $LASTEXITCODE | Should -Be 0 -Because $out
        $out | Should -Match "Linting: 7 files" -Because "CLAUDE.md, the baseline, the review skill, the Copilot instructions and docs/agents are covered"
        $workflow | Should -Match "(?m)^        run: markdownlint-cli2$" -Because "CI must run the same command"
    }

    It "ships nothing from OpenSpec" {
        Get-ChildItem $script:dir -Recurse -File -Force |
            Where-Object { $_.FullName -notmatch '[\\/](node_modules|bin|obj|\.git)[\\/]' } |
            Select-String -Pattern "openspec|opsx" -List | Should -BeNullOrEmpty
    }
}

Describe "markdownlint-cli2 version" {
    It "is the same in the workflows and the documented commands" {
        $root = Split-Path $script:ScriptPath -Parent
        $files = "README.md", "CLAUDE-baseline-dotnet.md", "CLAUDE-baseline-js.md",
            ".github/workflows/docs-lint.yaml", "starter/.github/workflows/docs-lint.yaml"

        $versions = $files | ForEach-Object {
            $found = [regex]::Match((Get-Content (Join-Path $root $_) -Raw), '(?:markdownlint-cli2@|MARKDOWNLINT_CLI2_VERSION: ")(\d+\.\d+\.\d+)')
            $found.Success | Should -BeTrue -Because "$_ names a version"
            $found.Groups[1].Value
        }

        @($versions | Select-Object -Unique).Count | Should -Be 1
    }
}

Describe "Initialize-Project.ps1 with a pre-existing .claude/settings.json" {
    BeforeAll {
        $script:dir = New-TempDir
        $script:settingsPath = Join-Path $script:dir ".claude/settings.json"
        New-Item -ItemType Directory -Path (Split-Path $script:settingsPath -Parent) -Force | Out-Null
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "keeps the file and <Case>" -ForEach @(
        @{ Case = "says how to enable the plugin when it is missing"; Json = '{ "permissions": {} }'; Hint = $true }
        @{ Case = "gives no hint when the plugin is listed"; Json = '{ "enabledPlugins": { "mattpocock-skills@mattpocock": true } }'; Hint = $false }
    ) {
        [System.IO.File]::WriteAllText($script:settingsPath, $Json)

        $result = Invoke-Init $script:dir @()

        $result.ExitCode | Should -Be 0 -Because $result.Output
        [System.IO.File]::ReadAllText($script:settingsPath) | Should -Be $Json
        ($result.Output -match "extraKnownMarketplaces") | Should -Be $Hint
    }
}

Describe "Initialize-Project.ps1 with pre-existing files" {
    BeforeAll {
        $script:dir = New-TempDir
        # Valid minimal content, so dotnet can still add the existing project to the solution
        # and reference it; a marker comment proves the file was not rewritten.
        $script:existing = @{
            "Demo.slnx" = "<Solution><!-- mine --></Solution>"
            "CLAUDE.md" = "mine`n"
            "Directory.Build.props" = "<Project><!-- mine --></Project>"
            "src/Demo/Demo.csproj" = "<Project Sdk=`"Microsoft.NET.Sdk`"><PropertyGroup><TargetFramework>net10.0</TargetFramework></PropertyGroup><!-- mine --></Project>"
        }
        foreach ($rel in $script:existing.Keys) {
            $path = Join-Path $script:dir $rel
            New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
            Set-Content $path $script:existing[$rel] -NoNewline
        }
        $script:result = Invoke-Init $script:dir @()
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "exits successfully" {
        $script:result.ExitCode | Should -Be 0 -Because $script:result.Output
    }

    It "never overwrites <Rel> and reports it as skipped" -ForEach @(
        @{ Rel = "Demo.slnx" }, @{ Rel = "CLAUDE.md" }, @{ Rel = "Directory.Build.props" }, @{ Rel = "src/Demo/Demo.csproj" }
    ) {
        $content = Get-Content (Join-Path $script:dir $Rel) -Raw
        if ($Rel -eq "Demo.slnx") {
            # Only the new project entries may be added to an existing solution.
            $content | Should -Match "mine"
        } else {
            $content | Should -Be $script:existing[$Rel]
        }
        $script:result.Output | Should -Match ([regex]::Escape((Split-Path $Rel -Leaf)))
    }

    It "adds the skipped pre-existing project to the solution and still references it" {
        $listing = (& dotnet sln (Join-Path $script:dir "Demo.slnx") list 2>&1 | Out-String).Replace([char]92, '/')
        $listing | Should -Match "src/Demo/Demo\.csproj"
        $listing | Should -Match "tests/Demo\.Tests/Demo\.Tests\.csproj"
        (Get-Content (Join-Path $script:dir "tests/Demo.Tests/Demo.Tests.csproj") -Raw) | Should -Match "Demo\.csproj"
    }
}

Describe "Initialize-Project.ps1 repairs and edge cases" {
    BeforeAll {
        $script:dir = New-TempDir
        $first = Invoke-Init $script:dir @("-IncludeDdd")
        $first.ExitCode | Should -Be 0 -Because $first.Output
        # Simulate a run that died before `dotnet sln add`: drop the solution, keep projects.
        Remove-Item (Join-Path $script:dir "Demo.slnx")
        # A non-empty project folder without a csproj must not abort the script.
        Remove-Item (Join-Path $script:dir "tests/Demo.Infrastructure.Tests") -Recurse -Force
        New-Item -ItemType Directory -Path (Join-Path $script:dir "tests/Demo.Infrastructure.Tests") -Force | Out-Null
        Set-Content (Join-Path $script:dir "tests/Demo.Infrastructure.Tests/notes.txt") "mine" -NoNewline
        $script:rerun = Invoke-Init $script:dir @("-IncludeDdd")
        $script:listing = (& dotnet sln (Join-Path $script:dir "Demo.slnx") list 2>&1 | Out-String).Replace([char]92, '/')
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "re-adds already-existing projects to a regenerated solution" {
        $script:rerun.ExitCode | Should -Be 0 -Because $script:rerun.Output
        $script:listing | Should -Match "src/Demo\.Domain/Demo\.Domain\.csproj"
        $script:listing | Should -Match "tests/Demo\.ArchitectureTests/Demo\.ArchitectureTests\.csproj"
    }

    It "skips a non-empty folder without a csproj and leaves it untouched" {
        $script:rerun.Output | Should -Match "folder not empty"
        (Get-Content (Join-Path $script:dir "tests/Demo.Infrastructure.Tests/notes.txt") -Raw) | Should -Be "mine"
    }
}

Describe "Initialize-Project.ps1 with a skipped referenced project" {
    BeforeAll {
        $script:dir = New-TempDir
        # A non-empty src/Demo folder with no csproj is skipped, so Demo.Tests has nothing to reference.
        New-Item -ItemType Directory -Path (Join-Path $script:dir "src/Demo") -Force | Out-Null
        Set-Content (Join-Path $script:dir "src/Demo/notes.txt") "mine" -NoNewline
        $script:result = Invoke-Init $script:dir @()
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "does not abort and reports the dependent as skipped" {
        $script:result.ExitCode | Should -Be 0 -Because $script:result.Output
        $script:result.Output | Should -Match "referenced project\(s\) missing"
        (Join-Path $script:dir "tests/Demo.Tests/Demo.Tests.csproj") | Should -Not -Exist
    }
}

BeforeDiscovery {
    $jsCases = @(
        @{
            AppType = "frontend"; Flags = @()
            Present = @("src/web/index.html", "src/web/js/main.js", "scripts/serve.js", "CLAUDE-vanilla-js-ui.md")
            Absent = @("src/index.js", "cloudflare.config.ts", "CLAUDE-domain-driven-design.md", "scripts/eslint-layer-boundaries.js")
            Deps = @("jsdom")
            NoDeps = @("wrangler", "cf")
            Build = $false
        }
        @{
            AppType = "api"; Flags = @()
            Present = @("src/index.js", "src/health/health-handler.js", "cloudflare.config.ts")
            Absent = @("src/web", "scripts/serve.js", "CLAUDE-vanilla-js-ui.md", "wrangler.config.ts", "wrangler.jsonc")
            Deps = @("wrangler", "cf")
            NoDeps = @("jsdom")
            Build = $true
        }
        @{
            AppType = "both"; Flags = @()
            Present = @("src/index.js", "src/web/index.html", "cloudflare.config.ts", "wrangler.config.ts", "CLAUDE-vanilla-js-ui.md")
            Absent = @("scripts/serve.js")
            Deps = @("wrangler", "cf", "jsdom")
            NoDeps = @()
            Build = $true
        }
        @{
            AppType = "both"; Flags = @("-IncludeDdd")
            Present = @(
                "src/index.js", "CLAUDE-domain-driven-design.md", "CLAUDE-domain-driven-design-js.md",
                "scripts/eslint-layer-boundaries.js", "tests/scripts/eslint-layer-boundaries.test.js"
            )
            Absent = @("CLAUDE-domain-driven-design-dotnet.md")
            Deps = @("wrangler", "cf", "jsdom")
            NoDeps = @()
            Build = $true
        }
    )
}

Describe "Initialize-Project.ps1 -Stack js -AppType <AppType> <Flags>" -ForEach $jsCases {
    BeforeAll {
        function Invoke-InitJs([string] $Dir, [string[]] $Extra) {
            $initArgs = @("-NoProfile", "-File", $script:ScriptPath, "-TargetDir", $Dir, "-ProjectName", "My.Demo_app", "-Stack", "js") + $Extra
            $output = & pwsh @initArgs 2>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        }
        # Runs an npm script in the scaffold; returns exit code and output.
        function Invoke-NpmScript([string] $Dir, [string[]] $Arguments) {
            Invoke-Tool $Dir "npm" $Arguments
        }
        function Invoke-Tool([string] $Dir, [string] $Command, [string[]] $Arguments) {
            Push-Location $Dir
            try {
                $output = & $Command @Arguments 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
            } finally {
                Pop-Location
            }
        }

        $script:dir = New-TempDir
        $script:first = Invoke-InitJs $script:dir (@("-AppType", $AppType) + $Flags)
        $script:snapshot = Get-Snapshot $script:dir
        $script:second = Invoke-InitJs $script:dir (@("-AppType", $AppType) + $Flags)
        $script:afterSecond = Get-Snapshot $script:dir
        $script:package = Get-Content (Join-Path $script:dir "package.json") -Raw | ConvertFrom-Json
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "exits successfully" {
        $script:first.ExitCode | Should -Be 0 -Because $script:first.Output
    }

    It "creates <_>" -ForEach $Present {
        (Join-Path $script:dir $_) | Should -Exist
    }

    It "does not create <_>" -ForEach $Absent {
        (Join-Path $script:dir $_) | Should -Not -Exist
    }

    It "creates no .NET artifacts" {
        Get-ChildItem $script:dir -Recurse -File -Force |
            Where-Object { $_.FullName -notmatch '[\\/]node_modules[\\/]' -and $_.Name -match '\.(slnx|csproj|props)$|^global\.json$' } |
            Should -BeNullOrEmpty
    }

    It "names the package and Worker in lowercase with dashes" {
        $script:package.name | Should -Be "my-demo-app"
        if (Test-Path (Join-Path $script:dir "cloudflare.config.ts")) {
            (Get-Content (Join-Path $script:dir "cloudflare.config.ts") -Raw) | Should -Match 'name: "my-demo-app"'
        }
    }

    It "declares <_> as a dev dependency" -ForEach $Deps {
        $script:package.devDependencies.PSObject.Properties.Name | Should -Contain $_
    }

    It "does not declare <_> as a dev dependency" -ForEach $NoDeps {
        $script:package.devDependencies.PSObject.Properties.Name | Should -Not -Contain $_
    }

    It "leaves no unreplaced placeholder token" {
        $hits = Get-ChildItem $script:dir -Recurse -File -Force |
            Where-Object { $_.FullName -notmatch '[\\/](node_modules|\.git)[\\/]' } |
            Select-String -Pattern '\{\{(PROJECT|PACKAGE)_NAME\}\}' -List
        $hits | Should -BeNullOrEmpty
    }

    It "requires the Node version and ws release that Worker tooling needs" -Skip:(-not $Build) {
        $script:package.engines.node | Should -Be ">=22.19.0"
        $script:package.overrides.ws | Should -Be "^8.23.4"
    }

    # Installs the way the scaffold's CI does, so the tests below run without install scripts.
    It "writes a lockfile that npm 10, the CI major, installs from" {
        $r = Invoke-Tool $script:dir "npx" @("--yes", "npm@10", "ci", "--ignore-scripts")
        $r.ExitCode | Should -Be 0 -Because $r.Output
    }

    It "installs dependencies and writes a lockfile" {
        (Join-Path $script:dir "package-lock.json") | Should -Exist
        (Join-Path $script:dir "node_modules") | Should -Exist
    }

    It "passes lint, the format check and the tests out of the box" {
        foreach ($script in "lint", "format:check", "test -- --coverage") {
            $r = Invoke-NpmScript $script:dir (@("run") + $script.Split(" "))
            $r.ExitCode | Should -Be 0 -Because "npm run $script failed:`n$($r.Output)"
        }
    }

    It "builds the Worker" -Skip:(-not $Build) {
        $r = Invoke-NpmScript $script:dir @("run", "build")
        $r.ExitCode | Should -Be 0 -Because $r.Output
    }

    It "makes no changes on a second run" {
        $script:second.ExitCode | Should -Be 0 -Because $script:second.Output
        # node_modules is excluded: npm's own bookkeeping is not what the script is judged on.
        $before = $script:snapshot | Where-Object { $_ -notmatch '[\\/]node_modules[\\/]' }
        $after = $script:afterSecond | Where-Object { $_ -notmatch '[\\/]node_modules[\\/]' }
        $after | Should -Be $before
    }
}

Describe "Initialize-Project.ps1 -Stack js scaffold behaviours" {
    BeforeAll {
        function Invoke-InitJs([string] $Dir, [string[]] $Extra = @("-AppType", "frontend")) {
            $initArgs = @("-NoProfile", "-File", $script:ScriptPath, "-TargetDir", $Dir, "-ProjectName", "demo", "-Stack", "js") + $Extra
            $output = & pwsh @initArgs 2>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        }
        function Get-HooksPath([string] $Dir) {
            (& git -C $Dir config --local --get core.hooksPath 2>$null | Out-String).Trim()
        }

        $script:dir = New-TempDir
        $script:first = Invoke-InitJs $script:dir
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "retries npm install on a re-run when the lockfile is missing" {
        $lock = Join-Path $script:dir "package-lock.json"
        Remove-Item $lock -Force
        $r = Invoke-InitJs $script:dir
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $lock | Should -Exist
    }

    It "answers a malformed URL with 400 instead of crashing the dev server" {
        $port = Get-Random -Minimum 20000 -Maximum 40000
        $startArgs = @{ FilePath = "node"; ArgumentList = @("scripts/serve.js", "$port"); WorkingDirectory = $script:dir; PassThru = $true }
        if ($IsWindows -or $PSVersionTable.PSVersion.Major -lt 6) { $startArgs.WindowStyle = "Hidden" }
        $proc = Start-Process @startArgs
        try {
            $client = [System.Net.Sockets.TcpClient]::new()
            for ($i = 0; $i -lt 50 -and -not $client.Connected; $i++) {
                try { $client.Connect("127.0.0.1", $port) } catch { Start-Sleep -Milliseconds 100 }
            }
            $client.Connected | Should -BeTrue
            $stream = $client.GetStream()
            $bytes = [System.Text.Encoding]::ASCII.GetBytes("GET /%E0 HTTP/1.0`r`n`r`n")
            $stream.Write($bytes, 0, $bytes.Length)
            $reader = [System.IO.StreamReader]::new($stream)
            $reader.ReadLine() | Should -Match "400"
            $proc.HasExited | Should -BeFalse
            $client.Dispose()
        } finally {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
    }

    It "sets core.hooksPath only when the project is the repository root" {
        $own = New-TempDir
        $parent = New-TempDir
        try {
            & git -C $own init -q
            Copy-Item (Join-Path $script:dir "scripts") $own -Recurse
            Push-Location $own
            try { & node scripts/install-hooks.js 2>&1 | Out-Null } finally { Pop-Location }
            Get-HooksPath $own | Should -Be ".githooks"

            & git -C $parent init -q
            $nested = Join-Path $parent "app"
            New-Item -ItemType Directory -Path $nested | Out-Null
            Copy-Item (Join-Path $script:dir "scripts") $nested -Recurse
            Push-Location $nested
            try { & node scripts/install-hooks.js 2>&1 | Out-Null } finally { Pop-Location }
            Get-HooksPath $parent | Should -BeNullOrEmpty
        } finally {
            Remove-Item $own, $parent -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "adds the missing secret entries to an existing .gitignore, once" {
        $dir = New-TempDir
        try {
            Set-Content (Join-Path $dir ".gitignore") "node_modules/`n.env`n!.env.example" -NoNewline
            $first = Invoke-InitJs $dir
            $first.ExitCode | Should -Be 0 -Because $first.Output
            (Invoke-InitJs $dir).ExitCode | Should -Be 0
            $lines = @(Get-Content (Join-Path $dir ".gitignore"))
            $lines[-3..-1] | Should -Be @("node_modules/", ".env", "!.env.example")
            # Changed, so not also listed under the skipped files.
            @([regex]::Matches($first.Output, '\.gitignore')).Count | Should -Be 1 -Because $first.Output
            foreach ($entry in ".env.*", ".dev.vars", ".dev.vars.*", "!.dev.vars.example", ".wrangler/", ".cloudflare/") {
                @($lines -ceq $entry).Count | Should -Be 1 -Because $entry
            }
            # The negation comes after the added .env.*, which would otherwise ignore the example file.
            [array]::LastIndexOf($lines, "!.env.example") | Should -BeGreaterThan ([array]::IndexOf($lines, ".env.*"))
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps the project's own .gitignore negations in effect" {
        $dir = New-TempDir
        try {
            & git -C $dir init -q
            Set-Content (Join-Path $dir ".gitignore") "node_modules/`n.env*`n!.env.example`n!.env.sample"
            (Invoke-InitJs $dir).ExitCode | Should -Be 0
            foreach ($name in ".env.sample", ".env.example") {
                & git -C $dir check-ignore -q -- $name
                $LASTEXITCODE | Should -Be 1 -Because "$name must stay trackable"
            }
            & git -C $dir check-ignore -q -- .env.local
            $LASTEXITCODE | Should -Be 0
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps the bytes of an existing .gitignore and drops its BOM" {
        $dir = New-TempDir
        try {
            $path = Join-Path $dir ".gitignore"
            # A BOM, then a Latin-1 e-acute, which is not valid UTF-8.
            $own = [byte[]](0x63, 0x61, 0x66, 0xE9, 0x0A)
            [System.IO.File]::WriteAllBytes($path, [byte[]](0xEF, 0xBB, 0xBF) + $own)
            $r = Invoke-InitJs $dir
            $r.ExitCode | Should -Be 0 -Because $r.Output
            $after = [System.IO.File]::ReadAllBytes($path)
            $after[0] | Should -Be ([byte][char]'#')
            $after[-$own.Length..-1] | Should -Be $own
            @($after | Where-Object { $_ -eq 0xEF }).Count | Should -Be 0
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "stages the other files when a copied hook or script is ignored" {
        $dir = New-TempDir
        try {
            & git -C $dir init -q
            Set-Content (Join-Path $dir ".gitignore") ".claude/"
            $r = Invoke-InitJs $dir
            $r.ExitCode | Should -Be 0 -Because $r.Output
            $r.Output | Should -Match "Not staged, ignored by \.gitignore"
            $r.Output | Should -Not -Match "Before the first commit"
            $staged = @(& git -C $dir ls-files -s -- .githooks)
            $staged.Count | Should -Be 3
            $staged | ForEach-Object { $_ | Should -Match '^100755 ' }
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "stages the copied hooks as executable" {
        $dir = New-TempDir
        try {
            & git -C $dir init -q
            $r = Invoke-InitJs $dir
            $r.ExitCode | Should -Be 0 -Because $r.Output
            $staged = @(& git -C $dir ls-files -s -- .githooks)
            $staged.Count | Should -Be 3
            $staged | ForEach-Object { $_ | Should -Match '^100755 ' }
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "leaves a Wrangler-configured Worker without a second config" {
        $dir = New-TempDir
        try {
            Set-Content (Join-Path $dir "wrangler.jsonc") "{}"
            # A lockfile of its own keeps the script from installing anything.
            Set-Content (Join-Path $dir "package.json") "{}"
            Set-Content (Join-Path $dir "package-lock.json") "{}"
            $r = Invoke-InitJs $dir @("-AppType", "both")
            $r.ExitCode | Should -Be 0 -Because $r.Output
            $r.Output | Should -Match "npx cf migrate"
            (Join-Path $dir "cloudflare.config.ts") | Should -Not -Exist
            (Join-Path $dir "wrangler.config.ts") | Should -Not -Exist
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Context "pre-commit hook" {
        BeforeAll {
            & git -C $script:dir init -q
            & git -C $script:dir config user.email "t@example.com"
            & git -C $script:dir config user.name "t"
            function Invoke-Hook {
                Push-Location $script:dir
                try {
                    $output = & sh .githooks/pre-commit 2>&1 | Out-String
                    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
                } finally {
                    Pop-Location
                }
            }
        }

        It "formats a staged .jsonc file" {
            Set-Content (Join-Path $script:dir "wrangler.jsonc") '{"a":1,   "b":2}' -NoNewline
            & git -C $script:dir add -- wrangler.jsonc
            $r = Invoke-Hook
            $r.ExitCode | Should -Be 0 -Because $r.Output
            (Get-Content (Join-Path $script:dir "wrangler.jsonc") -Raw) | Should -Match '"a": 1,'
        }

        It "formats a staged .ts file" {
            Set-Content (Join-Path $script:dir "extra.config.ts") 'export default {a:1}' -NoNewline
            & git -C $script:dir add -- extra.config.ts
            $r = Invoke-Hook
            $r.ExitCode | Should -Be 0 -Because $r.Output
            (Get-Content (Join-Path $script:dir "extra.config.ts") -Raw) | Should -Match 'a: 1'
        }

        It "does not block a commit on a partially staged Markdown file" {
            $md = Join-Path $script:dir "notes.md"
            Set-Content $md "one" -NoNewline
            & git -C $script:dir add -- notes.md
            Set-Content $md "one two" -NoNewline
            $r = Invoke-Hook
            $r.ExitCode | Should -Be 0 -Because $r.Output
        }

        It "still blocks a partially staged formatted file" {
            $js = Join-Path $script:dir "extra.js"
            Set-Content $js "export const a = 1;`n" -NoNewline
            & git -C $script:dir add -- extra.js
            Set-Content $js "export const a = 2;`n" -NoNewline
            $r = Invoke-Hook
            $r.ExitCode | Should -Not -Be 0
            $r.Output | Should -Match "unstaged changes"
        }
    }
}

Describe "Initialize-Project.ps1 -Stack js -IncludeDdd on an existing project" {
    BeforeAll {
        function Invoke-InitJs([string[]] $Extra) {
            $initArgs = @("-NoProfile", "-File", $script:ScriptPath, "-TargetDir", $script:dir, "-ProjectName", "demo", "-Stack", "js", "-AppType", "api") + $Extra
            $output = & pwsh @initArgs 2>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        }
        function Invoke-Lint {
            Push-Location $script:dir
            try {
                $output = & npm run lint 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
            } finally {
                Pop-Location
            }
        }

        $script:dir = New-TempDir
        $script:config = Join-Path $script:dir "eslint.config.js"
        $null = Invoke-InitJs @()
        $script:original = [System.IO.File]::ReadAllText($script:config)
        $script:added = Invoke-InitJs @("-IncludeDdd")
    }
    AfterAll { Remove-Item $script:dir -Recurse -Force -ErrorAction SilentlyContinue }

    It "reports the CLAUDE.md imports to add" {
        $script:added.ExitCode | Should -Be 0 -Because $script:added.Output
        $script:added.Output | Should -Match "add '@CLAUDE-domain-driven-design\.md' import"
        $script:added.Output | Should -Match "add '@CLAUDE-domain-driven-design-js\.md' import"
    }

    It "makes lint fail on an import that points outward" {
        (Invoke-Lint).ExitCode | Should -Be 0
        $domain = Join-Path $script:dir "src/orders/domain"
        New-Item -ItemType Directory -Path $domain | Out-Null
        Set-Content (Join-Path $domain "order.js") 'import "../infrastructure/order-repository.js";'
        $r = Invoke-Lint
        Remove-Item (Join-Path $script:dir "src/orders") -Recurse -Force
        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "ddd/layer-boundaries"
    }

    It "keeps the line endings of a CRLF config" {
        [System.IO.File]::WriteAllText($script:config, ($script:original -replace "\r?\n", "`r`n"))
        $null = Invoke-InitJs @("-IncludeDdd")
        $text = [System.IO.File]::ReadAllText($script:config)
        $text | Should -Match "layerBoundaries,\r\n\];"
        $text | Should -Not -Match "(?<!\r)\n"
    }

    It "leaves a customized config alone and reports the manual step (<Case>)" -ForEach @(
        @{ Case = "another shape"; Prefix = ""; With = "export default defineConfig([]);`n" }
        @{ Case = "rule only in a comment"; Prefix = "// import { layerBoundaries } from './scripts/eslint-layer-boundaries.js';`n" }
        @{ Case = "rule imported but not listed"; Prefix = "import { layerBoundaries } from './scripts/eslint-layer-boundaries.js';`n" }
        @{ Case = "name already taken"; Prefix = "const layerBoundaries = {};`n" }
    ) {
        $custom = if ($Prefix) { $Prefix + $script:original } else { $With }
        [System.IO.File]::WriteAllText($script:config, $custom)
        $r = Invoke-InitJs @("-IncludeDdd")
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match "list layerBoundaries in the exported array manually"
        [System.IO.File]::ReadAllText($script:config) | Should -Be $custom
    }

    It "stays silent about a customized config that lists the rule" {
        [System.IO.File]::WriteAllText($script:config, $script:original)
        $null = Invoke-InitJs @("-IncludeDdd")
        $custom = [System.IO.File]::ReadAllText($script:config) + "// ours`n"
        [System.IO.File]::WriteAllText($script:config, $custom)
        $r = Invoke-InitJs @("-IncludeDdd")
        $r.Output | Should -Not -Match "list layerBoundaries"
        [System.IO.File]::ReadAllText($script:config) | Should -Be $custom
    }

    It "reports the tools an existing package.json lacks" {
        $script:added.Output | Should -Not -Match "dev dependency manually"
        $package = Join-Path $script:dir "package.json"
        [System.IO.File]::WriteAllText($package, '{ "scripts": { "test": "vitest" }, "devDependencies": { "eslint": "^10.0.0" } }')
        $r = Invoke-InitJs @("-IncludeDdd")
        $r.Output | Should -Match "add the 'vitest' dev dependency"
        $r.Output | Should -Not -Match "add the 'eslint' dev dependency"
    }

    It "accepts the stack name in any case" {
        $dir = New-TempDir
        try {
            $output = & pwsh -NoProfile -File $script:ScriptPath -TargetDir $dir -ProjectName demo -Stack JS -AppType api -IncludeDdd 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0 -Because $output
            (Get-ChildItem $dir -Filter "CLAUDE-domain-driven-design-*.md").Name | Should -BeExactly "CLAUDE-domain-driven-design-js.md"
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe "Initialize-Project.ps1 -Stack js with stubbed node and npm" {
    BeforeAll {
        # Puts stub node, npm and npx first on PATH; npm and npx log how they were called.
        function Invoke-WithStubs([string] $NodeVersion, [string] $NpmVersion, [string] $AppType) {
            $root = New-TempDir
            $bin = Join-Path $root "bin"
            $target = Join-Path $root "target"
            New-Item -ItemType Directory -Path $bin, $target | Out-Null
            $log = Join-Path $bin "calls.log"
            $versions = @{ node = "v$NodeVersion"; npm = $NpmVersion; npx = $NpmVersion }
            foreach ($tool in $versions.Keys) {
                if ($IsWindows) {
                    Set-Content (Join-Path $bin "$tool.cmd") @(
                        "@echo off"
                        "if `"%~1`"==`"--version`" (echo $($versions[$tool])) else (echo $tool %*>>`"%~dp0calls.log`")"
                    )
                } else {
                    $stub = Join-Path $bin $tool
                    [System.IO.File]::WriteAllText($stub,
                        "#!/bin/sh`nif [ `"`$1`" = --version ]; then echo $($versions[$tool]); else echo `"$tool `$*`" >>'$log'; fi`n")
                    & chmod +x $stub
                }
            }
            $path = $env:PATH
            try {
                $env:PATH = $bin + [System.IO.Path]::PathSeparator + $path
                $output = & pwsh -NoProfile -File $script:ScriptPath -TargetDir $target -ProjectName demo -Stack js -AppType $AppType 2>&1 | Out-String
                $code = $LASTEXITCODE
            } finally {
                $env:PATH = $path
            }
            $calls = @(if (Test-Path $log) { Get-Content $log | ForEach-Object Trim })
            Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
            [pscustomobject]@{ ExitCode = $code; Output = $output; Calls = $calls }
        }
    }

    It "installs with <Expected> when npm is <Npm>" -ForEach @(
        @{ Npm = "10.9.4"; Expected = "npm install --no-fund" }
        @{ Npm = "11.6.0"; Expected = "npx --yes npm@10 install --no-fund" }
    ) {
        $r = Invoke-WithStubs "22.19.0" $Npm "frontend"
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Calls | Should -Be @($Expected)
    }

    It "warns about Node <Node> for -AppType <AppType>: <Warns>" -ForEach @(
        @{ Node = "22.18.0"; AppType = "api"; Warns = $true }
        @{ Node = "22.19.0"; AppType = "api"; Warns = $false }
        @{ Node = "22.18.0"; AppType = "frontend"; Warns = $false }
    ) {
        $r = Invoke-WithStubs $Node "10.9.4" $AppType
        $r.ExitCode | Should -Be 0 -Because $r.Output
        ($r.Output -match "is too old") | Should -Be $Warns -Because $r.Output
    }
}

Describe "Initialize-Project.ps1 -Stack js argument validation" {
    BeforeAll {
        function Invoke-Rejected([string[]] $Arguments) {
            $dir = New-TempDir
            try {
                $initArgs = @("-NoProfile", "-File", $script:ScriptPath, "-TargetDir", $dir) + $Arguments
                $output = & pwsh @initArgs 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output; Files = @(Get-ChildItem $dir -Force) }
            } finally {
                Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "rejects -AppType with the default .NET stack" {
        $r = Invoke-Rejected @("-ProjectName", "Demo", "-AppType", "api")
        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "-AppType applies only to -Stack js"
        $r.Files | Should -BeNullOrEmpty
    }

    It "rejects the name '<Name>' for -Stack js" -ForEach @(
        @{ Name = "9lives" }, @{ Name = "has space" }, @{ Name = "-dash" },
        @{ Name = "app-" }, @{ Name = "app." }, @{ Name = "app_" }, @{ Name = "app`n" }, @{ Name = ("a" * 64) }
    ) {
        $r = Invoke-Rejected @("-ProjectName", $Name, "-Stack", "js")
        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "not valid for -Stack js"
        $r.Files | Should -BeNullOrEmpty
    }

    It "accepts the boundary name of length <Length> for -Stack js" -ForEach @(
        @{ Length = 1; Name = "a" }, @{ Length = 63; Name = ("a" * 63) }
    ) {
        $dir = New-TempDir
        try {
            $null = & pwsh -NoProfile -File $script:ScriptPath -TargetDir $dir -ProjectName $Name -Stack js -AppType api 2>&1
            $LASTEXITCODE | Should -Be 0
            (Get-Content (Join-Path $dir "cloudflare.config.ts") -Raw) | Should -Match "name: `"$Name`""
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "still rejects a hyphenated name for the .NET stack" {
        $r = Invoke-Rejected @("-ProjectName", "my-app")
        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "not a valid \.NET"
    }

    It "rejects a trailing newline in a .NET name" {
        $r = Invoke-Rejected @("-ProjectName", "Demo`n")
        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match "not a valid \.NET"
    }
}
