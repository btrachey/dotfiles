# macOS preferences

`prefs` is a zsh script that moves preferences between Macs: system-wide
settings, plus the apps in the Dock and the menu bar. It only uses tools that
ship with macOS (`defaults`, `plutil`, `PlistBuddy`, `sed`, `awk`).

```sh
macos/prefs capture        # this Mac -> macos/plists/  (then review + commit)
macos/prefs diff           # what apply would change on this Mac
macos/prefs apply -n       # dry run (same as diff)
macos/prefs apply          # macos/plists/ -> this Mac   (setup.sh runs this)
macos/prefs audit          # keys on this Mac that prefs.conf hasn't decided on
```

Every command takes optional filters: substrings of domain names
(`apply dock finder`, `capture rex`), plus `dock-layout` and `files`.

## Layout

- **`prefs.conf`** is the manifest, a small zsh DSL that `prefs` sources:
  `domain`, `include`, `exclude`, `restart`, `app`, `ensure_dir`, `post`,
  `note`, `ignore`, `file`, `dock_layout`. Each domain is an **allowlist** of key
  globs, because this repo is public and auto-pushed. A key is only captured
  once you opt it in.
- **`plists/<domain>[.currentHost].plist`** holds the captured values as plutil
  XML, sorted so it diffs cleanly. Paths under the home dir are stored as
  `$HOME/...`.
- **`plists/dock-layout.tsv`** lists Dock tiles as bundle id + path, plus folder
  view options.
- **`files/`** holds non-plist configs (Mouseless's `config.yaml`).

## How apply works

- Only keys that differ are written, one `defaults write` per key. Keys outside
  the manifest are never touched.
- Then it runs `post` commands (e.g. `activateSettings -u` for keyboard
  shortcuts), restarts the listed system agents (Dock, Finder, ControlCenter,
  SystemUIServer), and lists running apps that need relaunching. `--quit-apps`
  relaunches them for you, but that includes your terminal if Rex is in the list.
- The Dock is rebuilt from the TSV. Apps missing on the target Mac (Teams or
  Cisco on a personal laptop) are skipped with a warning.
- File targets are backed up to `*.prefs-bak` before being overwritten.

## Gotchas

- Sandboxed apps (Safari, Mail) and Music can block `defaults` until your
  terminal is allowed to access other apps' data. Every call times out after
  10s. Capture then falls back to the plist file on disk; apply reports the key
  as failed.
- Keyboard modifier remaps (Caps Lock -> Control, in
  `NSGlobalDomain.currentHost`), key repeat and trackpad gestures fully apply
  only after logging out.
- Text replacements are deliberately left out: they contain personal contact
  details, and iCloud syncs them anyway.
- Capture isn't part of `auto_backup.sh`. Work and personal Macs have different
  Docks, so an automatic capture from both would flip-flop. Capture deliberately
  from the Mac whose settings you want.
- Capture fails closed: if a non-allowlisted key would survive filtering, that
  domain isn't written.

## Adding an app

1. Look at `defaults read <bundle-id>`, then add `domain <bundle-id>` with an
   `include` list of the keys worth keeping, plus `app <bundle-id>` so apply
   reminds you to relaunch it. (A domain with no `include` takes every key not
   excluded/ignored. That's fine for small, clean domains only.)
2. `prefs capture <name>`, review `git diff -- macos`, commit.
