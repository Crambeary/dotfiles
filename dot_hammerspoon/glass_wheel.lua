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

-- Shortcut delivery (opt-in, see init.lua `glassWheel.send`).
-- The wheel binary never sends keys. Started with --emit it prints one
-- `event=result id=<id|none>` line as its last output, then closes (exit 0). This
-- launcher validates that line strictly and, only after the wheel has verifiably exited
-- cleanly, posts the chord itself, with these guards:
--  * the app that was frontmost when F18 opened is the TARGET (the wheel is nonactivating,
--    so it stays frontmost); its pid and bundle id are captured then;
--  * the target is re-verified before EVERY key event, not once. If focus moved, the chord
--    stops, every key still held is released, and the user is told;
--  * the id must be whitelisted; a choice is only honoured from an instance that was not
--    closed, did not fall back and exited 0; it is delivered once;
--  * output completeness is deterministic: the binary's last stdout line is the single
--    `event=result id=<id|none>` (printed before quit, never after SIGTERM/crash). Measured
--    with the real hs.task: on a quick exit the tail of the output arrives inside the exit
--    callback's stdout and/or a final stream chunk (task=nil) after it, in either order,
--    and a line can be split across the two. Each source is kept as its own ordered string,
--    both joins are tried, and one counts only if it ends in exactly one well-formed result
--    line; none by COMPLETE_WAIT, or two result lines, means no action;
--  * "target" is app pid + bundle + focused window + focused UI element (see init.lua);
--    any change cancels. The wheel shows for only ~150 ms after a click when emitting;
--  * reload mid-chord: `shutdown()` (init.lua hs.shutdownCallback) releases held keys
--    synchronously (bounded retries, no timers); a failed key-up stays in `held`, is retried a
--    bounded number of times, and while anything is held F18 only retries the release (it
--    never opens a wheel or sends a chord), so no new shortcut runs over a stuck modifier;
--  * while a choice settles/dispatches, F18 presses are ignored (no overlapping wheel).
-- Why global posting: a pid-targeted event (hs.eventtap.event:post(app)) bypasses other
-- processes' global event taps, so it cannot trigger Spokenly or TextSniper hotkeys. The
-- per-step target check is what bounds the risk. Residual: focus can still move inside one
-- GAP between a check and its post.
M.GAP = 0.02 -- seconds between key events (as the Lua menu)
M.COMPLETE_WAIT = 1.0 -- after a clean exit, how long to wait for the result line
M.RELEASE_RETRIES = 5 -- attempts to release a key whose key-up failed to post
M.MAX_TAIL = 4096 -- bytes kept from each output source for the result line
M.ACTIONS = { -- wire id -> chord (names are hs.eventtap key names)
  spokenly = { mods = { "cmd", "alt", "shift" }, key = "d" },
  quicksend = { mods = {}, key = "return" },
  cancel = { mods = {}, key = "escape" },
  textsniper = { mods = { "cmd", "shift" }, key = "2" },
}

-- Modifiers down in order, key down/up, modifiers up in reverse.
function M.chordSteps(mods, key)
  local steps = {}
  for _, m in ipairs(mods) do steps[#steps + 1] = { m, true } end
  steps[#steps + 1] = { key, true }
  steps[#steps + 1] = { key, false }
  for i = #mods, 1, -1 do steps[#steps + 1] = { mods[i], false } end
  return steps
end

-- Same app AND same focused window AND same focused element (win/focus are nil when the
-- API could not report them; a nil that becomes non-nil, or the reverse, counts as a change).
local function sameTarget(a, b)
  return type(a) == "table" and type(b) == "table" and a.pid ~= nil and a.pid == b.pid
    and a.bundle == b.bundle and a.win == b.win and a.focus == b.focus
end

-- Pure decision for the F18 event tap.
-- Returns handled (swallow the event), swallowing (new state), press (open/close).
function M.f18Decision(isF18, isDown, isAutorepeat, swallowing)
  if not isF18 then return false, swallowing, false end
  if isDown then return true, true, not isAutorepeat end
  if swallowing then return true, false, false end
  return false, swallowing, false
end

-- deps: sendStatus() -> true | false, reason|nil (sending enabled and permitted),
--       frontmost() -> {pid=, bundle=}|nil, post(key, isDown) (global key event),
--       notify(msg),
--       settingsPath() -> string|nil, fileOk(path) -> bool,
--       newTask(path, args, onExit, onOutput) -> task, after(sec, fn) -> timer,
--       menuOpen() -> bool, closeMenu(), showMenu(), log(msg)
function M.new(deps)
  local self = {}
  local cur -- the live instance; held until its process is verified gone
  local sending = false -- a choice is settling or its chord is being posted
  local held = {} -- keys whose key-down was posted and whose key-up has not yet succeeded
  local relTries = 0
  local stopped = false -- shutdown() ran: never post another event

  -- Post key-ups for everything held (reverse order). A key leaves `held` only after its
  -- key-up posted successfully; failures are retried a few times and on shutdown.
  local function release()
    for i = #held, 1, -1 do
      if pcall(deps.post, held[i], false) then table.remove(held, i) end
    end
    if #held == 0 then relTries = 0; return true end
    return false
  end
  local function releaseWithRetry()
    if stopped then return end -- reload/quit: timers belong to a dying Lua state
    if release() then return end
    relTries = relTries + 1
    deps.log("glass-wheel: key-up failed for " .. table.concat(held, ",") .. "; retry " .. relTries)
    if relTries <= M.RELEASE_RETRIES then
      if not pcall(deps.after, M.GAP, releaseWithRetry) then
        deps.notify("Wheel blocked: " .. table.concat(held, ",") .. " still held; press F18 to retry")
      end
    else
      deps.notify("Wheel blocked: " .. table.concat(held, ",") .. " still held; press F18 to retry")
    end
  end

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

  -- Post the chosen chord, re-verifying the target before every event.
  local function dispatch(inst)
    local act = M.ACTIONS[inst.choice]
    local steps = M.chordSteps(act.mods, act.key)
    local function stopWith(msg)
      releaseWithRetry()
      sending = false
      deps.log("glass-wheel send aborted: " .. msg)
      deps.notify("Wheel action not sent: " .. msg)
    end
    local function run(i)
      if stopped then return end
      local okf, now = pcall(deps.frontmost)
      if not okf or not sameTarget(now, inst.target) then
        return stopWith("front app changed")
      end
      local step = steps[i]
      if step[2] then held[#held + 1] = step[1] end -- assume down once we try to post it
      local okp = pcall(deps.post, step[1], step[2])
      if okp and not step[2] then
        for j = #held, 1, -1 do if held[j] == step[1] then table.remove(held, j); break end end
      end
      if not okp then return stopWith("key delivery failed") end
      if i == #steps then sending = false; return end
      local okt = pcall(deps.after, M.GAP, function() run(i + 1) end)
      if not okt then stopWith("timer failed") end
    end
    run(1)
  end

  -- Completion. The binary's LAST stdout line is the single result line
  -- `event=result id=<wire id|none>`. hs.task hands the tail of the output over in two places
  -- with no order guarantee between them: stream chunks (incl. final ones AFTER the exit
  -- callback) and the exit callback's stdout; a line may even be split across them in reverse
  -- order. Three ordered byte strings are kept: S (stream before exit), P (stream after
  -- exit), X (exit stdout). Stream chunks are ordered among themselves, so only P and X can
  -- be misordered: both joins S..P..X and S..X..P are tried, and a join counts only if its
  -- final line is exactly one well-formed result line. No callback timing is involved; no
  -- valid join by the deadline = no action.
  local function resultOf(text)
    if not text:match("\n$") then return nil end
    local _, count = text:gsub("event=result", "")
    if count ~= 1 then return nil end
    local last = text:match("([^\n]*)\n$"):gsub("\r$", "")
    local id = last:match("^event=result id=(%l+)$")
    if id == "none" or (id and M.ACTIONS[id]) then return id end
  end

  local function tryComplete(inst)
    if inst.settled or not inst.exitedClean then return end
    local sx, xs = inst.S .. inst.P .. inst.X, inst.S .. inst.X .. inst.P
    local _, n = sx:gsub("event=result", "")
    local a, b = resultOf(sx), resultOf(xs)
    local id = a or b
    if n <= 1 and not id then return end -- keep waiting for the rest (deadline decides)
    inst.settled = true
    stop(inst.waitTimer)
    if n > 1 or (a and b and a ~= b) then
      sending = false
      deps.log("glass-wheel sent duplicate or ambiguous results; ignored")
      deps.notify("Wheel action ignored: unexpected message")
      return
    end
    inst.choice = id ~= "none" and id or nil
    if not inst.choice then sending = false; return end
    dispatch(inst)
  end

  local function launch(path, emit, target)
    local inst = { buf = "", S = "", P = "", X = "", emit = emit, target = target }
    local function onExit(code, stdout, stderr)
      inst.exited = true
      stop(inst.readyTimer); stop(inst.retryTimer)
      local mine = cur == inst
      if mine then cur = nil end
      if inst.closing then return end -- deliberate close
      if inst.fellBack then showFallback(inst); return end -- exit now verified
      if code == 0 then -- window was shown and closed
        if inst.emit then
          sending = true -- ignore F18 until the choice has settled and been delivered
          inst.exitedClean = true
          local ok, tm = pcall(deps.after, M.COMPLETE_WAIT, function()
            if inst.settled then return end
            inst.settled = true
            sending = false
            deps.log("glass-wheel exited 0 without a complete event=result line; nothing sent")
            deps.notify("Wheel action not sent: incomplete output")
          end)
          if ok then inst.waitTimer = tm else sending = false; return end
          if type(stdout) == "string" then inst.X = stdout:sub(-M.MAX_TAIL) end
          tryComplete(inst)
        end
        return
      end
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
      if inst.emit and type(out) == "string" then
        if inst.exited then inst.P = (inst.P .. out):sub(-M.MAX_TAIL) -- chunk after the exit callback
        else inst.S = (inst.S .. out):sub(-M.MAX_TAIL) end
        tryComplete(inst)
      end
      return true
    end
    local args = { "--timeout", "15" }
    if emit then args[#args + 1] = "--emit" end
    inst.task = deps.newTask(path, args, onExit, onOutput)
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
    if sending then return end -- a chord is in flight; never overlap
    if #held > 0 then -- a key-up failed earlier: stay blocked until it is released
      if release() then deps.notify("Wheel: stuck key released; press F18 again")
      else deps.notify("Wheel blocked: " .. table.concat(held, ",") .. " still held (release failed)") end
      return
    end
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
    -- Sending is on only if enabled, permitted and a target app is known; otherwise the
    -- wheel runs as a labelled preview and the reason is shown.
    local emit, target = false, nil
    local ok, why = deps.sendStatus()
    if ok then
      target = deps.frontmost()
      if target then emit = true else why = "no front app" end
    end
    if not emit and why then deps.notify("Wheel is preview only: " .. why) end
    launch(path, emit, target)
  end

  -- Hammerspoon reload/quit: release anything still held, synchronously.
  function self.shutdown()
    stopped = true -- also makes any pending chord/retry timer a no-op
    sending = false
    for _ = 1, M.RELEASE_RETRIES do if release() then return end end
    deps.log("glass-wheel shutdown: could not release " .. table.concat(held, ","))
    pcall(deps.notify, "Wheel: could not release " .. table.concat(held, ",") .. " on reload")
  end

  function self.active() return cur ~= nil or sending end
  return self
end

return M
