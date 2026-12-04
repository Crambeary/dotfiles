-- Run: luajit prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua  (or `nvim -l`)
-- The fake task exposes ONLY the hs.task methods the launcher may use (start, terminate,
-- isRunning, pid); calling anything else (e.g. kill9) raises, like the real object.
package.path = "dot_hammerspoon/?.lua;../../dot_hammerspoon/?.lua;" .. package.path
local G = require("glass_wheel")

local fails, total = 0, 0
local function check(name, cond)
  total = total + 1
  if not cond then fails = fails + 1; print("FAIL " .. name) else print("ok   " .. name) end
end

local function harness(opts)
  opts = opts or {}
  local h = { menus = 0, closes = 0, tasks = {}, timers = {}, now = 0, menu = opts.menuOpen or false,
              path = opts.path == nil and "/bin/wheel" or opts.path, fileOk = opts.fileOk ~= false,
              startOk = opts.startOk ~= false, logs = {}, kills = {}, order = {} }
  local d = {
    settingsPath = function() return h.path end,
    fileOk = function() return h.fileOk end,
    newTask = function(path, args, onExit, onOutput)
      local t = { path = path, args = args, onExit = onExit, onOutput = onOutput,
                  terminated = 0, running = false, nextpid = 100 + #h.tasks }
      local api = {}
      function api.start() t.running = h.startOk; return h.startOk and api or nil end
      function api.terminate() t.terminated = t.terminated + 1; return api end
      function api.isRunning() return t.running end
      function api.pid() return t.nextpid end
      t.api = api
      -- helpers a test uses to play the OS / Hammerspoon
      function t.exit(code, out) t.running = false; onExit(code, out or "", "") end
      function t.stream(out) onOutput(t.running and api or nil, out, "") end
      h.tasks[#h.tasks + 1] = t
      return api
    end,
    after = function(sec, fn)
      local tm = { at = h.now + sec, fn = fn }
      function tm.stop() tm.dead = true end
      h.timers[#h.timers + 1] = tm
      return tm
    end,
    forceKill = function(api)
      h.kills[#h.kills + 1] = api.pid()
    end,
    menuOpen = function() return h.menu end,
    closeMenu = function() h.menu = false; h.closes = h.closes + 1 end,
    showMenu = function()
      h.menu = true; h.menus = h.menus + 1
      -- record whether any task was still alive when the fallback appeared
      for _, t in ipairs(h.tasks) do if t.running and not t.killed then h.menuOverLive = true end end
    end,
    log = function(m) h.logs[#h.logs + 1] = m end,
  }
  h.wheel = G.new(d)
  function h.advance(sec)
    h.now = h.now + sec
    table.sort(h.timers, function(a, b) return a.at < b.at end)
    for _, tm in ipairs(h.timers) do
      if not tm.dead and not tm.fired and tm.at <= h.now then tm.fired = true; tm.fn() end
    end
  end
  return h
end
local READY = "event=backdrop x\nevent=ready\n"
local GRACE = G.EXIT_GRACE + 0.01

-- ---- setup paths -----------------------------------------------------------
local h = harness({ path = false }); h.wheel.press()
check("missing setting shows Lua menu", h.menus == 1 and #h.tasks == 0)
h = harness({ fileOk = false }); h.wheel.press()
check("missing binary shows Lua menu", h.menus == 1 and #h.tasks == 0)
h = harness({ startOk = false }); h.wheel.press()
check("start failure shows Lua menu", h.menus == 1 and not h.wheel.active())
h = harness({ menuOpen = true }); h.wheel.press()
check("open Lua menu is closed first", h.closes == 1 and #h.tasks == 0 and h.menu == false)

-- ---- happy path and normal close -------------------------------------------
h = harness(); h.wheel.press(); local t = h.tasks[1]
check("launch passes timeout arg", t.args[1] == "--timeout")
t.stream(READY); h.advance(10)
check("ready cancels the timeout", h.menus == 0 and t.terminated == 0)
t.exit(0)
h.advance(10)
check("normal exit after ready: no fallback, slot cleared", h.menus == 0 and not h.wheel.active())
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); t.exit(9); h.advance(10)
check("nonzero exit after ready: no fallback", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]
t.stream("event=re"); t.stream("ady\n"); h.advance(10)
check("split ready marker detected", h.menus == 0)

-- ---- finding 3: output arriving around the exit callback -------------------
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(0)                    -- exit callback first ...
t.stream(READY)              -- ... final stream chunk after it, task == nil
h.advance(GRACE)
check("ready line after exit callback: normal close, no fallback", h.menus == 0 and not h.wheel.active())
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(0, READY); h.advance(GRACE)
check("ready line only in exit stdout: no fallback", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(0); h.advance(GRACE)
check("exit 0, never ready: fallback once", h.menus == 1 and not h.wheel.active())
h.advance(10)
check("no second fallback", h.menus == 1)
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(2.5); t.exit(1); 
check("exit decision waits for the grace period", h.menus == 0)
h.advance(GRACE)
check("failure after 2s before ready falls back", h.menus == 1)
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(0); h.wheel.press()
check("press during exit grace is ignored", #h.tasks == 1 and h.menus == 0)

-- ---- finding 2: fallback waits for verified exit ---------------------------
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1)
check("ready timeout terminates but does not show the menu yet", t.terminated == 1 and h.menus == 0 and h.wheel.active())
t.stream(READY)  -- slow wheel becomes ready while dying: still falls back, nothing shows after
t.exit(15)
check("menu shown only after exit is verified", h.menus == 1 and not h.menuOverLive and not h.wheel.active())
h.advance(10)
check("late timers add nothing after fallback", h.menus == 1)
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1); h.wheel.press()
check("press while fallback pending is ignored", #h.tasks == 1 and h.menus == 0)

-- ---- finding 1: forced termination without kill9, slot kept until exit ------
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1)
h.advance(G.KILL_AFTER + 0.1)
check("unresponsive process gets SIGKILL via forceKill of its own pid", #h.kills == 1 and h.kills[1] == t.nextpid)
check("fallback shows after SIGKILL even before reap", h.menus == 1)
check("slot retained until verified exit", h.wheel.active())
h.wheel.press()  -- closes the menu
h.wheel.press()  -- must not launch a second wheel (or loop) while the first is unreaped
check("no overlapping launch while unreaped", #h.tasks == 1)
h.advance(G.KILL_AFTER + 0.1)
check("SIGKILL retried while still unreaped", #h.kills == 2)
t.exit(9)
check("exit frees the slot, no extra menu", not h.wheel.active() and h.menus >= 1)
h.menu = false; h.wheel.press()
check("new launch allowed after verified exit", #h.tasks == 2)
-- deliberate close of a wedged ready wheel
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); h.wheel.press()
check("second press terminates ready wheel", t.terminated == 1 and h.menus == 0)
h.advance(G.KILL_AFTER + 0.1)
check("wedged closing wheel is SIGKILLed", #h.kills == 1)
h.wheel.press()
check("wedged and unreaped: Lua menu offered, no new wheel", #h.tasks == 1 and h.menus == 1)
t.exit(9)
check("verified exit clears slot", not h.wheel.active() and h.menus == 1)

-- ---- second press, closing, stale interleavings ----------------------------
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); h.wheel.press()
h.wheel.press()
check("press while closing is ignored", #h.tasks == 1 and t.terminated == 1)
t.exit(15); h.advance(10)
check("deliberate close: no fallback menu", h.menus == 0 and not h.wheel.active())
h = harness(); h.wheel.press(); t = h.tasks[1]; h.wheel.press()
t.exit(15); h.advance(10)
check("press during launch closes it, no fallback", t.terminated == 1 and h.menus == 0 and #h.tasks == 1)

h = harness(); h.wheel.press(); local old = h.tasks[1]; old.stream(READY); h.wheel.press()
old.exit(15)
h.wheel.press(); local new = h.tasks[2]; new.stream(READY)
old.exit(15); old.stream("event=ready\n")   -- stale delivery after the new wheel exists
h.advance(10)
check("stale callbacks/timers do not touch the new wheel", h.menus == 0 and new.terminated == 0 and h.wheel.active())

-- ---- fallback menu then press ----------------------------------------------
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(1); h.advance(GRACE)
h.wheel.press()
check("press with fallback menu open closes it, no new wheel", h.closes == 1 and #h.tasks == 1)

-- ---- key swallowing / autorepeat -------------------------------------------
local hd, sw, press = G.f18Decision(true, true, false, false)
check("F18 down: swallowed, opens", hd and sw and press)
hd, sw, press = G.f18Decision(true, true, true, true)
check("F18 autorepeat: swallowed, no press", hd and sw and not press)
hd, sw, press = G.f18Decision(true, false, false, true)
check("F18 up after down: swallowed, state cleared", hd and not sw and not press)
hd, sw, press = G.f18Decision(true, false, false, false)
check("stray F18 up passes through", not hd and not sw and not press)
hd, sw, press = G.f18Decision(false, true, false, false)
check("other keys untouched", not hd and not press)

print(string.format("%d checks, %d failed", total, fails))
os.exit(fails == 0 and 0 or 1)
