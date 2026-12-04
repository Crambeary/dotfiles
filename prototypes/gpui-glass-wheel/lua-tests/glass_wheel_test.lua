-- Run: luajit prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua  (or `nvim -l`)
-- The fake task exposes ONLY the hs.task methods the launcher may use (start, terminate); calling anything else (kill9, pid, ...) raises, like the real object.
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
  function h.advance(sec) -- step the clock so timers re-armed by callbacks also fire
    local target = h.now + sec
    while h.now < target do
      h.now = math.min(h.now + 0.25, target)
      table.sort(h.timers, function(a, b) return a.at < b.at end)
      for _, tm in ipairs(h.timers) do
        if not tm.dead and not tm.fired and tm.at <= h.now then tm.fired = true; tm.fn() end
      end
    end
  end
  return h
end
local READY = "event=backdrop x\nevent=ready\n"

-- ---- setup paths -----------------------------------------------------------
local n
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

-- ---- exit decisions (contract: 0 closed, 70 startup failure, other = ambiguous) --
local SF = G.STARTUP_FAILURE
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(0); t.stream(READY)   -- final chunk long after the exit callback: still nothing
h.advance(5)
check("exit 0: normal close, never a fallback, even with late/absent ready", h.menus == 0 and not h.wheel.active())
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(SF)
check("explicit startup failure (70): fallback at the verified exit", h.menus == 1 and not h.wheel.active())
t.stream(READY); h.advance(5)
check("late ready chunk after startup failure adds nothing", h.menus == 1)
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(2.5); t.exit(SF)
check("startup failure after 2s before ready still falls back", h.menus == 1)
-- crash of a shown wheel whose ready line is delivered only after the exit callback
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(101); h.advance(5); t.stream(READY); h.advance(5)
check("nonzero crash, ready delivered after exit (beyond any grace): no menu", h.menus == 0 and not h.wheel.active())
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); t.exit(101)
check("nonzero crash after ready: no menu", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(1)
check("ambiguous exit before ready (not 70): no menu, slot cleared, relaunch allowed",
  h.menus == 0 and not h.wheel.active())
h.wheel.press()
check("next press relaunches after an ambiguous crash", #h.tasks == 2)
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(-9) -- signal-style code
check("signal exit: no menu", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]
check("launch uses only start/terminate/isRunning (fake would raise otherwise)", h.wheel.active())

-- ---- fallback waits for verified exit; unresponsive child, no force kill ----
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1)
check("ready timeout: SIGTERM only, no menu yet, slot held", t.terminated == 1 and h.menus == 0 and h.wheel.active())
t.stream(READY)
h.advance(G.RETRY_AFTER * 5)
check("child ignores SIGTERM: asked again, still no menu, slot held", t.terminated >= 5 and h.menus == 0 and h.wheel.active())
h.wheel.press()
check("press while waiting re-sends SIGTERM, never launches or shows menu", #h.tasks == 1 and h.menus == 0)
t.exit(15)  -- delayed exit, long after termination was requested
check("menu appears only after the delayed exit is confirmed", h.menus == 1 and not h.menuOverLive and not h.wheel.active())
n = t.terminated; h.advance(30)
check("no further SIGTERM or menu after exit", t.terminated == n and h.menus == 1)

h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); h.wheel.press()
check("second press SIGTERMs a ready wheel, no menu", t.terminated == 1 and h.menus == 0)
h.advance(G.RETRY_AFTER * 3)
check("wedged closing wheel: retried SIGTERM, still no menu, no new wheel", t.terminated >= 3 and h.menus == 0 and #h.tasks == 1)
h.wheel.press()
check("press on wedged closing wheel launches nothing", #h.tasks == 1 and h.menus == 0)
t.exit(15)
check("deliberate close finally exits: no fallback", h.menus == 0 and not h.wheel.active())
h.wheel.press()
check("then a new wheel may launch", #h.tasks == 2)

-- ---- second press, closing, stale interleavings ----------------------------
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); h.wheel.press()
h.wheel.press()
check("press while closing launches nothing", #h.tasks == 1 and h.menus == 0)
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
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(SF); h.advance(0.5)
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
