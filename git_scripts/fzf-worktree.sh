#!/bin/bash

# `git wk -h` prints usage — the contract lives in git_scripts/README.md;
# dispatch before init so it works outside a repo context too. note: no
# --help spelling here — git intercepts `git <cmd> --help` into its own man
# page handler before the script ever runs (and `git <cmd> -h` into usage)
if [ "$1" = "-h" ]; then
  cat <<'EOF'
usage: git wk <branch>       create a worktree for <branch> as a sibling
                             directory of wherever .git lives — reuses an
                             existing local or remote branch of that name if
                             one exists, otherwise branches off HEAD; prints
                             the path only (use the wk zsh function to land
                             in it directly)
       git wk                same, but fzf over all branches first
       git wk status         list the worktrees — repo location, origin url,
                             and one line per worktree (branch @ commit,
                             uncommitted file count)
       git wk clean          remove worktrees whose branches are fully
                             pushed — a branch counts as pushed when
                             git rev-list finds no commit unreachable from
                             a remote-tracking ref
       git wk init <repo>    bootstrap a brand-new project directory in the
                             bare-repo + worktree layout (.bare/ holding the
                             repo, a .git file pointing at it, each branch
                             checked out as a sibling directory) — <repo> is
                             a full URL ending in .git (directory named after
                             its basename) or user/repo shorthand (resolved to
                             https://github.com/user/repo.git, directory named
                             after the repo)
EOF
  exit 0
fi

# `git wk status` is implemented in worktree-status.sh — same symlink-
# resolved $0 idiom as the init dispatch below
if [ "$1" = "status" ]; then
  exec "$(dirname "$(readlink -f "$0")")/worktree-status.sh"
fi

# `git wk clean` is implemented in worktree-clean.sh — same symlink-resolved
# $0 idiom as the status/init dispatches
if [ "$1" = "clean" ]; then
  exec "$(dirname "$(readlink -f "$0")")/worktree-clean.sh"
fi

# `git wk init <repo>` is implemented in bare-init.sh — resolve $0 through
# the path_scripts symlink first (git execs this script via the symlink,
# so plain dirname $0 points at the wrong directory)
if [ "$1" = "init" ]; then
  exec "$(dirname "$(readlink -f "$0")")/bare-init.sh" "${@:2}"
fi

branch=${1:-""}

# if no branch name given, fzf over all branches
if [ -z "$branch" ]; then
  selected_branch="$(git branch --all | fzf | tr -d '[:space:]')"
  if [ -z "$selected_branch" ]; then
    exit 0
  fi
  branch="${selected_branch//remotes\/origin\//}"
fi

# where .git lives — worktrees go to a sibling directory of that
git_dir=$(git rev-parse --path-format=absolute --git-common-dir)
repo_dir="$(dirname "$git_dir")"
if [[ "$(basename "$git_dir")" == ".bare" ]]; then
  # bare-repo + worktree layout (see bare-init.sh): branches check out as
  # sibling directories of .bare
  wt_path="$repo_dir/$branch"
else
  wt_path="$(dirname "$repo_dir")/$(basename "$repo_dir")-$branch"
fi

# if a local or remote branch of that name exists, reuse it
if git show-ref --quiet refs/heads/"$branch" || git show-ref --quiet remotes/origin/"$branch"; then
  git worktree add "$wt_path" "$branch" 1>/dev/null
# none of the other conditions match, this is a brand new branch
else
  # branch name must be no more than 37 characters long
  if [ ${#branch} -gt 37 ]; then
    over_by=$((${#branch} - 37))
    echo "branch name is too long by $over_by characters"
    exit 0
  # branch name cannot contain underscores
  elif [[ $branch =~ "_" ]]; then
    echo "branch name cannot contain underscores"
    exit 0
  else
    # branch off HEAD
    git worktree add -b "$branch" "$wt_path" HEAD 1>/dev/null
  fi
fi

# only creates the worktree and prints its path — to land in it directly
# use the `wk` zsh function (zshfn/wk)
echo "$wt_path"
