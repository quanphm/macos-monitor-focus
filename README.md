# Display Focus

One key per monitor. Press it and keyboard focus jumps to the frontmost window on that monitor.

```
⌃⌥H  →  Built-in Retina Display   (the menu-bar display)
⌃⌥L  →  External Monitors
```

Works from any application. A Raycast extension provides the UI: a live list of displays, focus
actions, and renaming.

## The Raycast extension

Three more ways in, beyond the hotkeys:

- **Displays** — a live list showing each display's label, resolution, and the app currently on top of
  it. Actions: Focus, Rename Label, Copy Name, Copy UUID. This is also the only way to rename a
  display.
- **Focus Display 1/2/3** — `no-view` commands. Reachable from the palette, and they can carry a
  Raycast hotkey if you ever want a second way to trigger them.

## Why this design

The work is split between Hammerspoon and Raycast for two concrete reasons.

**Hammerspoon owns the hotkeys and the window logic.** Its Accessibility permission is granted once
and never invalidated, because Hammerspoon is notarized and Developer-ID signed by a team that never
changes. A purpose-built binary would be ad-hoc signed, and macOS revokes its Accessibility grant on
every rebuild (the code hash changes). Hammerspoon also supplies the screen and window plumbing, so
this is ~150 lines of Lua rather than ~400 lines of Swift — and no Xcode is needed, which matters
because only Command Line Tools is installed on this machine.

**Raycast owns the UI.** A dynamic list of displays, search, icons, toasts and error surfaces come
for free.

```
Hammerspoon  ──  owns hotkeys (⌃⌥H/L) + window logic (Accessibility API)
      ▲
      │  hs.ipc unix socket     /opt/homebrew/bin/hs -c 'return listDisplaysJSON()'
      │
Raycast extension (TypeScript)  ──  display list, rename, focus actions
```

## Install

```sh
./scripts/install.sh
```

The script installs Hammerspoon, links the Lua engine into `~/.hammerspoon`, appends the two
`require` lines to `init.lua`, installs the `hs` command line tool, and verifies the bridge. It is
safe to re-run.

Then start the Raycast extension:

```sh
cd raycast-extension && npm install && npm run dev
```

**One manual step:** grant Accessibility permission to Hammerspoon if it is not already granted:
_System Settings → Privacy & Security → Accessibility → enable Hammerspoon_. The engine can list
displays without it, but it cannot move focus.
