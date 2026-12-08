local tap = dofile("dot_hammerspoon/trackpad_wheel.lua")
local fired = 0
local r = tap.new(function() fired = fired + 1 end)

local function contacts(n, dx, spread, device)
  local out = {}
  for i = 1, n do
    out[i] = { type = "indirect", device = device or "pad", touching = true,
      normalizedPosition = { x = 0.4 + (i % 2) * (spread or 0.1) + (dx or 0), y = 0.4 + math.floor((i - 1) / 2) * (spread or 0.1) } }
  end
  if n == 0 then out[1] = { type = "indirect", device = device or "pad", touching = false, phase = "ended" } end
  return out
end
local function frame(n, time, dx, spread, device, gesture)
  r.touches(contacts(n, dx, spread, device), time, gesture)
end
local function expect(n, label) assert(fired == n, label .. ": got " .. fired) end

frame(1, 1); frame(4, 1.05); frame(3, 1.1); frame(0, 1.15); expect(1, "tap")
frame(4, 2); frame(4, 2.1, 0.08); frame(0, 2.15); expect(1, "swipe")
frame(4, 3); frame(4, 3.1, 0, 0.25); frame(0, 3.15); expect(1, "pinch")
frame(4, 4); frame(0, 4.5); expect(1, "hold")
frame(4, 5); frame(5, 5.1); frame(0, 5.15); expect(1, "five fingers")
frame(4, 6); r.click(); frame(0, 6.15); expect(1, "click")
frame(4, 7); frame(4, 7.05, 0, nil, nil, true); frame(0, 7.15); expect(1, "system gesture")
r.key(8); frame(4, 8.1); frame(0, 8.2); expect(1, "typing")
frame(4, 9); frame(3, 9.05); frame(4, 9.1); frame(0, 9.15); expect(1, "recontact")
frame(4, 10, 0, nil, "first"); frame(4, 10, 0, nil, "second"); frame(0, 10.1, 0, nil, "second"); expect(2, "separate device")
frame(0, 10.2, 0, nil, "first"); expect(3, "first device")
-- Observed from Hammerspoon: 4 active, 3 active, then an empty gesture frame.
frame(4, 11); frame(3, 11.08); r.touches({}, 11.1, false); expect(4, "empty release frame")
r.key(12); frame(4, 13); frame(3, 13.05); r.touches({}, 13.1, false); expect(5, "tap after typing stopped")
frame(4, 14); r.touches({}, 14.05, false); expect(5, "empty frame without lift")
frame(0, 14.5); expect(5, "held gesture expires")
frame(4, 15, 0, nil, "first"); frame(4, 15, 0, nil, "second"); frame(3, 15.05, 0, nil, "first"); frame(3, 15.05, 0, nil, "second"); r.touches({}, 15.1, false); expect(5, "ambiguous devices")
frame(0, 15.15, 0, nil, "first"); frame(0, 15.15, 0, nil, "second"); expect(5, "ambiguous tap cancelled")
print("trackpad wheel tests passed")
