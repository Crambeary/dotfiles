-- Recognize a light four-finger tap without consuming trackpad events.
local M = {}
local REQUIRED_FINGERS = 4
local TYPING_QUIET_PERIOD_SECONDS = 0.5
local MAX_CENTROID_MOVEMENT = 0.03
local MAX_SPREAD_CHANGE = 0.04
local MAX_TAP_DURATION_SECONDS = 0.35

function M.new(open)
  local devices = {}
  local lastKey = -math.huge

  local function cancelAll()
    for _, state in pairs(devices) do
      if state.started then state.invalid = true end
    end
  end

  local function frame(state, touches, now, gesture)
    local count, x, y = 0, 0, 0
    for _, touch in ipairs(touches) do
      if touch.phase == "cancelled" then state.invalid = true end
      if touch.touching then
        count = count + 1
        local p = touch.normalizedPosition
        if not p or type(p.x) ~= "number" or type(p.y) ~= "number"
          or p.x ~= p.x or p.y ~= p.y
          or p.x < 0 or p.x > 1 or p.y < 0 or p.y > 1 then
          state.invalid = true
        else
          x, y = x + p.x, y + p.y
        end
      end
    end
    if gesture then state.invalid = true end
    if count > REQUIRED_FINGERS then state.invalid = true end
    if count == REQUIRED_FINGERS and not state.invalid then
      x, y = x / REQUIRED_FINGERS, y / REQUIRED_FINGERS
      local spread = 0
      for _, touch in ipairs(touches) do
        if touch.touching then
          local p = touch.normalizedPosition
          spread = spread + math.sqrt((p.x - x)^2 + (p.y - y)^2) / REQUIRED_FINGERS
        end
      end
      if not state.started then
        state.started, state.x, state.y, state.spread = now, x, y, spread
        if now - lastKey < TYPING_QUIET_PERIOD_SECONDS then state.invalid = true end
      elseif state.lifting or math.sqrt((x - state.x)^2 + (y - state.y)^2) > MAX_CENTROID_MOVEMENT
        or math.abs(spread - state.spread) > MAX_SPREAD_CHANGE then
        state.invalid = true
      end
    elseif count > 0 and state.started then
      state.lifting = true
    end
    if count == 0 then
      local fired = state.started and not state.invalid and now - state.started <= MAX_TAP_DURATION_SECONDS
      state.started, state.invalid, state.lifting = nil, nil, nil
      if fired then open() end
    end
  end

  return {
    key = function(now) lastKey = now; cancelAll() end,
    click = cancelAll,
    touches = function(touches, now, gesture)
      local byDevice = {}
      for _, touch in ipairs(touches or {}) do
        if touch.type == "indirect" and touch.device then
          byDevice[touch.device] = byDevice[touch.device] or {}
          table.insert(byDevice[touch.device], touch)
        end
      end
      -- Some gesture events omit all ended touches. After a partial lift, an
      -- empty ordinary gesture frame completes the only pending device. If
      -- several devices are pending, their identity is ambiguous: cancel.
      if not next(byDevice) and not gesture then
        local pending, count = nil, 0
        for _, state in pairs(devices) do
          if state.started then pending, count = state, count + 1 end
        end
        if count == 1 and pending.lifting then frame(pending, {}, now, false)
        elseif count > 1 then cancelAll() end
      end
      for device, group in pairs(byDevice) do
        devices[device] = devices[device] or {}
        frame(devices[device], group, now, gesture)
      end
    end,
  }
end

return M
