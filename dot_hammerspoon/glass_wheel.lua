-- F18 launcher for the optional native glass wheel, with a Lua-menu fallback.
-- All Hammerspoon calls are injected so the state machine runs under plain Lua
-- (see prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua).
--
-- Every launch owns its own `inst` table. Callbacks only ever touch their own
-- instance, so a late callback from an earlier wheel cannot affect a newer one.
local M = {}

M.READY_TIMEOUT = 3 -- seconds to wait for the wheel's `event=ready` line
M.RETRY_AFTER = 2 -- seconds between repeated SIGTERMs to an unresponsive child
M.READY_MARKER = "event=ready"
M.STARTUP_FAILURE = 70 -- the binary's explicit "failed before showing a window" exit code

-- Facts about hs.task (installed docs, plus a probe on this machine):
--  * methods used: start and terminate (SIGTERM, owned task only). No numeric-pid
--    kills and no kill9: a child that ignores SIGTERM is never force-killed here.
--  * termination is asynchronous; the process is gone only when the exit callback runs.
--  * the docs allow a last stream chunk after the exit callback (nil task), but it is NOT
--    guaranteed to occur (probe: silent child produced no such call) and the exit callback's
--    stdout is empty when a stream callback is set. So the stream cannot decide an exit.
--
-- Contract with the wheel binary (exit status is the one lifecycle signal that is reliable
-- whatever order the exit callback and stream chunks arrive in):
--   0   window was shown and closed          -> normal close, no fallback
--   70  explicit pre-window startup failure  -> fallback at the verified exit
--   any other code or signal (panic, crash)  -> ambiguous: log only, NO menu, because a
--       crash of a wheel that was shown (its ready line may arrive after the exit callback)
--       must not open an actionable menu under the cursor.
-- A wheel that never reports ready within READY_TIMEOUT while still running is terminated
-- (SIGTERM, owned task) and the fallback opens only after the confirmed exit.
-- Unsupported edge: a crash before the window exists is ambiguous and shows nothing; the
-- next F18 press simply launches again.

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
  local cur -- the live instance; held until its process is verified gone

  local function stop(timer) if timer then timer:stop() end end

  local function showFallback(inst)
    if inst.menuShown then return end
    inst.menuShown = true
    deps.showMenu()
  end

  -- Ask the owned process to end (SIGTERM) and keep asking while it lives.
  -- Never assumes success and never escalates to a pid-based kill.
  local function terminate(inst)
    if inst.exited then return end
    inst.task:terminate()
    if inst.retryTimer then return end
    local function retry()
      inst.retryTimer = nil
      if inst.exited then return end
      deps.log("glass-wheel has not exited after SIGTERM; asking again")
      inst.task:terminate()
      inst.retryTimer = deps.after(M.RETRY_AFTER, retry)
    end
    inst.retryTimer = deps.after(M.RETRY_AFTER, retry)
  end

  local function fallback(inst, why)
    if inst.closing or inst.fellBack then return end
    inst.fellBack = true
    stop(inst.readyTimer)
    deps.log("glass-wheel " .. why .. "; falling back to Lua menu once it has exited")
    if inst.exited then
      showFallback(inst)
      if cur == inst then cur = nil end
    else
      terminate(inst) -- the menu waits for the confirmed exit
    end
  end

  local function close(inst)
    inst.closing = true
    stop(inst.readyTimer)
    terminate(inst)
  end

  local function launch(path)
    local inst = { buf = "" }
    local function onExit(code, _, stderr)
      inst.exited = true
      stop(inst.readyTimer); stop(inst.retryTimer)
      local mine = cur == inst
      if mine then cur = nil end
      if inst.closing then return end -- deliberate close
      if inst.fellBack then showFallback(inst); return end -- exit now verified
      if code == 0 then return end -- window was shown and closed
      if code ~= M.STARTUP_FAILURE then -- ambiguous crash: never open a menu
        deps.log(string.format("glass-wheel exited abnormally (%s): %s; no fallback",
          tostring(code), tostring(stderr)))
        return
      end
      inst.fellBack = true
      deps.log("glass-wheel startup failure: " .. tostring(stderr) .. "; falling back to Lua menu")
      showFallback(inst)
    end
    local function onOutput(_, out) -- task is nil for a final chunk
      if not inst.ready and type(out) == "string" then
        inst.buf = (inst.buf .. out):sub(-256)
        if inst.buf:find(M.READY_MARKER, 1, true) then
          inst.ready = true
          stop(inst.readyTimer)
        end
      end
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
      if cur.closing or cur.fellBack then
        cur.task:terminate() -- still waiting for its exit: ask again, never overlap
      else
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
