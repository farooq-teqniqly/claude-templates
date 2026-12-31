# Domain Modeling in .NET

How to apply `CLAUDE-domain-driven-design.md` in a .NET solution.

## Enforcing the rules

Layering and dependency rules should be enforced by architecture tests, not review alone. Use
ArchUnitNET (`TngTech.ArchUnitNET`, `TngTech.ArchUnitNET.xUnitV3`; pinned in
`Directory.Packages.props` by the starter script when that file exists) in a `<ProjectName>.ArchitectureTests` project. `Initialize-Project.ps1 -IncludeDdd` scaffolds this project (referencing the layer projects, packages without a `Version` attribute per central package management) and pins the packages.
