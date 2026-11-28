#!/bin/bash

# `git wk status` shows worktree status — repo location, origin url, and one
# line per worktree; mirrors fzf-checkout.sh style: ${1:-""} arg handling,
# $(git ... | awk ...) parsing idiom

# where the repo lives — same anchor fzf-worktree.sh uses to place worktrees
repo=$(git rev-parse --path-format=absolute --git-common-dir)

# origin url — same git remote show origin trick as the clean-repo/ckd
# aliases, minus the network: read the configured url out of config instead
origin=$(git config --get remote.origin.url)

echo "repo:   $repo"
echo "origin: ${origin:-<none>}"
echo "worktrees:"

# one line per worktree — branch @ commit plus how much uncommitted work is
# sitting there, since switching context by cd'ing is the whole point
git worktree list | awk '{print $1}' | while read -r path; do
  # the repo itself (.bare/.git) is listed first by git worktree list but
  # is not a worktree — and status --porcelain on it just fatals
  [[ $path == $repo ]] && continue
  branch=$(git -C "$path" branch --show-current)
  commit=$(git -C "$path" log --oneline -1 | awk '{print $1}')
  uncommitted=$(git -C "$path" status --porcelain | wc -l | tr -d ' ')
  echo "  $branch @ $commit ($uncommitted uncommitted) -> $path"
done
