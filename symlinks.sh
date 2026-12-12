#!/bin/zsh

dots_dir=${0:A:h}

declare -A links

links=( 
  [config]="$HOME/.config"
  [root/zsh_aliases]="$HOME/.zsh_aliases"
  [root/zsh_env]="$HOME/.zsh_env"
  [root/zsh_input_opts]="$HOME/.zsh_input_opts"
  [root/zsh_opts]="$HOME/.zsh_opts"
  [root/zshrc]="$HOME/.zshrc"
  [sbt]="$HOME/.sbt"
  [ssh/config]="$HOME/.ssh/config"
  [zshfn]="$HOME/.zshfn" 
  [zsh]="$HOME/.zsh"
  [root/wezterm.sh]="$HOME/.wezterm.sh"
  [pi/extensions]="$HOME/.pi/agent/extensions"
  [pi/models.json]="$HOME/.pi/agent/models.json"
  [pi/advisor.json]="$HOME/.pi/agent/advisor.json"
  [launchagents/brian.tracey.dotfiles-autoupdate.plist]="$HOME/Library/LaunchAgents/brian.tracey.dotfiles-autoupdate.plist"
)

for k v in ${(kv)links}; do
  if ! [ -d "$(dirname "$v")" ]; then
    mkdir -p "$(dirname "$v")"
  fi
  # only ever replace an existing symlink; never clobber real files/dirs
  if [[ -L "$v" ]]; then
    rm "$v"
  elif [[ -e "$v" ]]; then
    echo "refusing to clobber real file: $v" >&2
    continue
  fi
  ln -svw "$dots_dir/$k" "$v"
done
