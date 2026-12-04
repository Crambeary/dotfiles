-- F18 launcher for the optional native glass wheel, with a Lua-menu fallback.
-- All Hammerspoon calls are injected so the state machine runs under plain Lua
-- (see prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua).
--
-- Every launch owns its own `inst` table. Callbacks only ever touch their own
-- instance, so a late callback from an earlier wheel cannot affect a newer one.
local M = {}

M.READY_TIMEOUT = 3 -- seconds to wait for the wheel's `event=ready` line
M.KILL_AFTER = 2 -- seconds between SIGTERM, SIGKILL and the retry
M.EXIT_GRACE = 0.3 -- seconds to wait for output delivered after the exit callback
M.READY_MARKER = "event=ready"

-- hs.task facts this relies on (from the installed Hammerspoon docs):
--  * methods used: start, terminate (SIGTERM), isRunning, pid. There is no kill9.
--  * "the stream callback may be invoked one last time after the termination callback
--    has already been invoked", with a nil task. So an exit before ready is not final:
--    we wait EXIT_GRACE for late output (and also check the exit callback's stdout).
--  * termination is asynchronous: the process is only known gone when the exit
--    callback runs. The launch slot is held until then, so wheels never overlap.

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
--       forceKill(task) (SIGKILL that task's own pid, only while it is still running),
--       menuOpen() -> bool, closeMenu(), showMenu(), log(msg)
function M.new(deps)
  local self = {}
  local cur -- the live instance, if any; held until its process is verified gone

  local function stop(timer) if timer then timer:stop() end end

  local function showFallback(inst)
    if inst.menuShown then return end
    inst.menuShown = true
    deps.showMenu()
  end

  -- Ask the process to end, escalate if it does not. Never assumes success.
  local function terminate(inst)
    if inst.exited or inst.terminating then return end
    inst.terminating = true
    inst.task:terminate()
    inst.killTimer = deps.after(M.KILL_AFTER, function()
      if inst.exited then return end
      deps.log("glass-wheel ignored SIGTERM; sending SIGKILL")
      deps.forceKill(inst.task)
      inst.killed = true
      -- A SIGKILLed process cannot draw, so the fallback may show now even if the
      -- exit callback is slow.
      if inst.fellBack then showFallback(inst) end
      inst.killTimer = deps.after(M.KILL_AFTER, function()
        if inst.exited then return end
        deps.log("glass-wheel still not reaped after SIGKILL; retrying")
        deps.forceKill(inst.task)
      end)
    end)
  end

  local function fallback(inst, why)
    if inst.closing or inst.fellBack then return end
    inst.fellBack = true
    stop(inst.readyTimer)
    deps.log("glass-wheel " .. why .. "; falling back to Lua menu")
    if inst.exited then -- process already gone: nothing can pop up later
      showFallback(inst)
      if cur == inst then cur = nil end
    else
      terminate(inst) -- the menu is shown once the process is verified gone
    end
  end

  local function close(inst)
    inst.closing = true
    stop(inst.readyTimer)
    terminate(inst)
  end

  local function launch(path)
    local inst = { buf = "" }
    local function noteOutput(out)
      if inst.ready or type(out) ~= "string" then return end
      inst.buf = (inst.buf .. out):sub(-256)
      if inst.buf:find(M.READY_MARKER, 1, true) then
        inst.ready = true
        stop(inst.readyTimer)
      end
    end
    local function onExit(code, out, stderr)
      inst.exited = true
      stop(inst.readyTimer); stop(inst.killTimer)
      noteOutput(out)
      if inst.closing then
        if cur == inst then cur = nil end
      elseif inst.fellBack then -- verified gone: now it is safe to show the menu
        showFallback(inst)
        if cur == inst then cur = nil end
      elseif inst.ready then -- normal close of a wheel that did show
        if cur == inst then cur = nil end
      else
        -- Decide after a short grace: the last stream chunk may arrive after this callback.
        inst.exitInfo = string.format("exited (%s): %s", tostring(code), tostring(stderr))
        inst.graceTimer = deps.after(M.EXIT_GRACE, function()
          if cur == inst then cur = nil end
          if inst.ready then return end -- normal close of a wheel that did show
          deps.log("glass-wheel " .. inst.exitInfo .. " before ready; falling back to Lua menu")
          inst.fellBack = true
          showFallback(inst)
        end)
      end
    end
    local function onOutput(_, out) -- task is nil for the final chunk
      noteOutput(out)
      return true
    end
    inst.task = deps.newTask(path, { "--timeout", "15" }, onExit, onOutput)
    if not (inst.task and inst.task:start()) then
      inst.exited = true
      deps.log("glass-wheel failed to launch; falling back to Lua menu")
      showFallback(inst)
      return
    end
    cur = inst
    inst.readyTimer = deps.after(M.READY_TIMEOUT, function()
      if not inst.ready and not inst.exited then fallback(inst, "not ready in time") end
    end)
  end

  -- One F18 press (not key-repeat).
  function self.press()
    if deps.menuOpen() then deps.closeMenu(); return end
    if cur then
      if cur.killed and not cur.menuShown then
        -- SIGKILLed but not yet reaped: it cannot draw, but never start another wheel.
        cur.menuShown = true
        deps.showMenu()
      elseif not (cur.closing or cur.fellBack or cur.graceTimer) then
        close(cur)
      end
      return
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
