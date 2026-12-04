-- MX Master 3 thumb button -> mouse-only action menu on the Mac.
--
-- Logi Options+ sends the thumb button as a bare F18 software event, which
-- Karabiner cannot see (it only intercepts hardware devices). Spokenly's own
-- hotkey is Cmd+Opt+Shift+D; this catches F18 and shows the action menu.
--
-- This only runs while the cursor is on the Mac. With the cursor on a Deskflow
-- client, Deskflow grabs F18 first and the client's own Hyprland bind handles it.

require("hs.ipc") -- lets the `hs` CLI inspect and reload this config
hs.autoLaunch(true)
hs.accessibilityState(true)

local KEY_F18 = 79 -- kVK_F18
local GAP = 0.02

local function typeChord(modifiers, key)
  local steps = {}
  for _, modifier in ipairs(modifiers) do
    steps[#steps + 1] = { modifier, true }
  end
  steps[#steps + 1] = { key, true }
  steps[#steps + 1] = { key, false }
  for i = #modifiers, 1, -1 do
    steps[#steps + 1] = { modifiers[i], false }
  end
  for i, step in ipairs(steps) do
    hs.timer.doAfter(GAP * (i - 1), function()
      hs.eventtap.event.newKeyEvent(step[1], step[2]):post()
    end)
  end
end

local menu
local dismissTap
local menuTimer

local function closeMenu()
  if dismissTap then dismissTap:stop(); dismissTap = nil end
  if menuTimer then menuTimer:stop(); menuTimer = nil end
  if menu then menu:delete(); menu = nil end
end

local actions = {
  spokenly = function() typeChord({ "cmd", "alt", "shift" }, "d") end,
  -- Spokenly's Quick send listens for Return while recording, then inserts and
  -- sends the transcription. Post globally so Spokenly sees the key.
  enter = function() typeChord({}, "return") end,
  cancel = function() typeChord({}, "escape") end,
  sniper = function() typeChord({ "cmd", "shift" }, "2") end,
}

local function drawIcon(canvas, id, x, y)
  local function stroke(points)
    local coordinates = {}
    for _, point in ipairs(points) do
      coordinates[#coordinates + 1] = { x = x + point[1], y = y + point[2] }
    end
    canvas:appendElements({ type = "segments", action = "stroke", coordinates = coordinates,
      strokeColor = { white = 1, alpha = 0.95 }, strokeWidth = 2.2,
      strokeCapStyle = "round", strokeJoinStyle = "round" })
  end

  if id == "spokenly" then
    canvas:appendElements({ type = "rectangle", action = "stroke",
      frame = { x = x - 5, y = y - 11, w = 10, h = 17 },
      roundedRectRadii = { xRadius = 5, yRadius = 5 },
      strokeColor = { white = 1, alpha = 0.95 }, strokeWidth = 2.2 })
    stroke({ { -10, 0 }, { -10, 3 }, { -7, 8 }, { 0, 10 }, { 7, 8 }, { 10, 3 }, { 10, 0 } })
    stroke({ { 0, 10 }, { 0, 14 } })
    stroke({ { -5, 14 }, { 5, 14 } })
  elseif id == "enter" then
    stroke({ { 9, -9 }, { 9, 3 }, { -9, 3 } })
    stroke({ { -4, -2 }, { -9, 3 }, { -4, 8 } })
  elseif id == "cancel" then
    stroke({ { -8, -8 }, { 8, 8 } })
    stroke({ { 8, -8 }, { -8, 8 } })
  elseif id == "sniper" then
    stroke({ { -12, -5 }, { -12, -11 }, { -6, -11 } })
    stroke({ { 6, -11 }, { 12, -11 }, { 12, -5 } })
    stroke({ { -12, 5 }, { -12, 11 }, { -6, 11 } })
    stroke({ { 6, 11 }, { 12, 11 }, { 12, 5 } })
    stroke({ { -6, -3 }, { 6, -3 } })
    stroke({ { -6, 3 }, { 4, 3 } })
  end
end

local function showMenu()
  if menu then closeMenu(); return end

  local size = 300
  local pointer = hs.mouse.absolutePosition()
  local screen = hs.mouse.getCurrentScreen():frame()
  local x = math.max(screen.x, math.min(pointer.x - size / 2, screen.x + screen.w - size))
  local y = math.max(screen.y, math.min(pointer.y - size / 2, screen.y + screen.h - size))

  menu = hs.canvas.new({ x = x, y = y, w = size, h = size })
  menu:level("floating"):behavior({ "canJoinAllSpaces", "fullScreenAuxiliary" }):clickActivating(false)
  menu:appendElements({
    type = "circle", action = "fill", center = { x = 150, y = 150 }, radius = 145,
    fillColor = { white = 0.07, alpha = 0.96 },
  })

  local buttons = {
    { id = "spokenly", x = 87, y = 87, start = 273, title = "Spokenly", subtitle = "Start / stop", shade = 0.20 },
    { id = "enter", x = 213, y = 87, start = 3, title = "Quick send", subtitle = "Stop + Enter", shade = 0.23 },
    { id = "cancel", x = 87, y = 213, start = 183, title = "Cancel", subtitle = "Discard speech", shade = 0.23 },
    { id = "sniper", x = 213, y = 213, start = 93, title = "TextSniper", subtitle = "Capture text", shade = 0.20 },
  }
  local buttonById = {}
  for _, button in ipairs(buttons) do
    button.index = menu:elementCount() + 1
    buttonById[button.id] = button
    menu:appendElements(
      { type = "arc", action = "fill", id = button.id, center = { x = 150, y = 150 }, radius = 141, startAngle = button.start, endAngle = button.start + 84, fillColor = { white = button.shade, alpha = 1 }, trackMouseDown = true, trackMouseEnterExit = true },
      { type = "text", id = button.id, frame = { x = button.x - 58, y = button.y - 9, w = 116, h = 22 }, text = button.title, textAlignment = "center", textSize = 15, textFont = ".AppleSystemUIFontBold", textColor = { white = 1, alpha = 1 }, trackMouseDown = true },
      { type = "text", id = button.id, frame = { x = button.x - 58, y = button.y + 14, w = 116, h = 20 }, text = button.subtitle, textAlignment = "center", textSize = 11, textColor = { white = 1, alpha = 0.85 }, trackMouseDown = true }
    )
    drawIcon(menu, button.id, button.x, button.y - 28)
  end
  local closeIndex = menu:elementCount() + 1
  menu:appendElements(
    { type = "circle", action = "fill", id = "close", center = { x = 150, y = 150 }, radius = 34, fillColor = { white = 0.07, alpha = 1 }, trackMouseDown = true, trackMouseEnterExit = true },
    { type = "text", id = "close", frame = { x = 130, y = 134, w = 40, h = 32 }, text = "×", textAlignment = "center", textSize = 23, textColor = { white = 1, alpha = 0.9 }, trackMouseDown = true }
  )
  local hovered
  local function setHover(canvas, id, active)
    if id == "close" then
      canvas[closeIndex].fillColor = { white = active and 0.25 or 0.07, alpha = 1 }
    elseif buttonById[id] then
      local button = buttonById[id]
      canvas[button.index].fillColor = { white = math.min(button.shade + (active and 0.14 or 0), 1), alpha = 1 }
    end
  end
  menu:mouseCallback(function(canvas, event, id)
    if (id == "close" or buttonById[id]) and event == "mouseEnter" then
      if hovered and hovered ~= id then setHover(canvas, hovered, false) end
      hovered = id
      setHover(canvas, id, true)
      return
    elseif (id == "close" or buttonById[id]) and event == "mouseExit" then
      setHover(canvas, id, false)
      if hovered == id then hovered = nil end
      return
    end
    if event ~= "mouseDown" then return end
    if id == "close" then closeMenu(); return end
    if not actions[id] then return end
    local action = actions[id]
    closeMenu()
    hs.timer.doAfter(0.05, action)
  end)

  dismissTap = hs.eventtap.new({ hs.eventtap.event.types.leftMouseDown, hs.eventtap.event.types.keyDown }, function(event)
    if event:getType() == hs.eventtap.event.types.keyDown then
      if event:getKeyCode() == hs.keycodes.map.escape then closeMenu(); return true end
    else
      local position = event:location()
      if position.x < x or position.x > x + size or position.y < y or position.y > y + size then closeMenu() end
    end
    return false
  end):start()
  menuTimer = hs.timer.doAfter(15, closeMenu)
  menu:show(0.14)
end

-- Optional native wheel (prototypes/gpui-glass-wheel, dry-run preview only).
-- Opt in per machine with a local, uncommitted setting; nothing here names a path:
--   hs -c 'hs.settings.set("glassWheel.path", "/path/to/glass-wheel")'
-- Opt out:  hs -c 'hs.settings.set("glassWheel.path", nil)'
-- With no setting, a missing/non-executable binary, or a launch that fails, F18 shows
-- the Lua menu above. A second press while the wheel is open closes it instead of
-- stacking another one.
local wheelTask
local wheelTerminated = false

local function showWheel()
  if wheelTask and wheelTask:isRunning() then
    wheelTerminated = true
    wheelTask:terminate()
    return
  end
  local path = hs.settings.get("glassWheel.path")
  if type(path) ~= "string" or hs.fs.attributes(path, "mode") ~= "file" then
    showMenu()
    return
  end
  local startedAt = hs.timer.secondsSinceEpoch()
  wheelTerminated = false
  local task
  task = hs.task.new(path, function(exitCode, _, stderr)
    if wheelTask == task then wheelTask = nil end
    if wheelTerminated or exitCode == 0 then return end
    print(string.format("glass-wheel exited %s after %.2fs: %s; falling back to Lua menu",
      tostring(exitCode), hs.timer.secondsSinceEpoch() - startedAt, tostring(stderr)))
    if hs.timer.secondsSinceEpoch() - startedAt < 2 then showMenu() end
  end, { "--timeout", "15" })
  if task and task:start() then
    wheelTask = task
  else
    print("glass-wheel failed to launch; falling back to Lua menu")
    showMenu()
  end
end

local swallowing = false

thumbButtonTap = hs.eventtap.new(
  { hs.eventtap.event.types.keyDown, hs.eventtap.event.types.keyUp },
  function(event)
    if event:getKeyCode() ~= KEY_F18 then return false end
    if event:getType() == hs.eventtap.event.types.keyDown then
      if event:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) == 0 then
        showWheel()
      end
      swallowing = true
      return true
    end
    if swallowing then
      swallowing = false
      return true
    end
    return false
  end
)
thumbButtonTap:start()
