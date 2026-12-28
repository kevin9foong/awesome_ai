#!/bin/bash
# Removes git worktrees whose work is finished. Started daily by hooks/start.sh. Usage:
#   worktree-cleanup.sh [--daily] [--dry-run] [repo ...]
# Default repos: those in ~/Desktop, plus every repo a Claude session has started in.
# WORKTREE_CLEANUP_DRY_RUN=1 makes every run a dry run. Needs git, gh (signed in), jq, lsof.
#
# A worktree is removed only when ALL of these hold:
#   - its branch's latest PR is merged, and HEAD is exactly the merged commit
#   - git reports no changed or untracked files (gitignored files do not count)
#   - it holds no local database (*.sqlite*, *.db)
#   - no process has a file or folder open in it
#   - no commit or checkout in it for 2 hours (the index is ignored: any git status refreshes it)
#   - no other worktree is nested in it or symlinks into it
# It never uses --force, and it leaves the local branch in place.
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export GIT_OPTIONAL_LOCKS=0
STATE="$HOME/.cache/claude-worktree-cleanup"
QUIET_MINUTES=120
daily=0; dry=${WORKTREE_CLEANUP_DRY_RUN:-0}
while [ $# -gt 0 ]; do
  case "$1" in
    --daily) daily=1 ;;
    --dry-run) dry=1 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) break ;;
  esac
  shift
done
mkdir -p "$STATE"

if [ $daily = 1 ]; then
  # mkdir is atomic, so only one session a day gets past this line.
  mkdir "$STATE/ran-$(date +%F)" 2>/dev/null || exit 0
  find "$STATE" -maxdepth 1 -type d -name 'ran-*' ! -name "ran-$(date +%F)" -exec rmdir {} +
  exec >>"$STATE/log" 2>&1
  echo "== $(date '+%F %T')"
fi

for c in git gh jq lsof; do
  command -v $c >/dev/null || { echo "$c is not installed; nothing removed"; exit 1; }
done

tmp=$(mktemp -d) || exit 1
trap 'rm -r "$tmp"' EXIT

if [ $# -gt 0 ]; then
  for r in "$@"; do (cd "$r" && pwd -P); done >"$tmp/repos"
else
  { find "$HOME/Desktop" -maxdepth 3 -name node_modules -prune -o -type d -name .git -print 2>/dev/null
    sed 's#$#/.git#' "$STATE/repos" 2>/dev/null
  } | sort -u | while read -r g; do [ -d "$g/worktrees" ] && dirname "$g"; done >"$tmp/repos"
fi

# repo <tab> worktree <tab> branch, without main checkouts
while read -r repo; do
  [ $dry = 1 ] || git -C "$repo" worktree prune
  git -C "$repo" worktree list --porcelain | awk -v r="$repo" '
    /^worktree /{n++; p=substr($0,10); b="-"}
    /^branch /{b=substr($0,19)}
    /^$/{if(n>1) print r "\t" p "\t" b}'
done <"$tmp/repos" >"$tmp/all"

# Symlink targets inside every worktree, to protect folders that others share
while IFS=$'\t' read -r _ wt _; do
  [ -d "$wt" ] || continue
  find "$wt" -maxdepth 3 -name node_modules -type d -prune -o -name .git -prune -o -type l -print 2>/dev/null |
    while read -r l; do
      t=$(readlink "$l"); case "$t" in /*) ;; *) t="$(dirname "$l")/$t" ;; esac
      d=$(cd "$(dirname "$t")" 2>/dev/null && pwd -P) && printf '%s\t%s/%s\n' "$wt" "$d" "$(basename "$t")"
    done
done <"$tmp/all" >"$tmp/links"

lsof -w -u "$(id -un)" -Fn 2>/dev/null | sed -n 's/^n//p' | sort -u >"$tmp/open"
[ -s "$tmp/open" ] || { echo "could not list open files; nothing removed"; exit 1; }

inside() { # does any line of stdin equal $1 or sit under it?
  P="$1" awk 'BEGIN{p=ENVIRON["P"]} $0==p || index($0,p "/")==1 {f=1} END{exit !f}'
}

while read -r repo; do
  awk -F'\t' -v r="$repo" '$1==r && $3!="-"' "$tmp/all" >"$tmp/mine"
  [ -s "$tmp/mine" ] || continue
  if ! (cd "$repo" && gh pr list --state all --author @me --limit 500 \
        --json number,state,headRefName,headRefOid) >"$tmp/prs" 2>"$tmp/err"; then
    echo "SKIP repo $repo: $(head -1 "$tmp/err")"; continue
  fi
  while IFS=$'\t' read -r _ wt br; do
    [ -d "$wt" ] || continue
    case "$br" in main|master|develop|staging|production|release*) continue ;; esac
    head=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || continue
    merged=$(jq -r --arg b "$br" --arg h "$head" \
      '[.[]|select(.headRefName==$b)]|max_by(.number)|.state=="MERGED" and .headRefOid==$h' "$tmp/prs")
    [ "$merged" = true ] || continue

    why=""
    if ! st=$(git -C "$wt" status --porcelain 2>/dev/null); then why="git status failed"
    elif [ -n "$st" ]; then why="uncommitted or untracked files"
    elif inside "$wt" <"$tmp/open"; then why="in use by a running process"
    elif g=$(git -C "$wt" rev-parse --absolute-git-dir) && [ -n "$(find "$g/HEAD" "$g/logs/HEAD" -mmin -$QUIET_MINUTES 2>/dev/null)" ]; then why="commit or checkout in the last $QUIET_MINUTES minutes"
    elif [ -n "$(find "$wt" \( -name node_modules -o -name target -o -name '*-target' \) -prune -o -type f \( -name '*.sqlite*' -o -name '*.db' \) -print 2>/dev/null | head -1)" ]; then why="holds a local database"
    elif awk -F'\t' -v w="$wt" '$2!=w{print $2}' "$tmp/all" | inside "$wt"; then why="contains another worktree"
    elif awk -F'\t' -v w="$wt" '$1!=w && index($1,w "/")!=1{print $2}' "$tmp/links" | inside "$wt"; then why="another worktree links into it"
    fi
    if [ -n "$why" ]; then echo "KEEP $wt ($why)"; continue; fi
    if [ $dry = 1 ]; then echo "WOULD REMOVE $wt [$br]"; continue; fi
    if out=$(git -C "$repo" worktree remove "$wt" 2>&1 </dev/null); then echo "REMOVED $wt [$br $head]"
    else echo "KEEP $wt ($out)"; fi
  done <"$tmp/mine"
done <"$tmp/repos"
