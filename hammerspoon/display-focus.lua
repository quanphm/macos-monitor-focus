-- display-focus.lua
--
-- Hotkey-driven cross-monitor window focus.
--
-- Press a hotkey and keyboard focus jumps to the topmost window on a chosen
-- display, its app is activated, and the pointer follows so that Space
-- navigation (ctrl-left / ctrl-right) acts on the display you jumped to.
--
-- Setup:
--   1. require("hs.ipc")            -- somewhere in ~/.hammerspoon/init.lua
--   2. require("display-focus")
--   3. Grant Hammerspoon Accessibility permission:
--      System Settings -> Privacy & Security -> Accessibility
--
-- Try it from a terminal:
--   hs -c 'return listDisplaysJSON()'
--   hs -c 'focusDisplay(1)'
--
-- The Display Focus Raycast extension drives this file over hs.ipc.

local M = {}

--------------------------------------------------------------------------------
-- Configuration
--------------------------------------------------------------------------------

local CONFIG = {
  -- H and L jump straight to a specific display, in slot order:
  -- slot 1 (H) is the menu-bar display, slot 2 (L) the next one along.
  --
  -- Slots are positional, not spatial: the ARZOPA sits ABOVE the built-in
  -- display (y = -1080 vs y = 0), so a spatial "left" would have no display
  -- to move to and that key would be dead. H/L are just left/right mnemonics.
  --
  -- Avoid the tempting chords: plain ctrl+number is claimed by macOS
  -- "Switch to Desktop N", plain opt+number types special characters
  -- (opt-1 is "¡"), bare ctrl+letter collides with terminal control
  -- characters, cmd+number stops tabs switching in browsers and Finder,
  -- cmd+alt+left/right switches browser tabs, cmd+alt+h hides other apps,
  -- and cmd+alt+l opens Downloads in Safari. Hammerspoon claims Ctrl+Alt+H/L
  -- globally, so the chord wins over the app while it is loaded.
  binds = {
    { mods = { "ctrl", "alt" }, key = "h", slot = 1 },
    { mods = { "ctrl", "alt" }, key = "l", slot = 2 },
  },

  -- Move the pointer to the focused window. Needed because with
  -- "Displays have separate Spaces" the Space shortcuts follow the pointer,
  -- not the keyboard focus.
  movePointer = true,

  -- Slot 1 is the display with the menu bar, then the rest left to right.
  -- Set false for a pure left-to-right order.
  mainFirst = true,

  -- Brief on-screen confirmation naming the display that was focused.
  showAlert = true,

  -- Name patterns treated as built-in displays. Only used for the badge in the
  -- Raycast UI; harmless if it does not match.
  builtinNames = { "Color LCD", "Built%-in", "Retina", "内蔵", "内置" },
}

local HOME = os.getenv("HOME")
local STATE_FILE = HOME .. "/.hammerspoon/display-focus-state.json"

--------------------------------------------------------------------------------
-- Small helpers
--------------------------------------------------------------------------------

local function log(fmt, ...)
  print("Display Focus: " .. string.format(fmt, ...))
end

local function alert(msg, screen)
  if not CONFIG.showAlert then return end
  pcall(function()
    hs.alert.show(msg, { textSize = 22, radius = 12 }, screen)
  end)
end

--- Best-effort stable identity for a display.
-- Prefers a hardware UUID; falls back to the localized name. Never cache the
-- returned screen object itself, only this key.
local function screenKey(screen)
  local ok, uuid = pcall(function() return screen:getUUID() end)
  if ok and type(uuid) == "string" and #uuid > 0 and uuid ~= "Unknown" then
    return uuid
  end
  return screen:name()
end

--- All displays in a stable slot order.
-- Slot 1 is the menu-bar display (unless mainFirst is disabled), then the
-- remaining displays left to right. Resolved fresh on every call so unplugging
-- a monitor can never leave a stale handle behind.
local function sortedScreens()
  local screens = hs.screen.allScreens() or {}
  local primary = hs.screen.primaryScreen()
  local primaryID = primary and primary:id() or nil

  local out = {}
  for _, s in ipairs(screens) do out[#out + 1] = s end

  table.sort(out, function(a, b)
    if CONFIG.mainFirst and primaryID then
      local aMain, bMain = (a:id() == primaryID), (b:id() == primaryID)
      if aMain ~= bMain then return aMain end
    end

    local fa, fb = a:fullFrame(), b:fullFrame()
    if fa.x ~= fb.x then return fa.x < fb.x end
    return fa.y < fb.y
  end)

  return out
end

--- Area of overlap between two {x, y, w, h} rects, in the shared top-left
--- origin coordinate space used by both hs.screen and hs.window.
local function intersectionArea(a, b)
  local left   = math.max(a.x, b.x)
  local right  = math.min(a.x + a.w, b.x + b.w)
  local top    = math.max(a.y, b.y)
  local bottom = math.min(a.y + a.h, b.y + b.h)
  if right <= left or bottom <= top then return 0 end
  return (right - left) * (bottom - top)
end

--- Which display a window belongs to, by largest overlap.
-- Assigning by area rather than by centre point keeps a window straddling the
-- seam between two displays attached to the side it mostly occupies.
local function bestScreenFor(frame, screens)
  local best, bestArea = nil, 0
  for _, s in ipairs(screens) do
    local area = intersectionArea(frame, s:fullFrame())
    if area > bestArea then
      best, bestArea = s, area
    end
  end
  return best
end

--- Frontmost real window on `screen`, or nil if that display is empty.
local function topWindowOn(screen, screens)
  local target = screen:id()
  for _, w in ipairs(hs.window.orderedWindows() or {}) do
    if w:isStandard() then
      local f = w:frame()
      if f and f.w > 0 and f.h > 0 then
        local best = bestScreenFor(f, screens)
        if best and best:id() == target then
          return w
        end
      end
    end
  end
  return nil
end

local function appName(win)
  if not win then return nil end
  local ok, app = pcall(function() return win:application() end)
  if ok and app then
    local okName, name = pcall(function() return app:name() end)
    if okName and name then return name end
  end
  return nil
end

local function windowTitle(win)
  if not win then return nil end
  local ok, title = pcall(function() return win:title() end)
  if ok and type(title) == "string" and #title > 0 then return title end
  return nil
end

--------------------------------------------------------------------------------
-- Labels (shared state with the Raycast extension)
--------------------------------------------------------------------------------

--- Custom display labels, written by the Raycast extension.
-- Absent file is the normal case, so check for it first: hs.json.read logs a
-- noisy error when the file does not exist.
local function readLabels()
  if not hs.fs.attributes(STATE_FILE) then return {} end

  local ok, state = pcall(hs.json.read, STATE_FILE)
  if ok and type(state) == "table" and type(state.labels) == "table" then
    return state.labels
  end
  return {}
end

local function labelFor(screen)
  local labels = readLabels()
  return labels[screenKey(screen)] or labels[screen:name()] or screen:name()
end

local function isBuiltin(screen)
  local name = screen:name() or ""
  for _, pattern in ipairs(CONFIG.builtinNames) do
    if name:find(pattern) then return true end
  end
  return false
end

--------------------------------------------------------------------------------
-- Core action
--------------------------------------------------------------------------------

--- Focus the frontmost window on `screen`, activate its app, move the pointer.
function M.focusScreen(screen)
  local screens = sortedScreens()
  local win = topWindowOn(screen, screens)

  if win then
    -- Some apps refuse the first activation attempt, so fall back to
    -- activating the owning application directly.
    if not win:focus() then
      local ok, app = pcall(function() return win:application() end)
      if ok and app then app:activate(true) end
    end
  end

  if CONFIG.movePointer then
    local target
    if win then
      local f = win:frame()
      target = { x = f.x + f.w / 2, y = f.y + f.h / 2 }
    else
      local f = screen:frame() -- usable area, excludes menu bar and Dock
      target = { x = f.x + f.w / 2, y = f.y + f.h / 2 }
    end
    hs.mouse.absolutePosition(target)
  end

  local label = labelFor(screen)
  if win then
    alert(label .. "  ·  " .. (appName(win) or "?"))
  else
    alert(label .. "  ·  no windows")
  end

  return win ~= nil
end

--- Focus slot `index` (1-based, arrangement order).
function M.focusDisplay(index)
  local screen = sortedScreens()[index]
  if not screen then
    alert("Display " .. tostring(index) .. " is not connected")
    return false
  end
  return M.focusScreen(screen)
end

--- Focus a display by its stable key (UUID) or its name.
function M.focusDisplayByKey(key)
  for _, s in ipairs(sortedScreens()) do
    if screenKey(s) == key or s:name() == key then
      return M.focusScreen(s)
    end
  end
  alert("No display named '" .. tostring(key) .. "'")
  return false
end

--------------------------------------------------------------------------------
-- Introspection for the Raycast UI
--------------------------------------------------------------------------------

--- Snapshot of every connected display, as a plain Lua table.
function M.describeDisplays()
  local screens = sortedScreens()
  local focusedWin = hs.window.focusedWindow()
  local focusedScreen = focusedWin and focusedWin:screen() or nil
  local focusedID = focusedScreen and focusedScreen:id() or nil
  local primaryID = hs.screen.primaryScreen() and hs.screen.primaryScreen():id() or nil

  local displays = {}
  for i, s in ipairs(screens) do
    local full = s:fullFrame()
    local win = topWindowOn(s, screens)

    displays[#displays + 1] = {
      index = i,
      key = screenKey(s),
      name = s:name(),
      label = labelFor(s),
      id = s:id(),
      main = (s:id() == primaryID),
      builtin = isBuiltin(s),
      focused = (s:id() == focusedID),
      width = math.floor(full.w + 0.5),
      height = math.floor(full.h + 0.5),
      x = math.floor(full.x + 0.5),
      y = math.floor(full.y + 0.5),
      -- Coerced to strings: hs.json.encode omits nil values, which would make
      -- the key disappear and give the Raycast side an unstable shape.
      topApp = appName(win) or "",
      topTitle = windowTitle(win) or "",
    }
  end

  return {
    accessibility = hs.accessibilityState(),
    hammerspoon = hs.processInfo.version,
    displays = displays,
  }
end

--------------------------------------------------------------------------------
-- Hotkeys
--------------------------------------------------------------------------------

local hotkeys = {}

function M.bindHotkeys()
  for _, hk in ipairs(hotkeys) do pcall(function() hk:delete() end) end
  hotkeys = {}

  for i, bind in ipairs(CONFIG.binds) do
    local chord = table.concat(bind.mods, "+") .. "+" .. bind.key
    local slot = bind.slot or i

    local ok, hk = pcall(hs.hotkey.bind, bind.mods, bind.key, nil, function()
      M.focusDisplay(slot)
    end)

    if ok and hk then
      hotkeys[#hotkeys + 1] = hk
    else
      -- A nil result means the chord is already claimed by something else.
      alert("Display Focus: could not bind " .. chord .. " (already in use?)")
      log("failed to bind %s", chord)
    end
  end

  log("bound %d/%d hotkeys", #hotkeys, #CONFIG.binds)
end

M.bindHotkeys()

-- Slots are positional and resolved at press time, so a display being
-- unplugged or rearranged needs no rebinding. We only log the change.
M.screenWatcher = hs.screen.watcher.new(function()
  log("%d display(s) connected", #sortedScreens())
end)
M.screenWatcher:start()

--------------------------------------------------------------------------------
-- Global entry points (hs -c evaluates in the global environment)
--------------------------------------------------------------------------------

function focusDisplay(index) return M.focusDisplay(index) end
function focusDisplayByKey(key) return M.focusDisplayByKey(key) end
function reloadDisplayHotkeys() M.bindHotkeys() end

--- Focus slot `index` and report the outcome, always as valid JSON.
-- Used by the Raycast extension so it can name the display it focused.
function focusDisplayJSON(index)
  local screen = sortedScreens()[index]
  if not screen then
    return hs.json.encode({ ok = false, label = "Display " .. tostring(index) })
  end
  return hs.json.encode({ ok = M.focusScreen(screen), label = labelFor(screen) })
end

function listDisplaysJSON()
  return hs.json.encode(M.describeDisplays())
end

return M
