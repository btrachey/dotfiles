#!/bin/zsh

INSTALL_DIR=$HOME/.dotfiles

export PATH="/opt/homebrew/bin:$PATH"

xcode-select -p &>/dev/null || xcode-select --install
# clone the dotfiles repo, but only if it isn't already there
[[ -d $INSTALL_DIR/.git ]] || git clone --recurse-submodules https://github.com/btrachey/dotfiles.git "$INSTALL_DIR"
# install homebrew
if ! command -v brew &>/dev/null; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
# install homebrew packages
brew bundle install --file="$INSTALL_DIR/Brewfile"
# install version-controlled tools (e.g. python, java, node, etc.)
mise install
# install rex plugins into the data dir; rex has no plugin manager yet, so
# this is the manual equivalent of what lazy does for neovim: clone the plugin
# source into the XDG data dir (~/.local/share/rex/plugins/<name>) instead of
# vendoring it under the config repo as a submodule. ~/.config/rex/init.lua
# points at this clone the same way lazy's spec files reference ~/.local/share/nvim/lazy.
rex_plugins="$HOME/.local/share/rex/plugins"
mkdir -p "$rex_plugins"
[[ -d $rex_plugins/rex-replay/.git ]] || git clone https://github.com/btrachey/rex-replay "$rex_plugins/rex-replay"
# setup symlinks from other script
zsh "$INSTALL_DIR/symlinks.sh"
# apply macOS preferences captured from my other Macs (see macos/README.md)
zsh "$INSTALL_DIR/macos/prefs" apply
# install terminfo for `wezterm`
zsh "$INSTALL_DIR/wezterm-terminfo.sh"
# install scala tooling with Coursier; `cs` should have been installed by homebrew
cs setup
# shared MemPalace client: mempalace CLI + config/secrets pulled from Spark (the
# pi extension itself is linked from pi/extensions by symlinks.sh above);
# needs Tailscale up and this Mac's SSH key on Spark — re-run on its own if not
zsh "$INSTALL_DIR/mempalace-setup.sh"
# Safari extension host apps: Vimlike (App Store via mas) + TabCloser (GitHub
# release zip); re-run on its own: zsh ~/.dotfiles/safari-extensions-setup.sh
zsh "$INSTALL_DIR/safari-extensions-setup.sh"
# remind me to set up AWS credentials
echo "Don't forget to set up AWS credentials at \$HOME/.aws/credentials\naws_access_key_id=???\naws_secret_access_key=???"
echo "(include a [personal] profile: the pi mempalace extension reads this machine's agent identity from S3 with it)"
