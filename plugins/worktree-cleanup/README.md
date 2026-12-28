# worktree-cleanup

Removes git worktrees once their pull request has merged, so agents stop filling the disk.

On the first Claude Code session each day it checks the repos in `~/Desktop` and every repo a session has started in. A worktree is removed only if its PR merged at that exact commit, it has no uncommitted changes, and nothing is using it. The full list of checks is at the top of `scripts/worktree-cleanup.sh`. Gitignored files in a removed worktree are deleted with it. Local branches are kept.

**It deletes without asking.** To see what it would remove first, set `WORKTREE_CLEANUP_DRY_RUN=1` in your shell before you start Claude Code, then read the log.

It also adds `node_modules` to your global git ignore file and gives agents the worktree rules.

It only looks at pull requests you opened. Each computer needs `git`, `jq`, `lsof` and a signed-in `gh`. If one is missing, nothing is removed. On Windows, use WSL.

## Install

```sh
claude plugin marketplace add kevin9foong/awesome_ai
claude plugin install worktree-cleanup@awesome-ai
```

## Use

- Log: `~/.cache/claude-worktree-cleanup/log`
- Keep one worktree: `git worktree lock <path>`
