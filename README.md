# claude-templates

Baseline Claude Code configuration for new .NET and vanilla JavaScript projects: shared
CLAUDE.md conventions, reusable skills/commands, and starter build-infra files, extracted
from the common patterns across my repos (trakmark, SportsReferenceTools, dotnet-otel,
pr-center, cloudfare-identity, and others).

## Table of contents

- [Layout](#layout)
- [Bootstrapping a new project](#bootstrapping-a-new-project)
  - [What the script does](#what-the-script-does)
  - [Vanilla JavaScript projects](#vanilla-javascript-projects)
  - [Required tooling](#required-tooling)
  - [Skills and workflow](#skills-and-workflow)
  - [CI path allowlists](#ci-path-allowlists)
  - [Post-bootstrap setup](#post-bootstrap-setup)
- [Local development](#local-development)
- [Updating conventions](#updating-conventions)

## Layout

| Path | What it is |
| --- | --- |
| `CLAUDE-baseline-dotnet.md` | Shared .NET conventions (stack defaults, code style, testing, commits). `{{PROJECT_NAME}}` is replaced at bootstrap. |
| `CLAUDE-domain-driven-design.md` | Optional module: domain modeling principles. |
| `CLAUDE-blazor-ui.md` | Optional module: Blazor WebAssembly UI conventions (asset delivery, icons, navigation, testability, component accessibility and required parameters, editable rows, styling). Pairs with the DDD module. |
| `CLAUDE-aspire.md` | Optional module: .NET Aspire AppHost conventions (local-dev orchestration only, fixed ports, solution exemption). |
| `aspire/` | Generic AppHost skeleton (`.csproj`, `Program.cs`, `launchSettings.json`) scaffolded by `-IncludeAspire`; no resource wiring. |
| `starter/` | Files copied into a new repo: `Directory.Build.props`, `Directory.Packages.props`, `global.json`, `nuget.config`, `coverlet.runsettings`, `.config/dotnet-tools.json`, `.editorconfig`, `.gitattributes`, `.pr_agent.toml`, `.githooks/` (Conventional Commits, CSharpier, workflow/shell lint, and full-suite pre-push hooks), `.github/` (CI below), `.claude/settings.json` and `docs/agents/` (both below). |
| `starter/.claude/settings.json` | Enables the `mattpocock-skills` plugin (see [Skills and workflow](#skills-and-workflow)). |
| `starter/docs/agents/` | Configuration those skills read: issue tracker, triage labels, domain docs. |
| `starter/.github/workflows/` | `ci.yaml` (build, test, SonarCloud quality gate, actionlint/ShellCheck workflow lint; skips docs-only PRs via a path allowlist, with a `verify-path-allowlists-sync` job guarding the two copies of that list). |
| `CLAUDE-baseline-js.md` | Shared vanilla JavaScript conventions (Node 22+, ES modules, Vitest, ESLint/Prettier, commits). `{{PROJECT_NAME}}` is replaced at bootstrap. Used by `-Stack js`. |
| `CLAUDE-vanilla-js-ui.md` | Optional module: framework-free browser UI conventions (no bundler, Bootstrap from a pinned CDN with SRI, DOM-safe rendering, accessibility, testability). Added by `-Stack js` for `frontend` and `both`. |
| `starter-js/` | JS counterpart of `starter/`: `package.json` is generated, the rest is `.editorconfig`, `.gitignore`, `.nvmrc`, ESLint/Prettier/Vitest config, `.pr_agent.toml`, `.githooks/` (Prettier + ESLint pre-commit, full-suite pre-push), `.github/` (Node CI, Dependabot), `sonar-project.properties` and `scripts/install-hooks.js`. The stack-neutral parts of `starter/` (`.claude/`, `docs/agents/`, `commit-msg` hook, `.gitattributes`, allowlist-sync scripts) are reused, not duplicated. |
| `js-app/` | App scaffolds for `-Stack js`: `frontend/` (static `src/web`, a dev server), `api/` (Cloudflare Worker with a health route) and `both/` (the `wrangler.jsonc` that serves `src/web` as static assets with the Worker on `/api/*`). |
| `Initialize-Project.ps1` | Bootstrap script (Windows PowerShell 5.1 compatible). |

## Bootstrapping a new project

```powershell
git clone https://github.com/farooq-teqniqly/claude-templates
cd <your-new-repo>
..\claude-templates\Initialize-Project.ps1 -TargetDir . -ProjectName MyApp [-IncludeDdd] [-IncludeBlazorUi] [-IncludeAspire]
dotnet tool restore
```

### What the script does

1. Copies everything under `starter/` into the repo (existing files are skipped, never
   overwritten), replacing `{{PROJECT_NAME}}` in the files that carry it -- currently
   `ci.yaml`, which references `<ProjectName>.slnx`.
2. Writes `CLAUDE-baseline.md` (the baseline with `{{PROJECT_NAME}}` replaced) and a
   `CLAUDE.md` that imports it via `@CLAUDE-baseline.md`, with TODO stubs for
   project-specific content.
3. Applies the optional flags:
   - `-IncludeDdd`: copies the DDD module and imports it. Inserts `PackageVersion` entries
     for `TngTech.ArchUnitNET` and `TngTech.ArchUnitNET.xUnitV3` (0.13.4) into the target's
     `Directory.Packages.props`, for architecture tests.
   - `-IncludeBlazorUi`: copies the Blazor UI module and imports it; implies `-IncludeDdd`.
     Inserts `PackageVersion` entries for `bunit` (2.9.0) and
     `Microsoft.AspNetCore.Components.Web`, `...WebAssembly` and `...WebAssembly.DevServer`
     (10.0.10) into the target's `Directory.Packages.props`.
   - `-IncludeAspire`: copies `CLAUDE-aspire.md`, scaffolds `src/<ProjectName>.AppHost` from
     `aspire/` (Aspire SDK 13.6.4), and adds `**/<ProjectName>.AppHost/**` to the target
     `ci.yaml`'s `SONAR_EXCLUSIONS`. Run the stack with
     `dotnet run --project src/<ProjectName>.AppHost`.

   Notes:
   - Each `PackageVersion` entry is skipped if already pinned, and is applied even when
     `Directory.Packages.props` already existed.
   - The Aspire SDK supplies `Aspire.Hosting.AppHost` implicitly; do not pin it centrally
     (NU1009). Add `Aspire.Hosting.*` integrations and resources yourself.
4. Creates `<ProjectName>.slnx` and the projects with the dotnet CLI:
   - `src/<ProjectName>` and `tests/<ProjectName>.Tests` by default.
   - The layers, per-layer test projects and `<ProjectName>.ArchitectureTests` with
     `-IncludeDdd`.
   - `.Blazor` and `.Blazor.Tests` with `-IncludeBlazorUi`.
   - The AppHost, added to the solution, with `-IncludeAspire`.

   Behavior:
   - Existing projects are never modified, but any scaffold project missing from the
     solution is added on re-run.
   - A project whose referenced project is absent (e.g. its folder was skipped as
     non-empty) is skipped with a message.
   - Every project whose name ends in `Tests` gets the test stack from
     `Directory.Build.props` (by design).
   - Needs the `dotnet` CLI on `PATH`; otherwise this step is skipped with a warning.
5. Sets `git config core.hooksPath .githooks` so the Conventional Commits, CSharpier,
   lint, and full-suite pre-push hooks fire.

### Vanilla JavaScript projects

```powershell
..\claude-templates\Initialize-Project.ps1 -TargetDir . -ProjectName my-site -Stack js [-AppType frontend|api|both]
```

`-Stack js` replaces the .NET scaffolding (no solution, projects, or `Directory.*` files)
and rejects `-IncludeDdd`, `-IncludeBlazorUi` and `-IncludeAspire`. `-AppType` is rejected
without `-Stack js`.

- **No framework, no bundler.** Front-end code is plain ES modules in `src/web/` that the
  browser loads as written. Bootstrap (and Bootstrap Icons) come from jsDelivr at a pinned
  version with a Subresource Integrity hash. `jsdom` is a dev dependency used only by tests.
- `-AppType frontend` (default): `src/web/{index.html,css,js}`, a sample module with a
  jsdom test, and `npm run dev` (a Node-built-ins static server, `scripts/serve.js`).
- `-AppType api`: a Cloudflare Worker (`src/index.js`, `/api/health`), `wrangler.jsonc`,
  `npm run dev` (`wrangler dev`) and `npm run build` (`wrangler deploy --dry-run`).
- `-AppType both`: the two combined in one Worker. Static files in `src/web` are served by
  Workers assets; the Worker runs only for `/api/*`.
- `ProjectName` is a repo-style name of 1-63 characters (letters, digits, `.`, `_`, `-`; starts with a letter, ends
  with a letter or digit; 63 is the Cloudflare Worker name limit). The npm package and
  Worker name are its lowercase form with `.` and `_` mapped to `-`.
- The script runs `npm install` (when it created `package.json`) so `package-lock.json`
  exists for CI's `npm ci`; commit it. Existing projects' dependencies are never touched.
- Requires Node.js 22 or newer on `PATH`, plus the same actionlint and ShellCheck tooling
  described below. D1 bindings and a deploy workflow are project-specific and not scaffolded;
  see [cloudfare-identity](https://github.com/farooq-teqniqly/cloudfare-identity) for a
  worked example.

### Required tooling

The hooks and the `workflow-lint` CI job need
[actionlint](https://github.com/rhysd/actionlint/releases) and
[ShellCheck](https://github.com/koalaman/shellcheck/releases) on `PATH` -- both are single
binaries. Committing a workflow or shell script without them fails rather than silently
skipping the lint, so document them in the new repo's README as required tooling.

### Skills and workflow

New repos use [Matt Pocock's skills](https://github.com/mattpocock/skills), a Claude Code plugin.
`.claude/settings.json` enables it at a pinned release, but Claude Code still has to install it
once per machine:

```powershell
claude plugin marketplace add mattpocock/skills@v1.3.2
claude plugin install mattpocock-skills@mattpocock
```

To move to a newer release, change the tag here and in `starter/.claude/settings.json`. A machine
that already has the marketplace registered keeps its own version.

The usual path from idea to merged code:

1. `/grill-with-docs` -- settle the design and domain model; writes `GLOSSARY.md` and
   `docs/adr/`.
2. `/to-spec`, then `/to-tickets` -- publish the spec and its tickets as GitHub issues.
3. `/implement <issue>` -- one ticket per fresh session, test first.

`docs/agents/` tells the skills where issues, labels and domain docs live. It is already filled
in for GitHub Issues with a single domain context; run `/setup-matt-pocock-skills` only to change
that.

### CI path allowlists

`ci.yaml`'s docs-only skip is an allowlist kept in two places (`on.push.paths` and the
`changes` job filter), plus a third regex copy in `.githooks/pre-push`. In repos created
from the starter, mark the `verify-path-allowlists-sync` job as a **required status check**
on `main` (branch protection) so drift between the lists is blocked, not just flagged. When
a new kind of build-affecting file is added, extend all three copies in the same PR.

### Post-bootstrap setup

After bootstrapping, `ci.yaml` still needs `SONAR_TOKEN` in repository secrets and a
SonarCloud project whose key matches `SONAR_PROJECT_KEY` -- or delete the
`sonarqube-analysis` job and drop the fork guard on the `Run tests` step so tests run for
every PR.

Create the triage labels the skills use (`wontfix` exists in every new GitHub repo):

```powershell
"needs-triage", "needs-info", "ready-for-agent", "ready-for-human" |
    ForEach-Object { gh label create $_ }
```

## Local development

`Initialize-Project.ps1` is covered by Pester 5 tests in `tests/Initialize-Project.Tests.ps1`.
They scaffold into temp directories and call the real dotnet CLI, so you need the .NET SDK
version pinned in `starter/global.json` (10.0.300 or a later feature band) on `PATH`. The
`-Stack js` tests also run `npm install`, lint, format check, tests and the Worker build in
each scaffold, so they need Node.js 22 or newer and network access. CI runs them on Linux with
Pester 5.7.1.

```powershell
# One-time: install Pester 5 (the Windows PowerShell 5.1 built-in is Pester 3 and won't work)
Install-Module Pester -RequiredVersion 5.7.1 -Force -Scope CurrentUser -SkipPublisherCheck

# From the repo root: run all tests
Invoke-Pester -Path tests -Output Detailed

# Run a single test by name (wildcards allowed)
Invoke-Pester -Path tests -FullNameFilter '*Aspire*' -Output Detailed
```

PowerShell 7 (`pwsh`) is required to run the tests: the test helper launches the script
through `pwsh`. The script itself remains Windows PowerShell 5.1 compatible.

## Updating conventions

Edit `CLAUDE-baseline-dotnet.md` here first, then re-sync the `CLAUDE-baseline.md` copies
in consuming repos. Repo `CLAUDE.md` files hold only project-specific rules and never
duplicate baseline content.
