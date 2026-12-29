#!/usr/bin/env bash
#
# Sets up Display Focus: installs Hammerspoon, wires the Lua engine into
# ~/.hammerspoon, installs the `hs` command line tool, and verifies the bridge.
#
# Safe to re-run.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HAMMERSPOON_DIR="$HOME/.hammerspoon"
INIT_LUA="$HAMMERSPOON_DIR/init.lua"
APP="/Applications/Hammerspoon.app"
HS_BIN="$APP/Contents/Frameworks/hs/hs"

info() { printf '\033[1;34m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[1;33m warn\033[0m %s\n' "$1"; }
ok()   { printf '\033[1;32m   ok\033[0m %s\n' "$1"; }

# ---------------------------------------------------------------------------
# 1. Hammerspoon
# ---------------------------------------------------------------------------

install_hammerspoon() {
  info "Installing Hammerspoon via Homebrew"

  if brew install --cask hammerspoon; then
    return 0
  fi

  # The cask can fail post-download on `chmod -h u+w` over a dangling symlink
  # inside Sparkle.framework. The download itself is fine, so extract it with
  # ditto, which preserves symlinks correctly.
  warn "Cask install failed; falling back to manual extraction"

  local zip
  zip="$(find "$HOME/Library/Caches/Homebrew/downloads" -iname '*Hammerspoon*.zip' 2>/dev/null | head -1)"
  if [[ -z "$zip" ]]; then
    warn "No cached download found. Downloading from GitHub..."
    local version
    version="$(curl -fsSL https://api.github.com/repos/Hammerspoon/hammerspoon/releases/latest \
      | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
    zip="$(mktemp -d)/Hammerspoon.zip"
    curl -fsSL -o "$zip" \
      "https://github.com/Hammerspoon/hammerspoon/releases/download/${version}/Hammerspoon-${version}.zip"
  fi

  local tmp
  tmp="$(mktemp -d)"
  ditto -x -k "$zip" "$tmp"
  rm -rf "$APP"
  ditto "$tmp/Hammerspoon.app" "$APP"
  rm -rf "$tmp"
}

if [[ -d "$APP" ]]; then
  ok "Hammerspoon already installed"
else
  install_hammerspoon
fi

# Critical: without clearing the quarantine attribute, macOS runs the app from
# a random read-only AppTranslocation path, which breaks Accessibility grants
# and the hs.ipc socket.
if xattr -p com.apple.quarantine "$APP" >/dev/null 2>&1; then
  info "Clearing quarantine attribute (prevents App Translocation)"
  xattr -dr com.apple.quarantine "$APP"
fi
ok "Gatekeeper: $(spctl -a -vvv "$APP" 2>&1 | head -1)"

# ---------------------------------------------------------------------------
# 2. Config files
# ---------------------------------------------------------------------------

mkdir -p "$HAMMERSPOON_DIR"

info "Linking display-focus.lua into $HAMMERSPOON_DIR"
ln -sfn "$REPO_DIR/hammerspoon/display-focus.lua" "$HAMMERSPOON_DIR/display-focus.lua"
ok "symlink -> $REPO_DIR/hammerspoon/display-focus.lua"

if [[ -f "$INIT_LUA" ]] && grep -q 'require("display-focus")' "$INIT_LUA"; then
  ok "init.lua already wired up"
else
  if [[ -f "$INIT_LUA" ]]; then
    backup="$INIT_LUA.backup.$(date +%Y%m%d%H%M%S)"
    cp "$INIT_LUA" "$backup"
    info "Backed up existing init.lua to $backup"
  fi

  cat >> "$INIT_LUA" <<'LUA'

-- Added by Display Focus (https://github.com/…/display-focus)
require("hs.ipc")
require("display-focus")
LUA
  ok "appended hs.ipc + display-focus to init.lua"
fi

# ---------------------------------------------------------------------------
# 3. Start Hammerspoon and verify the IPC bridge
# ---------------------------------------------------------------------------

if pgrep -f "Hammerspoon.app/Contents/MacOS/Hammerspoon" >/dev/null; then
  info "Reloading Hammerspoon config"
  "$HS_BIN" -c 'hs.reload()' >/dev/null 2>&1 || true
else
  info "Launching Hammerspoon"
  open -a Hammerspoon
fi

info "Waiting for the message port"
for _ in $(seq 1 30); do
  if [[ "$("$HS_BIN" -c 'return 1+1' 2>/dev/null || true)" == "2" ]]; then
    break
  fi
  sleep 1
done

if [[ "$("$HS_BIN" -c 'return 1+1' 2>/dev/null || true)" != "2" ]]; then
  warn "Could not reach Hammerspoon. Open Hammerspoon manually, reload the config, then re-run this script."
  exit 1
fi
ok "hs.ipc bridge is live"

# ---------------------------------------------------------------------------
# 4. Install the `hs` CLI on PATH
# ---------------------------------------------------------------------------

if [[ ! -x /opt/homebrew/bin/hs && ! -x /usr/local/bin/hs ]]; then
  info "Installing the hs command line tool"
  # The installer defaults to /usr/local, which does not exist on Apple Silicon.
  prefix="/opt/homebrew"
  [[ -d "$prefix" ]] || prefix="/usr/local"
  "$HS_BIN" -c "hs.ipc.cliInstall(\"$prefix\")" >/dev/null 2>&1 || true
fi

if command -v hs >/dev/null 2>&1; then
  ok "hs available at $(command -v hs)"
else
  warn "hs is not on PATH. Call $HS_BIN directly, or add it to PATH."
fi

# ---------------------------------------------------------------------------
# 5. Report status
# ---------------------------------------------------------------------------

echo
info "Status"
"$HS_BIN" -c 'return listDisplaysJSON()' 2>/dev/null \
  | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("  could not read display state"); raise SystemExit(0)
print(f"  accessibility: {data[\"accessibility\"]}")
print(f"  hammerspoon:   {data[\"hammerspoon\"]}")
for d in data["displays"]:
    print(f"  slot {d[\"index\"]}: {d[\"label\"]} ({d[\"width\"]}x{d[\"height\"]})"
          f"{' [main]' if d[\"main\"] else ''}")
' 2>/dev/null || warn "Could not read display state"

echo
info "Manual steps remaining"
cat <<'EOF'
  1. Grant Accessibility permission to Hammerspoon if not already granted:
       System Settings -> Privacy & Security -> Accessibility -> enable Hammerspoon
  2. Start the Raycast extension:
       cd raycast-extension && npm install && npm run dev
  3. Press Ctrl+Option+H / Ctrl+Option+L to jump focus between displays.
EOF
