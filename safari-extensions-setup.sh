#!/bin/zsh
# Install the Safari extension host apps so a fresh Mac ends up with the same
# enabled extensions as the fleet (audit of Copland 2026-12-18, see MemPalace
# headscale_network/technical):
#   - TabCloser  https://github.com/sethcottle/tabcloser — Developer ID zip
#     off GitHub releases. Not the App Store: MAS sells "TabCloser 4"
#     (id 6553966600, $1.99), but the fleet uses the direct-distribution line.
#   - Vimlike    free App Store app (id 1584519802), installed with mas.
# Kagi for Safari (MAS 1622835804) is installed on Copland but disabled, and
# PrinterLogic's Safari content blocker is IT-pushed by /opt/PrinterInstallerClient
# — neither belongs here.
#
# Idempotent: re-running only fills gaps. Pass --force to reinstall TabCloser.
# Set TABCLOSER_VERSION=vX.Y.Z to pin the release (unauthenticated GitHub API
# is rate-limited to 60 req/h — export GH_TOKEN and it's used automatically).
#
# Apple provides no CLI to flip an extension on inside Safari (no
# `safari-extension` binary on macOS 26/27), so enabling stays one manual
# click: launch the host app once so Safari registers the extension, then
# Safari → Settings → Extensions → enable TabCloser and VIM-Like.

set -u
export PATH="/opt/homebrew/bin:$PATH"
say()  { print -P "%F{magenta}[safari-ext]%f $*"; }
fail() { print -P "%F{red}[safari-ext]%f $*" >&2; exit 1; }

ver() { defaults read "$1/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?"; }

# 1. Vimlike — free App Store app; mas also updates it via 'mas upgrade'.
command -v mas &>/dev/null || { say "installing mas"; brew install mas || fail "brew install mas failed"; }
if [[ -d /Applications/Vimlike.app ]]; then
  say "Vimlike $(ver /Applications/Vimlike.app) already installed"
else
  say "installing Vimlike (App Store id 1584519802)"
  mas install 1584519802 ||
    say "mas install failed (App Store may want an interactive sign-in) — manual fallback: open 'macappstore://apps.apple.com/app/id1584519802'"
fi

# 2. TabCloser — public GitHub release zip, notarized Developer ID.
if [[ -d /Applications/TabCloser.app && "${1:-}" != "--force" ]]; then
  say "TabCloser $(ver /Applications/TabCloser.app) already installed (pass --force to reinstall)"
else
  if [[ -n "${TABCLOSER_VERSION:-}" ]]; then
    api="https://api.github.com/repos/sethcottle/tabcloser/releases/tags/$TABCLOSER_VERSION"
  else
    api="https://api.github.com/repos/sethcottle/tabcloser/releases/latest"
  fi
  url="$(curl -fsSL ${GH_TOKEN:+"-H" "Authorization: Bearer $GH_TOKEN"} "$api" |
         grep -oE 'https://github\.com/[^"]+-macos\.zip' | head -1)"
  [[ -n "$url" ]] || fail "no macOS zip asset on $api (GitHub rate limit? set GH_TOKEN)"
  tmp="$(mktemp -d)" || fail "mktemp failed"
  trap 'rm -rf "$tmp"' EXIT
  say "downloading $url"
  curl -fL --progress-bar -o "$tmp/tabcloser.zip" "$url" || fail "download failed"
  unzip -q "$tmp/tabcloser.zip" -d "$tmp/unzipped" || fail "unzip failed"
  app="$(find "$tmp/unzipped" -maxdepth 2 -name 'TabCloser.app' -print -quit)"
  [[ -n "$app" ]] || fail "TabCloser.app not found in the zip"
  codesign --verify --deep --strict "$app" || fail "codesign verification failed — refusing to install"
  spctl --assess --type execute "$app" 2>/dev/null || fail "Gatekeeper rejected the app (not notarized?) — refusing to install"
  rm -rf /Applications/TabCloser.app
  mv "$app" /Applications/ || fail "couldn't move TabCloser.app to /Applications"
  say "installed TabCloser $(ver /Applications/TabCloser.app)"
fi

# 3. First launch registers each appex with Safari; harmless when already running.
for a in /Applications/TabCloser.app /Applications/Vimlike.app; do
  [[ -d $a ]] && open "$a"
done

# 4. The one step Apple won't let us script.
say "reminder: Safari → Settings → Extensions → enable TabCloser and VIM-Like"
