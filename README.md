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
| `CLAUDE-blazor-ui.md` | Optional module: Blazor WebAssembly UI conventions (asset delivery, icons, navigation, testability, component accessibility and required parameters, editable rows, styling). Pairs with the DDD module. |
| `openspec-idea-template.md` | Template for OpenSpec idea docs. |
| `starter/` | Files copied into a new repo: `Directory.Build.props`, `Directory.Packages.props`, `global.json`, `nuget.config`, `coverlet.runsettings`, `.config/dotnet-tools.json`, `.editorconfig`, `.gitattributes`, `.pr_agent.toml`, `.githooks/` (Conventional Commits, CSharpier, workflow/shell lint, and full-suite pre-push hooks), `.github/` (CI below), and `.claude/` (skills + commands below). |
| `starter/.claude/skills/` | `openspec-*` suite (7). |
| `starter/.claude/commands/opsx/` | Short-form OpenSpec slash commands. |
| `starter/.github/workflows/` | `ci.yaml` (build, test, SonarCloud quality gate, actionlint/ShellCheck workflow lint; skips docs-only PRs via a path allowlist, with a `verify-path-allowlists-sync` job guarding the two copies of that list) and `openspec-archive-check.yml` (fails a PR that leaves a completed OpenSpec change unarchived). |
| `Initialize-Project.ps1` | Bootstrap script (Windows PowerShell 5.1 compatible). |

## Bootstrapping a new project

```powershell
git clone https://github.com/farooq-teqniqly/claude-templates
cd <your-new-repo>
..\claude-templates\Initialize-Project.ps1 -TargetDir . -ProjectName MyApp [-IncludeDdd] [-IncludePm] [-IncludeBlazorUi]
dotnet tool restore
```

The script:

1. Copies everything under `starter/` into the repo (existing files are skipped, never
   overwritten), replacing `{{PROJECT_NAME}}` in the files that carry it -- currently
   `ci.yaml`, which references `<ProjectName>.slnx`.
2. Writes `CLAUDE-baseline.md` (the baseline with `{{PROJECT_NAME}}` replaced) and a
   `CLAUDE.md` that imports it via `@CLAUDE-baseline.md`, with TODO stubs for
   project-specific content.
3. Optionally copies the DDD / PM / Blazor UI modules and imports them too
   (`-IncludeBlazorUi` implies `-IncludeDdd`). `-IncludeBlazorUi` also inserts
   `PackageVersion` entries for `bunit` (2.9.0) and `Microsoft.AspNetCore.Components.Web`,
   `...WebAssembly` and `...WebAssembly.DevServer` (10.0.10) into the target's
   `Directory.Packages.props` (each skipped if already pinned, and applied even when the
   file already existed).
4. Sets `git config core.hooksPath .githooks` so the Conventional Commits, CSharpier,
   lint, and full-suite pre-push hooks fire.

The hooks and the `workflow-lint` CI job need
[actionlint](https://github.com/rhysd/actionlint/releases) and
[ShellCheck](https://github.com/koalaman/shellcheck/releases) on `PATH` -- both are single
binaries. Committing a workflow or shell script without them fails rather than silently
skipping the lint, so document them in the new repo's README as required tooling.

`ci.yaml`'s docs-only skip is an allowlist kept in two places (`on.push.paths` and the
`changes` job filter), plus a third regex copy in `.githooks/pre-push`. In repos created
from the starter, mark the `verify-path-allowlists-sync` job as a **required status check**
on `main` (branch protection) so drift between the lists is blocked, not just flagged. When
a new kind of build-affecting file is added, extend all three copies in the same PR.

After bootstrapping, `ci.yaml` still needs `SONAR_TOKEN` in repository secrets and a
SonarCloud project whose key matches `SONAR_PROJECT_KEY` -- or delete the
`sonarqube-analysis` job and drop the fork guard on the `Run tests` step so tests run for
every PR.

`CLAUDE-product-manager.md` (`-IncludePm`) adds always-on PM review context; it is opt-in.

## Updating conventions

Edit `CLAUDE-baseline-dotnet.md` here first, then re-sync the `CLAUDE-baseline.md` copies
in consuming repos. Repo `CLAUDE.md` files hold only project-specific rules and never
duplicate baseline content.
