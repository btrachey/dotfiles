Symlink these files into ~/Library/LaunchAgents/ then load them with the
modern `launchctl bootstrap` command (the old `launchctl load <file>` form is
deprecated):

```zsh
ln -s ~/.dotfiles/launchagents/brian.tracey.dotfiles-autoupdate.plist \
      ~/Library/LaunchAgents/brian.tracey.dotfiles-autoupdate.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/brian.tracey.dotfiles-autoupdate.plist
```

To unload again: `launchctl bootout gui/$(id -u)/brian.tracey.dotfiles-autoupdate`.
