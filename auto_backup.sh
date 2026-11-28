#! /bin/zsh

# launchd hands us a minimal environment without /opt/homebrew/bin on PATH;
# set an explicit PATH so brew/git/hostname all resolve without ~/.zshrc
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

dots_dir=${0:A:h}
cd $dots_dir || exit

# pull only when strictly behind; --ff-only refuses to diverge (a plain pull
# would merge), and there's no local editing to stash here — the old
# stash/pull/pop dance could strand an orphaned stash on conflict
git pull --ff-only
brew bundle dump --force --file "$dots_dir/Brewfile"
git submodule update --remote
git add -A
# conditional commit — nothing staged means nothing to commit; committing
# anyway would only error into the weekly log every idle run
[[ -n $(git status --porcelain) ]] && git commit -m "backup commit from $(hostname)"
git push
