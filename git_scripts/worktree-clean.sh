#!/bin/bash

# `git wk clean` removes worktrees whose work is all pushed — mirrors
# worktree-status.sh style: $(git ... | awk ...) parsing idiom

# where the repo lives — same anchor the other scripts use
repo=$(git rev-parse --path-format=absolute --git-common-dir)
main=$(dirname "$repo")   # main working tree (plain clone) or project dir (bare layout)

# one line per worktree removed — a branch's work is all pushed when
# rev-list finds no commit unreachable from a remote-tracking ref, the
# same --not --remotes trick git log uses for unpushed commits. the
# --porcelain format's fixed `worktree <path>` line lets substr(,10)
# extract the whole path, spaces included, where `awk '{print $1}'` on
# the human format would truncate paths at the first space
git worktree list --porcelain | awk '/^worktree/ {print substr($0, 10)}' | while read -r path; do
  # the repo itself (.bare/.git) and the main working tree are listed but
  # are not removable worktrees — removing the main working tree just fatals
  [[ $path == $repo || $path == $main ]] && continue
  branch=$(git -C "$path" branch --show-current)
  [[ -z $branch ]] && continue   # detached HEAD — no branch to judge
  unpushed=$(git rev-list --count "$branch" --not --remotes | tr -d ' ')
  if [[ $unpushed == 0 ]]; then
    if git worktree remove "$path" 1>/dev/null; then
      echo "  removed $branch @ $path"
    fi
  fi
done
