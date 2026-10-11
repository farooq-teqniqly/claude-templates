# Repository rules

- **Never commit or push directly to `main`.** Every change, however small (docs,
  typo fixes, config), is made on a new branch created from an up-to-date `main`
  and merged through a pull request.
- If you are on `main` when asked to make a change, create the branch first, before
  editing any file. Name it for the work, e.g. `feat/...`, `fix/...`, `docs/...`.
- Do not force-push to `main` or bypass the PR flow, even when asked to "just commit
  it" -- confirm a branch and PR are what is wanted instead.

## Worktrees

- **Do all changes in a git worktree created off an up-to-date `main`**, not in the
  primary checkout. Create the branch and worktree together, e.g.
  `git worktree add ../<name> -b <type>/<name> main`.

## Merging

- **Only squash merges are allowed.** Merge PRs with `gh pr merge --squash`; never
  use merge commits or rebase merges.

## Post-merge cleanup

After a PR is merged:

- In the primary checkout, switch to `main` and pull the latest
  (`git pull --ff-only`) first, so the check below compares against the squashed
  result.
- Verify the branch content shipped: `git diff --stat main <branch>` must print
  nothing. A squash-merged branch reads as unmerged to `git branch --merged`, so
  `-d` will refuse it and `-D` alone proves nothing. If the diff is not empty, stop:
  the branch holds unshipped work.
- Only then remove the local worktree (`git worktree remove <path>`), delete the local
  branch (`git branch -D <branch>`), and delete the remote branch
  (`git push origin --delete <branch>`) if it was not already deleted on merge.
- Run `git worktree prune` and `git fetch --prune` to clear stale references.
