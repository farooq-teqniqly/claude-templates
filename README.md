# claude-templates

Baseline Claude Code configuration for new .NET projects: shared CLAUDE.md conventions,
reusable skills/commands, and starter build-infra files, extracted from the common
patterns across my repos (trakmark, SportsReferenceTools, dotnet-otel, pr-center, and
others).

## Layout

| Path | What it is |
| --- | --- |
| `CLAUDE-baseline-dotnet.md` | Shared .NET conventions (stack defaults, code style, testing, commits). `{{PROJECT_NAME}}` is replaced at bootstrap. |
| `CLAUDE-domain-driven-design.md` | Optional module: domain modeling principles. |
| `CLAUDE-product-manager.md` | Optional module: senior-PM spec review behavior. |
| `openspec-idea-template.md` | Template for OpenSpec idea docs. |
| `starter/` | Files copied verbatim into a new repo: `Directory.Build.props`, `Directory.Packages.props`, `global.json`, `nuget.config`, `dotnet-tools.json`, `.editorconfig`, `.gitattributes`, `.githooks/` (Conventional Commits + CSharpier hooks), and `.claude/` (skills + commands below). |
| `starter/.claude/skills/` | `openspec-*` suite (7), `triage-bot-comments`, `coverage-report`, `verify-pr-checklist`. |
| `starter/.claude/commands/opsx/` | Short-form OpenSpec slash commands. |
| `Initialize-Project.ps1` | Bootstrap script (Windows PowerShell 5.1 compatible). |

## Bootstrapping a new project

```powershell
git clone https://github.com/farooq-teqniqly/claude-templates
cd <your-new-repo>
..\claude-templates\Initialize-Project.ps1 -TargetDir . -ProjectName MyApp [-IncludeDdd] [-IncludePm]
dotnet tool restore
```

The script:

1. Copies everything under `starter/` into the repo (existing files are skipped, never
   overwritten).
2. Writes `CLAUDE-baseline.md` (the baseline with `{{PROJECT_NAME}}` replaced) and a
   `CLAUDE.md` that imports it via `@CLAUDE-baseline.md`, with TODO stubs for
   project-specific content.
3. Optionally copies the DDD / PM modules and imports them too.
4. Sets `git config core.hooksPath .githooks` so the Conventional Commits and CSharpier
   hooks fire.

## Updating conventions

Edit `CLAUDE-baseline-dotnet.md` here first, then re-sync the `CLAUDE-baseline.md` copies
in consuming repos. Repo `CLAUDE.md` files hold only project-specific rules and never
duplicate baseline content.
