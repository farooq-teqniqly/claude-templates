<#
.SYNOPSIS
    Bootstraps a new (or existing) repo with the claude-templates .NET baseline.

.DESCRIPTION
    Copies the starter files (build props, hooks, .editorconfig, .claude skills and
    commands) and the baseline CLAUDE conventions into a target repo, replacing the
    {{PROJECT_NAME}} placeholder. Existing files in the target are never overwritten;
    they are reported and skipped. Optionally composes the DDD, Blazor UI and Aspire modules.

.PARAMETER TargetDir
    Root of the repo to bootstrap. Must exist.

.PARAMETER ProjectName
    Solution/project prefix used to replace {{PROJECT_NAME}} (e.g. "Trakmark"). Must be a
    valid .NET assembly/namespace prefix: letters, digits, underscores and dots, starting
    with a letter or underscore.

.PARAMETER IncludeDdd
    Also copy CLAUDE-domain-driven-design.md and import it from CLAUDE.md. Also ensures the
    target's Directory.Packages.props pins TngTech.ArchUnitNET and
    TngTech.ArchUnitNET.xUnitV3 (added if missing, even when the file already existed).

.PARAMETER IncludeBlazorUi
    Also copy CLAUDE-blazor-ui.md and import it from CLAUDE.md. Implies -IncludeDdd: the
    module cross-references it for the outcome types editable-row actions call into. Also
    ensures the target's Directory.Packages.props pins bunit and the Blazor component
    packages (added if missing, even when the file already existed).

.PARAMETER IncludeAspire
    Also copy CLAUDE-aspire.md and import it from CLAUDE.md, scaffold a generic .NET Aspire
    AppHost under src/<ProjectName>.AppHost (SDK project, launchSettings.json; no resource
    wiring), and add <ProjectName>.AppHost to the starter ci.yaml SONAR_EXCLUSIONS. The SDK
    implicitly references Aspire.Hosting.AppHost at its own version, so no package is pinned
    for it (a central PackageVersion for it would fail restore with NU1009).

.NOTES
    Also scaffolds <ProjectName>.slnx and the projects with the dotnet CLI: src/<ProjectName> and
    tests/<ProjectName>.Tests by default; with -IncludeDdd the Domain/Application/Infrastructure
    layers, a .Tests project per layer and <ProjectName>.ArchitectureTests; with -IncludeBlazorUi
    <ProjectName>.Blazor and <ProjectName>.Blazor.Tests; with -IncludeAspire the AppHost is added
    to the solution. Projects that already exist are skipped, and PackageReference items never
    carry a Version (Central Package Management).

.EXAMPLE
    .\Initialize-Project.ps1 -TargetDir C:\src\other\my-new-app -ProjectName MyNewApp -IncludeDdd
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string] $TargetDir,

    # The name becomes the assembly and namespace prefix (<Name>.Domain), the .slnx
    # filename, and part of the SonarCloud project key, so it must be a valid .NET
    # identifier path. Rejecting it here beats letting a typo, a space or a '$'
    # propagate silently into every generated file and surface at first build.
    [Parameter(Mandatory = $true)]
    [ValidateScript({
        if ($_ -match '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$') {
            $true
        } else {
            throw "ProjectName '$_' is not a valid .NET assembly/namespace prefix. Use letters, digits, underscores and dots, starting with a letter or underscore (e.g. 'Trakmark' or 'Contoso.Billing')."
        }
    })]
    [string] $ProjectName,
    [switch] $IncludeDdd,
    [switch] $IncludeBlazorUi,
    [switch] $IncludeAspire
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($IncludeBlazorUi) {
    $IncludeDdd = $true
}

if (-not (Test-Path $TargetDir -PathType Container)) {
    Write-Error "Target directory not found: $TargetDir"
    exit 1
}
$TargetDir = (Resolve-Path $TargetDir).Path
$templateRoot = $PSScriptRoot
$starter = Join-Path $templateRoot "starter"

$copied = @()
$skipped = @()

function Copy-IfAbsent {
    param([string] $Source, [string] $Destination)
    if (Test-Path $Destination) {
        $script:skipped += $Destination
        return
    }
    $destDirName = Split-Path $Destination -Parent
    if (-not (Test-Path $destDirName)) {
        New-Item -ItemType Directory -Path $destDirName -Force | Out-Null
    }

    # Starter files may carry the {{PROJECT_NAME}} token (CI workflows reference
    # "<name>.slnx"). Substitute it in place; files without the token are copied
    # byte-for-byte so hook scripts keep their LF endings untouched.
    $content = Get-Content $Source -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    if ($content -and $content.Contains("{{PROJECT_NAME}}")) {
        # String.Replace, not -replace: the latter treats the replacement as a regex
        # substitution string, so a name containing $1, $& or ${x} would be rewritten.
        $content = $content.Replace("{{PROJECT_NAME}}", $ProjectName)
        [System.IO.File]::WriteAllText($Destination, $content, (New-Object System.Text.UTF8Encoding($false)))
    } else {
        Copy-Item $Source $Destination
    }
    $script:copied += $Destination
}

# Opt-in modules need extra package pins. Directory.Packages.props is copied verbatim and
# never overwritten, so conditional entries are inserted into the target's copy instead:
# idempotent, and it also works when the file pre-existed. Reuse this for other flags.
function Add-PackageVersion {
    param([string] $PackageId, [string] $Version)
    $propsPath = Join-Path $TargetDir "Directory.Packages.props"
    $manual = "add <PackageVersion Include=`"$PackageId`" Version=`"$Version`" /> manually"
    if (-not (Test-Path $propsPath)) {
        $script:skipped += "$propsPath ($manual)"
        return
    }
    # StreamReader detects UTF-8/UTF-16/UTF-32 BOMs; writing back with the detected encoding
    # keeps the bytes consistent with any encoding= in the XML declaration.
    $reader = New-Object System.IO.StreamReader($propsPath, (New-Object System.Text.UTF8Encoding($false)), $true)
    try {
        $text = $reader.ReadToEnd()
        $encoding = $reader.CurrentEncoding
    } finally {
        $reader.Dispose()
    }

    # Walk the XML (not the raw text) so comments, attribute order/quoting and conditional
    # groups are handled by the parser. Only direct, unconditional <ItemGroup> children of
    # <Project> count as effective; <PackageVersion Update=...> alone never declares a pin.
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $lineOffsets = @(0)
    for ($i = 0; $i -lt $text.Length; $i++) {
        if ($text[$i] -eq "`n") { $lineOffsets += ($i + 1) }
    }
    $existing = $null       # Version of the effective (unconditional) declaration; "" = none given
    $conditionalHit = $false # a declaration exists but only under a Condition
    $matchOpen = $false
    $inVersion = $false
    $groupCloses = @()   # start index of </ItemGroup> for each unconditional top-level group
    $projectClose = -1
    $rootEmptyName = $null
    $rootNameAt = -1
    try {
        $xr = [System.Xml.XmlReader]::Create((New-Object System.IO.StringReader($text)), $settings)
        try {
            $lineInfo = [System.Xml.IXmlLineInfo]$xr
            $depth = 0
            $inGroup = $false
            while ($xr.Read()) {
                if ($xr.NodeType -eq [System.Xml.XmlNodeType]::Element) {
                    if ($xr.Depth -eq 0) {
                        # A self-closing root (<Project />) emits no EndElement; remember its name.
                        if ($xr.IsEmptyElement) {
                            $rootEmptyName = $xr.Name
                            $rootNameAt = $lineOffsets[$lineInfo.LineNumber - 1] + $lineInfo.LinePosition - 1
                        }
                    } elseif ($xr.Depth -eq 1 -and $xr.LocalName -eq "ItemGroup") {
                        $inGroup = -not $xr.HasAttributes -or -not $xr.GetAttribute("Condition")
                        $groupConditional = -not $inGroup
                    } elseif ($xr.Depth -eq 1) {
                        $inGroup = $false
                        $groupConditional = $false
                    } elseif ($xr.Depth -ge 2 -and $xr.LocalName -eq "PackageVersion" -and
                              $xr.GetAttribute("Include") -eq $PackageId) {
                        # Any depth counts: a declaration nested in Choose/When is conditional too.
                        if ($xr.Depth -eq 2 -and $inGroup -and -not $xr.GetAttribute("Condition")) {
                            $existing = $xr.GetAttribute("Version")
                            if ($null -eq $existing) { $existing = "" }
                            $matchOpen = -not $xr.IsEmptyElement -and $existing -eq ""
                        } else {
                            $conditionalHit = $true
                        }
                    } elseif ($xr.Depth -eq 3 -and $matchOpen -and $xr.LocalName -eq "Version") {
                        $inVersion = $true
                    }
                    if ($xr.IsEmptyElement -and $xr.Depth -eq 1) { $inGroup = $false }
                } elseif ($xr.NodeType -eq [System.Xml.XmlNodeType]::Text -and $inVersion) {
                    $existing = $xr.Value.Trim()
                } elseif ($xr.NodeType -eq [System.Xml.XmlNodeType]::EndElement) {
                    if ($xr.Depth -eq 3) { $inVersion = $false }
                    if ($xr.Depth -eq 2) { $matchOpen = $false }
                    $at = $lineOffsets[$lineInfo.LineNumber - 1] + $lineInfo.LinePosition - 3
                    if ($xr.Depth -eq 1 -and $xr.LocalName -eq "ItemGroup" -and $inGroup) {
                        $groupCloses += $at
                        $inGroup = $false
                    } elseif ($xr.Depth -eq 0 -and $xr.LocalName -eq "Project") {
                        $projectClose = $at
                    }
                }
            }
        } finally {
            $xr.Dispose()
        }
    } catch {
        $script:skipped += "$propsPath (not parseable as XML: $($_.Exception.Message); $manual)"
        return
    }

    if ($rootEmptyName) {
        # Expand <Project /> to <Project></Project>. Start at the parser-reported root name and
        # skip quoted attribute values, so a "/>" in any comment or PI elsewhere is never hit.
        $slash = -1
        $quote = [char]0
        for ($i = $rootNameAt; $i -lt $text.Length - 1; $i++) {
            $c = $text[$i]
            if ($quote -ne [char]0) {
                if ($c -eq $quote) { $quote = [char]0 }
            } elseif ($c -eq '"' -or $c -eq "'") {
                $quote = $c
            } elseif ($c -eq '/' -and $text[$i + 1] -eq '>') {
                $slash = $i
                break
            }
        }
        if ($slash -lt 0) {
            $script:skipped += "$propsPath (could not locate the <$rootEmptyName /> tag end; $manual)"
            return
        }
        $text = $text.Substring(0, $slash) + "></$rootEmptyName>" + $text.Substring($slash + 2)
        $projectClose = $slash + 1
    }

    if ($null -ne $existing) {
        if ($existing -eq "") {
            $script:skipped += "$propsPath ($PackageId is declared without a Version; set it to $Version manually)"
        } elseif ($existing -ne $Version) {
            $script:skipped += "$propsPath ($PackageId already pinned at $existing, left as is; the included modules expect $Version)"
        }
        return
    }
    if ($conditionalHit) {
        # Appending an unconditional entry would duplicate the item whenever the condition holds
        # (NU1506), so leave the conditional declaration for a human to normalize.
        $script:skipped += "$propsPath ($PackageId is declared only conditionally (Condition or Choose/When); resolve manually to avoid a duplicate PackageVersion)"
        return
    }

    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    # A closing tag alone on its line gets a formatted multi-line insert; otherwise (compact
    # files) the entry is inserted inline at the parser-derived tag index, which is valid XML.
    function Get-LineStart([string] $t, [int] $index) { $t.LastIndexOf("`n", [Math]::Max($index - 1, 0)) + 1 }
    function Test-OwnLine([string] $t, [int] $index) {
        $s = Get-LineStart $t $index
        ($index -ge 0) -and ($index -lt $t.Length) -and $t.Substring($index).StartsWith("<") -and
            ($t.Substring($s, $index - $s).Trim().Length -eq 0)
    }
    $groupIndex = -1
    for ($g = $groupCloses.Count - 1; $g -ge 0; $g--) {
        if (Test-OwnLine $text $groupCloses[$g]) { $groupIndex = $groupCloses[$g]; break }
    }
    $newGroup = $false
    $inline = $false
    if ($groupIndex -lt 0 -and $groupCloses.Count -gt 0) {
        $groupIndex = $groupCloses[$groupCloses.Count - 1]
        $inline = $true
    }
    if ($inline) {
        $insertAt = $groupIndex
    } elseif ($groupIndex -ge 0) {
        $ls = Get-LineStart $text $groupIndex
        $closeIndent = $text.Substring($ls, $groupIndex - $ls)
        # Group sits one level under <Project>, so its own indent is the file's indent unit.
        $unit = if ($closeIndent.Length -gt 0) { $closeIndent } else { "    " }
        $indent = $closeIndent + $unit
        $insertAt = $ls
    } elseif ($projectClose -ge 0 -and -not (Test-OwnLine $text $projectClose)) {
        $inline = $true
        $newGroup = $true
        $insertAt = $projectClose
    } elseif ($projectClose -ge 0) {
        # No usable unconditional group: add a dedicated one so the pin is always effective.
        $ls = Get-LineStart $text $projectClose
        $unit = "    "
        $groupIndent = $text.Substring($ls, $projectClose - $ls) + $unit
        $indent = $groupIndent + $unit
        $insertAt = $ls
        $newGroup = $true
    } else {
        $script:skipped += "$propsPath (no <Project> closing tag found; $manual)"
        return
    }
    if ($inline) { $indent = ""; $eol = "" }
    $single = "$indent<PackageVersion Include=`"$PackageId`" Version=`"$Version`" />"
    # CSharpier wraps XML elements wider than 100 columns; emit the wrapped form so a
    # freshly bootstrapped repo passes `csharpier check` without a reformat.
    $entry = if ($inline -or $single.Length -le 100) {
        $single
    } else {
        $inner = "$indent$unit"
        @("$indent<PackageVersion", "${inner}Include=`"$PackageId`"", "${inner}Version=`"$Version`"", "$indent/>") -join $eol
    }
    if ($newGroup) {
        $gi = if ($inline) { "" } else { $groupIndent }
        $entry = "$gi<ItemGroup>$eol$entry$eol$gi</ItemGroup>"
    }
    $text = $text.Insert($insertAt, $entry + $eol)
    # Fail safe: never write a file that is not well-formed XML or whose new pin is not a real
    # <Project>/<ItemGroup>/<PackageVersion> element (e.g. swallowed by a comment).
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $vr = [System.Xml.XmlReader]::Create((New-Object System.IO.StringReader($text)), $settings)
        try { $doc.Load($vr) } finally { $vr.Dispose() }
        $pins = @($doc.SelectNodes("/*[local-name()='Project']/*[local-name()='ItemGroup']/*[local-name()='PackageVersion']") |
            Where-Object { $_.GetAttribute("Include") -eq $PackageId })
        if ($pins.Count -ne 1) { throw "the new entry is not a direct child of <Project>" }
    } catch {
        $script:skipped += "$propsPath (could not insert safely: $($_.Exception.Message); $manual)"
        return
    }
    [System.IO.File]::WriteAllText($propsPath, $text, $encoding)
    $script:copied += "$propsPath (added $PackageId $Version)"
}

# Scaffolding uses the plain dotnet CLI so it is deterministic and needs no Claude/skill
# plugins. Every project is created only when its .csproj is absent, so re-runs are no-ops
# and existing projects are never modified.
function Invoke-Dotnet {
    param([string[]] $Arguments)
    $output = & dotnet @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet $($Arguments -join ' ') failed (exit $LASTEXITCODE):`n$($output -join "`n")"
    }
}

# Versions come only from Directory.Packages.props (CPM). Templates such as blazorwasm emit
# versioned PackageReference items, which fail restore with NU1008, so strip the attribute.
function Remove-PackageReferenceVersion {
    param([string] $ProjectPath)
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $true
    $doc.Load($ProjectPath)
    $changed = $false
    foreach ($node in @($doc.SelectNodes("//PackageReference[@Version]"))) {
        $node.RemoveAttribute("Version")
        $changed = $true
    }
    if ($changed) { $doc.Save($ProjectPath) }
}

function Add-PackageReference {
    param([string] $ProjectPath, [string[]] $PackageIds)
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $false
    $doc.Load($ProjectPath)
    $group = $doc.CreateElement("ItemGroup")
    foreach ($id in $PackageIds) {
        $ref = $doc.CreateElement("PackageReference")
        $ref.SetAttribute("Include", $id)
        [void]$group.AppendChild($ref)
    }
    [void]$doc.DocumentElement.AppendChild($group)
    $doc.Save($ProjectPath)
}

# Creates <Dir>/<Name>/<Name>.csproj from a dotnet template. Returns the csproj path when it
# was created, $null when it already existed (reported as skipped).
function New-ScaffoldProject {
    param([string] $Template, [string] $Name, [string] $Folder, [string[]] $PackageIds = @())
    $dir = Join-Path $TargetDir "$Folder/$Name"
    $csproj = Join-Path $dir "$Name.csproj"
    if (Test-Path $csproj) {
        $script:skipped += $csproj
        $script:members += "$Folder/$Name/$Name.csproj"
        return $null
    }
    if ((Test-Path $dir) -and (Get-ChildItem $dir -Force | Select-Object -First 1)) {
        # dotnet new refuses to write into a non-empty folder; leave user content alone.
        $script:skipped += "$dir (folder not empty and has no $Name.csproj; scaffold it manually)"
        return $null
    }
    Invoke-Dotnet @("new", $Template, "-n", $Name, "-o", $dir, "--no-restore")
    $class1 = Join-Path $dir "Class1.cs"
    if (Test-Path $class1) { Remove-Item $class1 }
    Remove-PackageReferenceVersion -ProjectPath $csproj
    if ($PackageIds.Count -gt 0) { Add-PackageReference -ProjectPath $csproj -PackageIds $PackageIds }
    $script:copied += $csproj
    $script:members += "$Folder/$Name/$Name.csproj"
    return $csproj
}

# 1. Starter files (build props, hooks, editorconfig, .claude payload).
Get-ChildItem -Path $starter -Recurse -File -Force | ForEach-Object {
    $relative = $_.FullName.Substring($starter.Length).TrimStart("\", "/")
    Copy-IfAbsent -Source $_.FullName -Destination (Join-Path $TargetDir $relative)
}

# 2. Baseline conventions, with placeholder replacement.
$baselineDest = Join-Path $TargetDir "CLAUDE-baseline.md"
if (Test-Path $baselineDest) {
    $skipped += $baselineDest
} else {
    $baseline = Get-Content (Join-Path $templateRoot "CLAUDE-baseline-dotnet.md") -Raw
    $baseline = $baseline.Replace("{{PROJECT_NAME}}", $ProjectName)
    [System.IO.File]::WriteAllText($baselineDest, $baseline, (New-Object System.Text.UTF8Encoding($false)))
    $copied += $baselineDest
}

# 3. Optional modules.
if ($IncludeDdd) {
    Copy-IfAbsent -Source (Join-Path $templateRoot "CLAUDE-domain-driven-design.md") -Destination (Join-Path $TargetDir "CLAUDE-domain-driven-design.md")
    foreach ($id in "TngTech.ArchUnitNET", "TngTech.ArchUnitNET.xUnitV3") {
        Add-PackageVersion -PackageId $id -Version "0.13.4"
    }
}
if ($IncludeBlazorUi) {
    Copy-IfAbsent -Source (Join-Path $templateRoot "CLAUDE-blazor-ui.md") -Destination (Join-Path $TargetDir "CLAUDE-blazor-ui.md")
    $blazorPackages = [ordered]@{
        "bunit" = "2.9.0"
        "Microsoft.AspNetCore.Components.Web" = "10.0.10"
        "Microsoft.AspNetCore.Components.WebAssembly" = "10.0.10"
        "Microsoft.AspNetCore.Components.WebAssembly.DevServer" = "10.0.10"
    }
    foreach ($id in $blazorPackages.Keys) {
        Add-PackageVersion -PackageId $id -Version $blazorPackages[$id]
    }
}

if ($IncludeAspire) {
    Copy-IfAbsent -Source (Join-Path $templateRoot "CLAUDE-aspire.md") -Destination (Join-Path $TargetDir "CLAUDE-aspire.md")
    $appHostDir = Join-Path $TargetDir "src/$ProjectName.AppHost"
    Copy-IfAbsent -Source (Join-Path $templateRoot "aspire/AppHost.csproj") -Destination (Join-Path $appHostDir "$ProjectName.AppHost.csproj")
    Copy-IfAbsent -Source (Join-Path $templateRoot "aspire/Program.cs") -Destination (Join-Path $appHostDir "Program.cs")
    Copy-IfAbsent -Source (Join-Path $templateRoot "aspire/Properties/launchSettings.json") -Destination (Join-Path $appHostDir "Properties/launchSettings.json")

    # The AppHost has no testable logic; keep it out of the coverage metric. ci.yaml is
    # copied verbatim and never overwritten, so patch the target's copy idempotently.
    $ciPath = Join-Path $TargetDir ".github/workflows/ci.yaml"
    $glob = "**/$ProjectName.AppHost/**"
    $anchor = "**/samples/**,"
    $ciManual = "add '$glob' to SONAR_EXCLUSIONS manually"
    if (-not (Test-Path $ciPath)) {
        $skipped += "$ciPath ($ciManual)"
    } else {
        $ci = [System.IO.File]::ReadAllText($ciPath)
        # Touch only the SONAR_EXCLUSIONS value (coverage); a glob mentioned elsewhere, or the
        # same sequence inside SONAR_ANALYSIS_EXCLUSIONS, must neither suppress nor receive it.
        $m = [regex]::Match($ci, '(?m)^(\s*SONAR_EXCLUSIONS:\s*")([^"\r\n]*)(")')
        if (-not $m.Success) {
            $skipped += "$ciPath (SONAR_EXCLUSIONS not found in the expected form; $ciManual)"
        } elseif ($m.Groups[2].Value.Split(",") -contains $glob) {
            # already excluded
        } else {
            $value = $m.Groups[2].Value
            if ($value.Contains($anchor)) {
                $value = $value.Replace($anchor, "$glob,$anchor")
            } elseif ($value) {
                $value = "$value,$glob"
            } else {
                $value = $glob
            }
            $ci = $ci.Substring(0, $m.Groups[2].Index) + $value + $ci.Substring($m.Groups[2].Index + $m.Groups[2].Length)
            [System.IO.File]::WriteAllText($ciPath, $ci, (New-Object System.Text.UTF8Encoding($false)))
            $copied += "$ciPath (added $glob to SONAR_EXCLUSIONS)"
        }
    }
}

# 3b. Solution, projects, solution membership and project references (dotnet CLI).
$dotnetScaffolded = $false
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    $skipped += "solution and projects (dotnet CLI not found; scaffold them manually)"
    Write-Warning "dotnet CLI not found: no solution or projects were created."
} else {
    $dotnetScaffolded = $true
    # Run from the target so its pinned global.json (not the caller's cwd) selects the SDK.
    Push-Location $TargetDir
    try {
        $slnx = Join-Path $TargetDir "$ProjectName.slnx"
        if (Test-Path $slnx) {
            $skipped += $slnx
        } else {
            Invoke-Dotnet @("new", "sln", "--format", "slnx", "-n", $ProjectName, "-o", $TargetDir)
            $copied += $slnx
        }

        # Relative csproj paths of every scaffold project, created or already present; any
        # not yet in the solution are added at the end, so a re-run repairs membership.
        $members = @()
        function New-SolutionProject {
            param([string] $Template, [string] $Name, [string] $Folder, [string[]] $References = @(), [string[]] $PackageIds = @())
            # A referenced project that is absent (e.g. its folder was skipped as non-empty)
            # would make `dotnet add reference` abort the run; skip this project instead.
            $ownCsproj = Join-Path $TargetDir "$Folder/$Name/$Name.csproj"
            if (-not (Test-Path $ownCsproj)) {
                $absent = @($References | Where-Object { -not (Test-Path (Join-Path $TargetDir "src/$_/$_.csproj")) })
                if ($absent.Count -gt 0) {
                    $script:skipped += "$Folder/$Name (not created: referenced project(s) missing: $($absent -join ', '))"
                    return
                }
            }
            $csproj = New-ScaffoldProject -Template $Template -Name $Name -Folder $Folder -PackageIds $PackageIds
            if ($csproj) {
                foreach ($ref in $References) {
                    Invoke-Dotnet @("add", $csproj, "reference", (Join-Path $TargetDir "src/$ref/$ref.csproj"))
                }
            }
        }

        $p = $ProjectName
        if ($IncludeDdd) {
            New-SolutionProject classlib "$p.Domain" src
            New-SolutionProject classlib "$p.Application" src @("$p.Domain")
            New-SolutionProject classlib "$p.Infrastructure" src @("$p.Application")
            New-SolutionProject classlib "$p.Domain.Tests" tests @("$p.Domain")
            New-SolutionProject classlib "$p.Application.Tests" tests @("$p.Application")
            New-SolutionProject classlib "$p.Infrastructure.Tests" tests @("$p.Infrastructure")
            New-SolutionProject classlib "$p.ArchitectureTests" tests @("$p.Domain", "$p.Application", "$p.Infrastructure") @("TngTech.ArchUnitNET", "TngTech.ArchUnitNET.xUnitV3")
        } else {
            New-SolutionProject classlib $p src
            New-SolutionProject classlib "$p.Tests" tests @($p)
        }
        if ($IncludeBlazorUi) {
            New-SolutionProject blazorwasm "$p.Blazor" src @("$p.Application")
            New-SolutionProject classlib "$p.Blazor.Tests" tests @("$p.Blazor") @("bunit")
        }
        if ($IncludeAspire -and (Test-Path (Join-Path $TargetDir "src/$p.AppHost/$p.AppHost.csproj"))) {
            $members += "src/$p.AppHost/$p.AppHost.csproj"
        }

        $listed = & dotnet sln $slnx list 2>&1
        if ($LASTEXITCODE -ne 0) { throw "dotnet sln list failed (exit $LASTEXITCODE):`n$($listed -join "`n")" }
        $listed = @($listed | ForEach-Object { ("$_".Replace([char]92, '/')).Trim() })
        $missing = @($members | Where-Object { $listed -notcontains $_ } | ForEach-Object { Join-Path $TargetDir $_ })
        if ($missing.Count -gt 0) {
            Invoke-Dotnet (@("sln", $slnx, "add") + $missing)
        }
    } finally {
        Pop-Location
    }
}

# 4. CLAUDE.md that imports the baseline (and modules), plus a project section stub.
$claudeMd = Join-Path $TargetDir "CLAUDE.md"
if (Test-Path $claudeMd) {
    $skipped += "$claudeMd (add '@CLAUDE-baseline.md' import manually)"
    if ($IncludeAspire -and -not ([System.IO.File]::ReadAllText($claudeMd).Contains("@CLAUDE-aspire.md"))) {
        $skipped += "$claudeMd (add '@CLAUDE-aspire.md' import manually)"
    }
} else {
    $lines = @(
        "# $ProjectName conventions",
        "",
        "Baseline conventions (imported below) come from farooq-teqniqly/claude-templates;",
        "update the template first, then re-sync the copy.",
        "",
        "@CLAUDE-baseline.md"
    )
    if ($IncludeDdd) { $lines += "@CLAUDE-domain-driven-design.md" }
    if ($IncludeBlazorUi) { $lines += "@CLAUDE-blazor-ui.md" }
    if ($IncludeAspire) { $lines += "@CLAUDE-aspire.md" }
    $lines += @(
        "",
        "## What this is",
        "",
        "TODO: one paragraph on what $ProjectName is.",
        "",
        "## Project-specific rules",
        "",
        "TODO: rules that apply only to this repo. Do not duplicate baseline content here."
    )
    [System.IO.File]::WriteAllText($claudeMd, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    $copied += $claudeMd
}

# 5. Activate the versioned hooks when the target is a git repo.
if (Test-Path (Join-Path $TargetDir ".git")) {
    & git -C $TargetDir config core.hooksPath .githooks
    Write-Host "git core.hooksPath set to .githooks"
}

Write-Host ""
Write-Host "Copied $($copied.Count) file(s):" -ForegroundColor Green
$copied | ForEach-Object { Write-Host "  + $_" }
if ($skipped.Count -gt 0) {
    Write-Host "Skipped $($skipped.Count) existing file(s):" -ForegroundColor Yellow
    $skipped | ForEach-Object { Write-Host "  = $_" }
}
Write-Host ""
$buildHint = if ($dotnetScaffolded) { ", then 'dotnet build $ProjectName.slnx'" } else { "" }
Write-Host "Next: fill in the TODO sections in CLAUDE.md, run 'dotnet tool restore'$buildHint."
