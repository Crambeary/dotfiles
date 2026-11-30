-- MX Master 3 thumb button -> Spokenly toggle on the Mac.
--
-- Logi Options+ sends the thumb button as a bare F18 software event, which
-- Karabiner cannot see (it only intercepts hardware devices). Spokenly's own
-- hotkey is Cmd+Opt+Shift+D so the keyboard keeps working; this catches F18
-- and types that chord as separate modifier/key events.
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

local swallowing = false

thumbButtonTap = hs.eventtap.new(
  { hs.eventtap.event.types.keyDown, hs.eventtap.event.types.keyUp },
  function(event)
    if event:getKeyCode() ~= KEY_F18 then return false end
    if event:getType() == hs.eventtap.event.types.keyDown then
      if event:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) == 0 then
        typeChord({ "cmd", "alt", "shift" }, "d")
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
