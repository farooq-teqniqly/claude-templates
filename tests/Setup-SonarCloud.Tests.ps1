#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Runs the SonarCloud wizard with its answers piped in, against stubs of gh, curl and the browser.
# Needs bash.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:Wizard = Join-Path $script:root "skills/bootstrap-repo/setup-sonarcloud.sh"

    function Write-Lf([string] $Path, [string] $Text) {
        New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
        [System.IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"))
    }

    # Runs through a git alias, so on Windows this finds Git's bash and not WSL's.
    function Invoke-Wizard([string[]] $Answers) {
        Write-Lf "$script:dir/answers" (($Answers -join "`n") + "`n")
        $d = $script:dir.Replace("\", "/")
        Write-Lf "$script:dir/run.sh" @"
chmod +x '$d'/bin/*
stubs=`$(cd '$d/bin' && pwd)
export PATH="`$stubs:`$PATH"
bash '$d/wizard.sh' '$d/repo' < '$d/answers'
"@
        $output = & git -c "alias.run=!bash '$d/run.sh'" run 2>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }
    function Get-Log([string] $Name) {
        $path = "$script:dir/$Name"
        if (Test-Path $path) { [System.IO.File]::ReadAllText($path) }
    }
}

Describe "setup-sonarcloud.sh" {
    BeforeEach {
        $script:dir = Join-Path ([System.IO.Path]::GetTempPath()) ("sonar-" + [guid]::NewGuid().ToString("N"))
        $d = $script:dir.Replace("\", "/")
        Write-Lf "$script:dir/wizard.sh" ([System.IO.File]::ReadAllText($script:Wizard))
        Write-Lf "$script:dir/repo/sonar-project.properties" "sonar.projectKey=org_app`nsonar.organization=org`n"
        Write-Lf "$script:dir/bin/wslview" "#!/usr/bin/env bash`nexit 0`n"
        Write-Lf "$script:dir/bin/gh" @"
#!/usr/bin/env bash
echo "`$GH_REPO|`$*" >> '$d/gh.log'
case "`$1 `$2" in
'repo view') echo owner/app ;;
'secret set') [ ! -e '$d/secret-fails' ] || exit 1; cat > '$d/secret' ;;
esac
"@
        Write-Lf "$script:dir/bin/curl" @"
#!/usr/bin/env bash
echo "`$*" >> '$d/curl.log'
config=`$(cat)
[ ! -e '$d/offline' ] || exit 6
case "`$*" in
*authentication/validate) case "`$config" in *good*) echo '{"valid":true}' ;; *) echo '{"valid":false}' ;; esac ;;
*components/show*) echo '{"component":{"key":"org_app"}}' ;;
esac
"@
    }
    AfterEach { Remove-Item $script:dir -Recurse -Force }

    It "stores an accepted token as the repo's secret, and shows it nowhere" {
        $result = Invoke-Wizard "", "", "", "good_token", ""

        $result.ExitCode | Should -Be 0 -Because $result.Output
        Get-Log "secret" | Should -Be "good_token"
        Get-Log "gh.log" | Should -BeLike "*owner/app|secret set SONAR_TOKEN*"
        $result.Output | Should -BeLike "*org_app*"
        $result.Output + (Get-Log "gh.log") + (Get-Log "curl.log") | Should -Not -BeLike "*good_token*"
        Get-ChildItem "$script:dir/repo" -Force | Should -HaveCount 1
    }

    It "asks again after a rejected or malformed token" {
        $result = Invoke-Wizard "", "", "", "bad", 'good"quote', "good_token", ""

        $result.ExitCode | Should -Be 0 -Because $result.Output
        $result.Output | Should -BeLike "*rejects that token*does not look like a token*"
        Get-Log "secret" | Should -Be "good_token"
    }

    It "does not store a token when the project is not found and the user declines" {
        Write-Lf "$script:dir/repo/sonar-project.properties" "sonar.projectKey=org_other`nsonar.organization=org`n"

        $result = Invoke-Wizard "", "", "", "good_token", "n"

        $result.ExitCode | Should -Be 1
        $result.Output | Should -BeLike "*does not find a project with the key org_other*"
        Get-Log "secret" | Should -BeNullOrEmpty
    }

    It "stores an unchecked token only on a yes" {
        Write-Lf "$script:dir/offline" ""

        $result = Invoke-Wizard "", "", "", "good_token", "y", ""

        $result.ExitCode | Should -Be 0 -Because $result.Output
        Get-Log "secret" | Should -Be "good_token"
    }

    It "fails when the secret could not be stored" {
        Write-Lf "$script:dir/secret-fails" ""

        $result = Invoke-Wizard "", "", "", "good_token", ""

        $result.ExitCode | Should -Be 1
        $result.Output | Should -BeLike "*still to do by hand*gh secret set SONAR_TOKEN*"
    }

    It "reads the key from ci.yaml in a .NET repo" {
        Remove-Item "$script:dir/repo/sonar-project.properties"
        $ci = [System.IO.File]::ReadAllText("$script:root/starter/.github/workflows/ci.yaml")
        Write-Lf "$script:dir/repo/.github/workflows/ci.yaml" $ci.Replace("{{PROJECT_NAME}}", "MyApp")

        $result = Invoke-Wizard "", "", "", "good_token", "n"

        $result.Output | Should -BeLike "*the organization 'farooq-teqniqly'*"
        $result.Output | Should -BeLike "*key farooq-teqniqly_MyApp*"
    }

    It "stops in a repo that is not bootstrapped" {
        Remove-Item "$script:dir/repo/sonar-project.properties"

        $result = Invoke-Wizard ""

        $result.ExitCode | Should -Be 1
        $result.Output | Should -BeLike "*Bootstrap the repo first*"
    }
}
