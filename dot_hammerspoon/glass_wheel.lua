-- F18 launcher for the optional native glass wheel, with a Lua-menu fallback.
-- All Hammerspoon calls are injected so the state machine runs under plain Lua
-- (see prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua).
--
-- Every launch owns its own `inst` table. Callbacks only ever touch their own
-- instance, so a late callback from an earlier wheel cannot affect a newer one.
local M = {}

M.READY_TIMEOUT = 3 -- seconds to wait for the wheel's `event=ready` line
M.KILL_AFTER = 2 -- seconds after SIGTERM before SIGKILL
M.READY_MARKER = "event=ready"

-- Pure decision for the F18 event tap.
-- Returns handled (swallow the event), swallowing (new state), press (open/close).
function M.f18Decision(isF18, isDown, isAutorepeat, swallowing)
  if not isF18 then return false, swallowing, false end
  if isDown then return true, true, not isAutorepeat end
  if swallowing then return true, false, false end
  return false, swallowing, false
end

-- deps: settingsPath() -> string|nil, fileOk(path) -> bool,
--       newTask(path, args, onExit, onOutput) -> task, after(sec, fn) -> timer,
--       menuOpen() -> bool, closeMenu(), showMenu(), log(msg)
function M.new(deps)
  local self = {}
  local cur -- the live instance, if any

  local function stopTimers(inst)
    if inst.readyTimer then inst.readyTimer:stop(); inst.readyTimer = nil end
  end

  local function terminate(inst)
    if inst.exited or inst.terminating then return end
    inst.terminating = true
    inst.task:terminate()
    inst.killTimer = deps.after(M.KILL_AFTER, function()
      inst.killTimer = nil
      if inst.exited then return end
      inst.task:kill9()
      if cur == inst then cur = nil end
    end)
  end

  local function fallback(inst, why)
    if inst.closing or inst.fellBack then return end
    inst.fellBack = true
    stopTimers(inst)
    deps.log("glass-wheel " .. why .. "; falling back to Lua menu")
    terminate(inst) -- so it cannot pop up over the fallback later
    deps.showMenu()
  end

  local function close(inst)
    inst.closing = true
    stopTimers(inst)
    terminate(inst)
  end

  local function launch(path)
    local inst = { buf = "" }
    local function onExit(code, _, stderr)
      inst.exited = true
      stopTimers(inst)
      if inst.killTimer then inst.killTimer:stop(); inst.killTimer = nil end
      if cur == inst then cur = nil end
      if inst.closing or inst.fellBack then return end -- deliberate or already handled
      if not inst.ready then
        fallback(inst, string.format("exited (%s) before ready: %s", tostring(code), tostring(stderr)))
      end -- after ready, any exit is the user's wheel closing normally
    end
    local function onOutput(_, out)
      if inst.ready or type(out) ~= "string" then return true end
      inst.buf = (inst.buf .. out):sub(-256)
      if inst.buf:find(M.READY_MARKER, 1, true) then
        inst.ready = true
        stopTimers(inst)
      end
      return true
    end
    inst.task = deps.newTask(path, { "--timeout", "15" }, onExit, onOutput)
    if not (inst.task and inst.task:start()) then
      inst.exited = true
      deps.log("glass-wheel failed to launch; falling back to Lua menu")
      deps.showMenu()
      return
    end
    cur = inst
    inst.readyTimer = deps.after(M.READY_TIMEOUT, function()
      inst.readyTimer = nil
      if not inst.ready and not inst.exited then fallback(inst, "not ready in time") end
    end)
  end

  -- One F18 press (not key-repeat).
  function self.press()
    if deps.menuOpen() then deps.closeMenu(); return end
    if cur then
      if not (cur.closing or cur.fellBack) then close(cur) end
      return -- closing or falling back: ignore until the process is gone
    end
    local path = deps.settingsPath()
    if type(path) ~= "string" or not deps.fileOk(path) then
      deps.showMenu()
      return
    end
    launch(path)
  end

  function self.active() return cur ~= nil end
  return self
end

return M
