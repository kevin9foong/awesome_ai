#!/bin/bash
# $1 is the hook event. Gives the agent the worktree rules; on SessionStart it also
# prepares git and starts the daily cleanup in the background.
set -u
here=$(cd "$(dirname "$0")" && pwd)

if [ "$1" = SessionStart ]; then
  # "node_modules/" in a .gitignore does not match a symlink, so a worktree with a
  # symlinked node_modules looks dirty and never gets cleaned. Ignore the bare name.
  ignore=$(git config --global --type=path core.excludesFile 2>/dev/null)
  ignore=${ignore:-${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore}
  if ! grep -qx node_modules "$ignore" 2>/dev/null; then
    mkdir -p "$(dirname "$ignore")"
    [ -s "$ignore" ] && [ -n "$(tail -c 1 "$ignore")" ] && echo >>"$ignore"
    echo node_modules >>"$ignore"
  fi

  # Remember this repo, so cleanup finds it wherever it lives on this machine.
  state="$HOME/.cache/claude-worktree-cleanup"
  mkdir -p "$state"
  common=$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  case "$common" in
    */.git) grep -qxF "${common%/.git}" "$state/repos" 2>/dev/null || echo "${common%/.git}" >>"$state/repos" ;;
  esac

  nohup bash "$here/../scripts/worktree-cleanup.sh" --daily >/dev/null 2>&1 </dev/null &
fi

printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' "$1" \
  "Worktree rules: create git worktrees only through Claude's built-in worktree support, not git worktree add. When the work is pushed and you no longer need a worktree you created, run git worktree remove <path>. Never use --force."
