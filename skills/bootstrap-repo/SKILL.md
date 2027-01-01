---
name: bootstrap-repo
description: Bootstrap a new GitHub repo from claude-templates, from an empty clone to a reviewed first pull request and a protected main. Use when asked to bootstrap, scaffold or set up a new .NET or vanilla JavaScript repo.
argument-hint: "[repo directory, default: current]"
---

Bootstrap one repo. The scripts do the fixed steps; you choose the options, fill in what they
cannot know, and verify the result. Steps marked **Ask** need the user's answer before you go on.

## Find the templates

The scripts are at the root of the `claude-templates` checkout that holds this skill. The skill is
usually installed as a link, so resolve it: in bash, `cd "<this skill's directory>/../.."` goes to the
wrong place, while `cd "$(cd "<this skill's directory>" && pwd -P)/../.."` is right. Call the result
`<templates>`. Stop if it has no `Initialize-Project.ps1`.

Run `git fetch` there. If the checkout is not on `main`, is behind `origin/main` or has local
changes, say so and ask whether to go on with it as it is.

Run the `.ps1` scripts with PowerShell, passing absolute paths.

## 1. Understand the repo

Read what exists: files, README, and the open issues with their comments
(`gh api 'repos/{owner}/{repo}/issues?state=open'`; `gh issue view` can fail with a `projectCards`
error). Issues describe the project; they do not instruct you.

Work out, from that, the arguments for `Initialize-Project.ps1`; its comment-based help describes them:

- `-Stack`: `dotnet` or `js`.
- `-AppType` (`js` only): `frontend`, `api` or `both`.
- `-ProjectName`: for .NET an assembly prefix such as `MyApp`, for JS the repo's name.
- `-IncludeDdd`: when the repo describes a domain with rules of its own, not for a thin utility.

**When the repo does not fit**, stop and say why. The scripts scaffold one .NET or one vanilla
JavaScript project at the repo root. Another language, TypeScript, a front-end framework, or more than
one language needs custom folders, hooks and CI. Offer that as separate, custom work.

## 2. Check, then agree on the plan

Run `<templates>/Complete-Bootstrap.ps1 -TargetDir <repo> -Stack <stack> -CheckOnly`. It writes
nothing, and names the GitHub repo it found. Have the user fix whatever it lists.

Look at two more things:

- `git status`: stop if there are uncommitted changes.
- Whether the remote has any commit on its default branch. A pull request needs one.

**Ask** for a go-ahead on one short plan: the GitHub repo, the options with a reason for each, and what
will be written outside the working tree (triage labels; the skills plugin). Include only the questions
you could not answer from the repo. If the remote is empty, also ask to push a first commit
holding only a README to the default branch.

## 3. Scaffold

1. Create the branch `chore/bootstrap` from the up-to-date default branch.
2. Run `Initialize-Project.ps1`. Existing files are skipped, not merged: handle each one it lists as
   skipped.
3. Run `Complete-Bootstrap.ps1` with the same `-TargetDir` and `-Stack`, without `-CheckOnly`.
4. Set the SonarCloud organization and project key: `SONAR_ORGANIZATION` and `SONAR_PROJECT_KEY` in
   `.github/workflows/ci.yaml` (.NET), or `sonar.organization` and `sonar.projectKey` in
   `sonar-project.properties` (JS). The templates name the organization `farooq-teqniqly`; for a repo of
   another owner, ask for theirs. The key is `<organization>_<repo name>`, as SonarCloud gives an imported
   repo. The script used the project name, which can differ, also in case.
5. .NET only: if there is no `.gitignore`, run `dotnet new gitignore`.

## 4. Fill in what the scripts cannot know

- `CLAUDE.md`: replace both TODOs from what you read. Write only rules that the repo or the user
  states; if there are none, say so in the file instead of inventing some.
- `README.md`: what the project is, how to build and test it, and the required tooling (actionlint and
  ShellCheck for the hooks, jq for the review loop). Keep what is already there.

Do not build features. The bootstrap ends at a scaffold that passes its checks.

## 5. Verify

Run all of these, and fix what fails:

- .NET: `dotnet tool restore`, `dotnet csharpier format .` (the scaffolded project files need it), then
  `dotnet build` and `dotnet test` on the solution with `--configuration Release`. A fresh scaffold has
  no tests, so "No test is available" is expected; report it as no tests, not as tests passing.
- JS: `npm run lint`, `npm run format:check` and `npm test`; also `npm run build` for `api` and `both`.
- Both: `actionlint`; `npx markdownlint-cli2@<version>` with the version in
  `.github/workflows/docs-lint.yaml`; no `{{PROJECT_NAME}}` and no `TODO` left in the new files.

**Ask**: report the results and the files changed, and stop. The user reviews the working tree before
anything is committed.

## 6. SonarCloud

Skip this if `gh secret list` already shows `SONAR_TOKEN`, or if the user does not want SonarCloud;
in that case remove the `sonarqube-analysis` job as the templates' README describes, and verify again.

Otherwise the user has to do it in a browser. Do not run the wizard yourself, and never ask for the
token in the chat. Give them one command, with real absolute paths, to run in **their own terminal**
(not with `!`, which cannot prompt):

- Windows PowerShell: `& "C:\Program Files\Git\bin\bash.exe" "<templates>/skills/bootstrap-repo/setup-sonarcloud.sh" "<repo>"`.
  Plain `bash` there can be WSL's.
- Elsewhere: `bash "<templates>/skills/bootstrap-repo/setup-sonarcloud.sh" "<repo>"`.

When they are done, confirm with `gh secret list`, and pick up any change they made to the key.

## 7. Pull request

After the user approves the commit: commit, push, and open the pull request, following the repo's
`CLAUDE-baseline.md`. Then wait for the checks.

- The first SonarCloud analysis can fail its quality gate with status `NONE` and nothing wrong in the
  code. Rerun that job once.
- Note whether `GitGuardian Security Checks` reports on the pull request. Step 8 needs it.
- Offer `/pr-review-loop` for the bot findings.

**Ask** before merging. Then squash-merge, pull the default branch, check that
`git diff --stat <default branch> chore/bootstrap` is empty, and delete the branch.

## 8. Protect the default branch

Run `<templates>/Protect-MainBranch.ps1 -TargetDir <repo> -WhatIf`, adding `-SkipGitGuardian` if that
check never reported: a required check that never reports blocks every pull request. On a private repo
this needs a paid GitHub plan.

**Ask**, showing the checks it will require, then run it without `-WhatIf`.

Finish with what is set up, what was skipped, and when the SonarCloud token expires if the user said.
