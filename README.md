# claude-templates

Baseline Claude Code configuration for new .NET and vanilla JavaScript projects: shared
CLAUDE.md conventions, reusable skills/commands, and starter build-infra files, extracted
from the common patterns across my repos (trakmark, SportsReferenceTools, dotnet-otel,
pr-center, cloudfare-identity, and others).

## Table of contents

- [Layout](#layout)
- [Bootstrapping a new project](#bootstrapping-a-new-project)
  - [With Claude Code](#with-claude-code)
  - [By hand](#by-hand)
  - [What the script does](#what-the-script-does)
  - [Vanilla JavaScript projects](#vanilla-javascript-projects)
  - [Required tooling](#required-tooling)
  - [Skills and workflow](#skills-and-workflow)
  - [CI path allowlist](#ci-path-allowlist)
  - [Post-bootstrap setup](#post-bootstrap-setup)
- [Local development](#local-development)
- [Updating conventions](#updating-conventions)

## Layout

| Path | What it is |
| --- | --- |
| `CLAUDE-baseline-dotnet.md` | Shared .NET conventions (stack defaults, code style, testing, commits). `{{PROJECT_NAME}}` is replaced at bootstrap. |
| `CLAUDE-domain-driven-design.md` | Optional module (`-IncludeDdd`, both stacks): domain modeling principles. |
| `CLAUDE-domain-driven-design-dotnet.md`, `CLAUDE-domain-driven-design-js.md` | Its companion for each stack: how to apply and enforce the principles there. |
| `starter/` | Files copied into a new repo: `Directory.Build.props`, `Directory.Packages.props`, `global.json`, `nuget.config`, `coverlet.runsettings`, `.config/dotnet-tools.json`, `.editorconfig`, `.gitattributes`, `.pr_agent.toml`, `.githooks/` (Conventional Commits and attribution, CSharpier, workflow/shell lint, and full-suite pre-push hooks), `.github/` (CI below), `.claude/settings.json` and `docs/agents/` (both below). |
| `starter/.claude/settings.json` | Enables the `mattpocock-skills` plugin (see [Skills and workflow](#skills-and-workflow)). |
| `starter/.claude/skills/pr-review-loop/` | Skill that waits for the review bots and CI on a pull request, then fixes or answers each finding (see [Skills and workflow](#skills-and-workflow)). |
| `starter/docs/agents/` | Configuration those skills read: issue tracker, triage labels, domain docs. |
| `starter/.github/workflows/` | `ci.yaml` (build, test, SonarCloud quality gate, actionlint/ShellCheck workflow lint; skips docs-only PRs via a path allowlist), `pr-description.yaml` (rejects default tool attribution in a PR description) and `docs-lint.yaml` (markdownlint-cli2 with the rules in `starter/.markdownlint-cli2.yaml`; runs on every PR and push to `main`, docs-only ones included). |
| `CLAUDE-baseline-js.md` | Shared vanilla JavaScript conventions (Node 22+, ES modules, Vitest, ESLint/Prettier, commits). `{{PROJECT_NAME}}` is replaced at bootstrap. Used by `-Stack js`. |
| `CLAUDE-vanilla-js-ui.md` | Optional module: framework-free browser UI conventions (no bundler, Bootstrap from a pinned CDN with SRI, DOM-safe rendering, accessibility, testability). Added by `-Stack js` for `frontend` and `both`. |
| `starter-js/` | JS counterpart of `starter/`: `package.json` is generated, the rest is `.editorconfig`, `.gitignore`, `.nvmrc`, ESLint/Prettier/Vitest config, `.pr_agent.toml`, `.githooks/` (Prettier + ESLint pre-commit, full-suite pre-push), `.github/` (Node CI, Dependabot), `sonar-project.properties` and `scripts/install-hooks.js`. The stack-neutral parts of `starter/` (`.claude/`, `docs/agents/`, `commit-msg` hook, `.gitattributes`, Markdown lint, PR description check) are reused, not duplicated. |
| `js-app/` | App scaffolds for `-Stack js`: `frontend/` (static `src/web`, a dev server), `api/` (Cloudflare Worker with a health route) and `both/` (the Worker config that serves `src/web` as static assets with the Worker on `/api/*`). `ddd/` is the ESLint rule for layer and bounded-context boundaries, added by `-IncludeDdd`. |
| `Initialize-Project.ps1` | Bootstrap script (Windows PowerShell 5.1 compatible). |
| `Complete-Bootstrap.ps1` | Checks the required tools before a bootstrap, and creates the triage labels and installs the skills plugin after it. |
| `skills/bootstrap-repo/` | Claude Code skill that runs the whole bootstrap (see [With Claude Code](#with-claude-code)), and `setup-sonarcloud.sh`, the wizard for the SonarCloud steps only a person can do. |
| `Protect-MainBranch.ps1` | Protects the default branch on GitHub after the first push (see [Post-bootstrap setup](#post-bootstrap-setup)). |

## Bootstrapping a new project

### With Claude Code

The `bootstrap-repo` skill reads the new repo and its issues, chooses the options, runs the scripts
below, fills in `CLAUDE.md` and the README, verifies the result, and takes it through the first pull
request to a protected `main`. It stops for your approval before it commits, merges or protects. It
covers what the scripts cover: one .NET or vanilla JavaScript project per repo.

Install it once, as a link, so that it always matches this checkout. From the root of this repo:

```powershell
New-Item -ItemType Directory -Force "$HOME\.claude\skills" | Out-Null
New-Item -ItemType Junction -Path "$HOME\.claude\skills\bootstrap-repo" -Target "$PWD\skills\bootstrap-repo"
```

On Linux or macOS: `mkdir -p ~/.claude/skills && ln -s "$PWD/skills/bootstrap-repo" ~/.claude/skills/`.

Then start Claude Code in a clone of the new repo and run `/bootstrap-repo`.

### By hand

From a clone of the new repo, with this repo cloned next to it, check the tools and your access first.
This writes nothing:

```powershell
git clone https://github.com/farooq-teqniqly/claude-templates
cd <your-new-repo>
..\claude-templates\Complete-Bootstrap.ps1 -TargetDir . [-Stack js] -CheckOnly
```

Then scaffold:

```powershell
..\claude-templates\Initialize-Project.ps1 -TargetDir . -ProjectName MyApp [-IncludeDdd]
dotnet tool restore
```

### What the script does

1. Copies everything under `starter/` into the repo (existing files are skipped, never
   overwritten), replacing `{{PROJECT_NAME}}` in the files that carry it -- currently
   `ci.yaml`, which references `<ProjectName>.slnx`.
2. Writes `CLAUDE-baseline.md` (the baseline with `{{PROJECT_NAME}}` replaced) and a
   `CLAUDE.md` that imports it via `@CLAUDE-baseline.md`, with TODO stubs for
   project-specific content.
3. Applies the optional flag:
   - `-IncludeDdd`: copies the DDD module and its .NET companion and imports both. Inserts `PackageVersion` entries
     for `TngTech.ArchUnitNET` and `TngTech.ArchUnitNET.xUnitV3` (0.13.4) into the target's
     `Directory.Packages.props`, for architecture tests.

   Notes:
   - Each `PackageVersion` entry is skipped if already pinned, and is applied even when
     `Directory.Packages.props` already existed.
4. Creates `<ProjectName>.slnx` and the projects with the dotnet CLI:
   - `src/<ProjectName>` and `tests/<ProjectName>.Tests` by default.
   - The layers, per-layer test projects and `<ProjectName>.ArchitectureTests` with
     `-IncludeDdd`.

   Behavior:
   - Existing projects are never modified, but any scaffold project missing from the
     solution is added on re-run.
   - A project whose referenced project is absent (e.g. its folder was skipped as
     non-empty) is skipped with a message.
   - Every project whose name ends in `Tests` gets the test stack from
     `Directory.Build.props` (by design).
   - Needs the `dotnet` CLI on `PATH`; otherwise this step is skipped with a warning.
5. Sets `git config core.hooksPath .githooks` so the Conventional Commits, CSharpier,
   lint, and full-suite pre-push hooks fire. The copied hooks and shell scripts are staged as
   executable, so they also run on Linux and macOS when committed from Windows. Outside a git
   repository the script prints the `git add --chmod=+x` command to run instead.

### Vanilla JavaScript projects

```powershell
..\claude-templates\Initialize-Project.ps1 -TargetDir . -ProjectName my-site -Stack js [-AppType frontend|api|both] [-IncludeDdd]
```

`-Stack js` replaces the .NET scaffolding (no solution, projects, or `Directory.*` files).
`-AppType` is rejected without `-Stack js`.

- **No framework, no bundler.** Front-end code is plain ES modules in `src/web/` that the
  browser loads as written. Bootstrap (and Bootstrap Icons) come from jsDelivr at a pinned
  version with a Subresource Integrity hash. `jsdom` is a dev dependency used only by tests.
- `-AppType frontend` (default): `src/web/{index.html,css,js}`, a sample module with a
  jsdom test, and `npm run dev` (a Node-built-ins static server, `scripts/serve.js`).
- `-AppType api`: a Cloudflare Worker (`src/index.js`, `/api/health`), `cloudflare.config.ts`,
  `npm run dev` (`cf dev`), `npm run build` (`cf build`) and `npm run deploy` (`cf deploy`).
  Cloudflare's [`cf` CLI](https://www.npmjs.com/package/cf) is in beta, so its commands and
  config can still change. `wrangler` stays a dev dependency because `cf` delegates to it. A
  project that still has a Wrangler config gets no `cloudflare.config.ts`; run `npx cf migrate`.
  Until then, `build`, `dev` and `deploy` scripts generated by the bootstrap fail.
- `-AppType both`: the two combined in one Worker. Static files in `src/web` are served by
  Workers assets (`wrangler.config.ts` names the directory); the Worker runs only for `/api/*`.
- `-IncludeDdd` (any `-AppType`): copies the DDD module and its JavaScript companion and imports both.
  Also adds `scripts/eslint-layer-boundaries.js` with its tests and enables it in
  `eslint.config.js`, so `npm run lint` fails on an import that breaks the layers or crosses
  bounded contexts. It creates no context folders; the companion file describes the layout. On an
  existing project, a config that differs from the starter's is left alone; the script reports that
  manual step, and a missing `eslint` or `vitest` dependency.
- `ProjectName` is a repo-style name of 1-63 characters (letters, digits, `.`, `_`, `-`; starts with a letter, ends
  with a letter or digit; 63 is the Cloudflare Worker name limit). The npm package and
  Worker name are its lowercase form with `.` and `_` mapped to `-`.
- The script runs `npm install` (when it created `package.json`) so `package-lock.json`
  exists for CI's `npm ci`; commit it. It uses npm 10, the major CI runs, through `npx` when
  another major is installed. Existing projects' dependencies are never touched.
- An existing `.gitignore` is kept, and any missing entries for secrets and local state
  (`.env*`, `.dev.vars*`, `.wrangler/`, `.cloudflare/`) are added at the top, so the
  project's own rules still win.
- Requires Node.js 22 or newer on `PATH` (22.19.0 or newer for `api` and `both`), plus the same actionlint and ShellCheck tooling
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
`.claude/settings.json` enables it, pinned to the commit of release 1.3.2, but each developer still
has to install it. `Complete-Bootstrap.ps1` does that for you. By hand, from the new repo:

```powershell
claude plugin marketplace add mattpocock/skills@d1478fcb140db0b93c0c8df17bcfd311844749d0
claude plugin install mattpocock-skills@mattpocock --scope project
```

The project scope keeps the skills out of your other repos. If the marketplace is already
registered from another ref, the first command fails; skip it, and that machine keeps its own
version. A commit pin needs Claude Code 2.1.324 or later. To move to a newer release, change the
commit here and in `starter/.claude/settings.json`.

The usual path from idea to merged code:

1. `/mattpocock-skills:grill-with-docs` -- settle the design and domain model; writes `GLOSSARY.md` and
   `docs/adr/`.
2. `/mattpocock-skills:to-spec`, then `/mattpocock-skills:to-tickets` -- publish the spec and its tickets as GitHub issues.
3. `/mattpocock-skills:implement <issue>` -- one ticket per fresh session, test first.
4. `/pr-review-loop` -- after opening the pull request, work through the bot findings and CI until it
   is ready for you to merge. It needs [jq](https://jqlang.org/download/) on `PATH`. Remove the bots
   you do not use from `.claude/skills/pr-review-loop/reviewers.txt`.

`docs/agents/` tells the skills where issues, labels and domain docs live. It is already filled
in for GitHub Issues with a single domain context; run
`/mattpocock-skills:setup-matt-pocock-skills` only to change
that.

### CI path allowlist

`ci.yaml` skips its build, test and lint jobs on docs-only pull requests, using an allowlist in the
`changes` job. `.githooks/pre-push` has the same list as a regex, and nothing checks that they
agree: when a new kind of build-affecting file is added, extend both in the same PR. Pushes to
`main` always run everything.

### Post-bootstrap setup

After bootstrapping, `ci.yaml` still needs `SONAR_TOKEN` in repository secrets and a
SonarCloud project whose key matches `SONAR_PROJECT_KEY` -- or delete the
`sonarqube-analysis` job and drop the fork guard on the `Run tests` step so tests run for
every PR.

The first analysis of a new SonarCloud project can fail the quality gate with nothing wrong in
the code (the gate status is `NONE`, with no conditions). Rerun the failed job once.

For SonarCloud, `setup-sonarcloud.sh` walks you through creating the project, turning off its automatic
analysis (CI analysis fails while it is on) and storing the token as a secret. Run it in a terminal;
on Windows name Git's bash, because plain `bash` can be WSL's:

```powershell
& "C:\Program Files\Git\bin\bash.exe" ..\claude-templates\skills\bootstrap-repo\setup-sonarcloud.sh .
```

Create the triage labels the skills use and install the [skills plugin](#skills-and-workflow). It is
safe to run again, and skips what is already there:

```powershell
..\claude-templates\Complete-Bootstrap.ps1 -TargetDir . [-Stack js]
```

Once the bootstrap files are pushed, protect the default branch. The script needs an
authenticated [gh](https://cli.github.com/) with admin rights on the repo. Preview first, which
writes nothing:

```powershell
..\claude-templates\Protect-MainBranch.ps1 -TargetDir . -WhatIf
```

Then apply:

```powershell
..\claude-templates\Protect-MainBranch.ps1 -TargetDir .
```

The script creates one ruleset named `main` with no bypass. Changes then reach the branch only
through pull requests, merged by squash, that pass the `changes`, `build`, `workflow-lint`,
`sonarqube-analysis` and GitGuardian checks, plus `docs-lint` and `attribution` where the repo has
`docs-lint.yaml` and `pr-description.yaml`. The ruleset does not require a branch to be up to date
before merging. Jobs you removed are not required. Pass `-SkipGitGuardian` if the GitGuardian app is
not installed on the repo. To get past a failing check you have to edit the ruleset.

A required check is matched by its job ID. Giving one of those jobs a `name:` or a matrix stops
the check from reporting and blocks every pull request. A `paths` filter on the `pull_request`
trigger of `docs-lint.yaml` or `pr-description.yaml` blocks the pull requests it filters out.

An existing `main` ruleset is kept, with a warning. `-Force` overwrites the whole ruleset with
the script's values, so other rules and required checks are removed and settings such as
approvals and bypass actors are reset; there is no undo. The script never changes classic
branch protection, which still applies alongside the ruleset, including its own required checks
and any up-to-date requirement. GitHub offers rulesets on private repos only with a paid plan.

A repo protected by an earlier version of this script has its required checks in classic
protection, not in the ruleset. Run with `-Force -WhatIf`, then with `-Force`, check the ruleset
in the repository settings, and only then remove classic protection. The ruleset does not carry
over classic requirements such as approvals, code owner review, resolved conversations, signed
commits, an up-to-date branch or push restrictions; keep classic protection if you still need any
of them.

A .NET repo bootstrapped from an earlier version of the starter fails `sonarqube-analysis` on
Dependabot pull requests, which cannot read `SONAR_TOKEN`, and so cannot merge them. Copy the
`Run tests` and `sonarqube-analysis` conditions from `starter/.github/workflows/ci.yaml`, or add
`SONAR_TOKEN` as a Dependabot secret.

## Local development

CI lints this repo's own Markdown with the starter's rules. Run the same check with:

```powershell
npx markdownlint-cli2@0.25.0 --config starter/.markdownlint-cli2.yaml "starter*/**/*.md" "skills/**/*.md"
```

The starter git hooks are covered by `tests/Git-Hooks.Tests.ps1`, which makes real commits in
temp repositories and takes about a minute; it needs `git` and `sh` on `PATH`. One test runs the
real CSharpier, so it also needs the .NET SDK and access to NuGet to restore the pinned tool.

`Initialize-Project.ps1` is covered by Pester 5 tests in `tests/Initialize-Project.Tests.ps1`.
They scaffold into temp directories and call the real dotnet CLI, so you need the .NET SDK
version pinned in `starter/global.json` (10.0.300 or a later feature band) on `PATH`. The
`-Stack js` tests also run `npm install`, `npm ci --ignore-scripts`, lint, format check, tests and
the Worker build in each scaffold, so they need Node.js 22.19.0 or newer and network access. CI runs
them on Linux with Pester 5.7.1, and skips them on pull requests that change none of the
paths filtered in `.github/workflows/pester.yml`. The `pr-review-loop` tests in
`tests/Pr-Review-Loop.Tests.ps1` need `bash`, `jq` and GNU `timeout` (on macOS, install coreutils), and the SonarCloud wizard tests in
`tests/Setup-SonarCloud.Tests.ps1` need `bash`.

```powershell
# One-time: install Pester 5 (the Windows PowerShell 5.1 built-in is Pester 3 and won't work)
Install-Module Pester -RequiredVersion 5.7.1 -Force -Scope CurrentUser -SkipPublisherCheck

# From the repo root: run all tests
Invoke-Pester -Path tests -Output Detailed

# Run a single test by name (wildcards allowed)
Invoke-Pester -Path tests -FullNameFilter '*IncludeDdd*' -Output Detailed
```

PowerShell 7 (`pwsh`) is required to run the tests: the test helper launches the script
through `pwsh`. The script itself remains Windows PowerShell 5.1 compatible.

## Updating conventions

Edit `CLAUDE-baseline-dotnet.md` here first, then re-sync the `CLAUDE-baseline.md` copies
in consuming repos. Repo `CLAUDE.md` files hold only project-specific rules and never
duplicate baseline content.
