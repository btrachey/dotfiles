#!/bin/bash

repo=${1:-""}

# a full URL ending in .git (anything plain git clone accepts) takes its
# basename as directory name; user/repo shorthand resolves to a github URL
# and the directory is named after the repo
if [[ "$repo" == *.git ]]; then
  url="$repo"
  dir=$(echo ${repo%.git} | rev | cut -d '/' -f1 | rev)
else
  url="https://github.com/$repo.git"
  dir=$(echo $repo | cut -d '/' -f2)
fi

# bootstrap the bare-repo + worktree layout: .bare/ holds the repo, a .git
# file points at it, and each branch is checked out as a sibling directory
mkdir -p $dir
cd $dir || exit
git clone --bare "$url" .bare 1>/dev/null

echo "gitdir: $(pwd)/.bare" > .git

# resolve the default branch from the remote — same git remote show origin
# trick as the clean-repo/ckd aliases
default_branch=$(git remote show origin | awk '/HEAD branch/ {print $NF}')

# create a worktree for it, so git wk's remote-branch reuse works against
# repos it initializes
git worktree add "$default_branch" "$default_branch" 1>/dev/null

# only creates the worktree and prints its path — to land in it directly
# use the `wk` zsh function (zshfn/wk)
echo "$(pwd)/$default_branch"
