-- Run: luajit prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua  (or `nvim -l`)
package.path = "../../dot_hammerspoon/?.lua;dot_hammerspoon/?.lua;" .. package.path
local ok, G = pcall(require, "glass_wheel")
if not ok then package.path = "../../../dot_hammerspoon/?.lua;" .. package.path; G = require("glass_wheel") end

local fails, total = 0, 0
local function check(name, cond)
  total = total + 1
  if not cond then fails = fails + 1; print("FAIL " .. name) else print("ok   " .. name) end
end

-- Deterministic harness: manual clock and controllable fake tasks.
local function harness(opts)
  opts = opts or {}
  local h = { menus = 0, closes = 0, tasks = {}, timers = {}, now = 0, menu = opts.menuOpen or false,
              path = opts.path == nil and "/bin/wheel" or opts.path, fileOk = opts.fileOk ~= false,
              startOk = opts.startOk ~= false, logs = {} }
  local d = {
    settingsPath = function() return h.path end,
    fileOk = function() return h.fileOk end,
    newTask = function(path, args, onExit, onOutput)
      local t = { path = path, args = args, onExit = onExit, onOutput = onOutput, terminated = 0, killed = 0 }
      function t:start() return h.startOk and self or nil end
      function t:terminate() self.terminated = self.terminated + 1 end
      function t:kill9() self.killed = self.killed + 1 end
      h.tasks[#h.tasks + 1] = t
      return t
    end,
    after = function(sec, fn)
      local tm = { at = h.now + sec, fn = fn }
      function tm:stop() self.dead = true end
      h.timers[#h.timers + 1] = tm
      return tm
    end,
    menuOpen = function() return h.menu end,
    closeMenu = function() h.menu = false; h.closes = h.closes + 1 end,
    showMenu = function() h.menu = true; h.menus = h.menus + 1 end,
    log = function(m) h.logs[#h.logs + 1] = m end,
  }
  h.wheel = G.new(d)
  function h.advance(sec)
    h.now = h.now + sec
    for _, tm in ipairs(h.timers) do
      if not tm.dead and not tm.fired and tm.at <= h.now then tm.fired = true; tm.fn() end
    end
  end
  return h
end
local function ready(t) t.onOutput(t, "event=backdrop x\nevent=ready\n", "") end

-- missing setting / missing file / start failure -> Lua menu
local h = harness({ path = false }); h.wheel.press()
check("missing setting shows Lua menu", h.menus == 1 and #h.tasks == 0)
h = harness({ fileOk = false }); h.wheel.press()
check("missing binary shows Lua menu", h.menus == 1 and #h.tasks == 0)
h = harness({ startOk = false }); h.wheel.press()
check("start failure shows Lua menu", h.menus == 1 and not h.wheel.active())

-- Lua menu already open: next press closes it, no wheel
h = harness({ menuOpen = true }); h.wheel.press()
check("open Lua menu is closed first", h.closes == 1 and #h.tasks == 0 and h.menu == false)

-- happy path: ready, normal close by the wheel itself (exit 0), no fallback
h = harness(); h.wheel.press(); local t = h.tasks[1]
check("launch passes timeout arg", t.args[1] == "--timeout")
ready(t); h.advance(10)
check("ready cancels the timeout", h.menus == 0 and t.terminated == 0)
t.onExit(0, "", "")
check("normal exit after ready: no fallback, instance cleared", h.menus == 0 and not h.wheel.active())
-- nonzero exit after ready is still the user's wheel going away
h = harness(); h.wheel.press(); t = h.tasks[1]; ready(t); t.onExit(9, "", "")
check("nonzero exit after ready: no fallback", h.menus == 0)

-- ready marker split across chunks
h = harness(); h.wheel.press(); t = h.tasks[1]
t.onOutput(t, "event=re", ""); t.onOutput(t, "ady\n", ""); h.advance(10)
check("split ready marker detected", h.menus == 0)

-- exits successfully without ever reporting ready -> fallback (once)
h = harness(); h.wheel.press(); t = h.tasks[1]; t.onExit(0, "", "")
check("exit 0 without ready falls back", h.menus == 1)
h.advance(10)
check("no double fallback from timer", h.menus == 1)
-- fails late (after 2s) but before ready
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(2.5); t.onExit(1, "", "boom")
check("failure after 2s before ready falls back", h.menus == 1)

-- never ready, never exits: timeout falls back, terminates, later exit adds nothing
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1)
check("ready timeout falls back and terminates", h.menus == 1 and t.terminated == 1)
t.onOutput(t, "event=ready\n", "")
t.onExit(15, "", "")
check("late ready/exit after fallback changes nothing", h.menus == 1 and not h.wheel.active())
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1); h.advance(G.KILL_AFTER + 0.1)
check("stuck process is killed and slot freed", t.killed == 1 and not h.wheel.active())

-- second press closes the open wheel; no fallback menu; presses while closing ignored
h = harness(); h.wheel.press(); t = h.tasks[1]; ready(t); h.wheel.press()
check("second press terminates the wheel", t.terminated == 1 and #h.tasks == 1)
h.wheel.press()
check("press while closing is ignored", #h.tasks == 1 and t.terminated == 1)
t.onExit(15, "", "")
check("deliberate close: no fallback menu", h.menus == 0 and not h.wheel.active())
-- second press before ready also closes (no stacking)
h = harness(); h.wheel.press(); t = h.tasks[1]; h.wheel.press()
check("press during launch closes it", t.terminated == 1 and #h.tasks == 1)
t.onExit(15, "", "")
check("closed during launch: no fallback", h.menus == 0)

-- interleaving: stale callback of a terminated wheel arrives after a NEW wheel started
h = harness(); h.wheel.press(); local old = h.tasks[1]; ready(old); h.wheel.press()
old.onExit(15, "", "")           -- exit callback delivered
h.wheel.press(); local new = h.tasks[2]
check("new wheel launched after old exit", new ~= nil and h.wheel.active())
ready(new)
old.onExit(15, "", "")           -- duplicate/stale delivery
old.onOutput(old, "event=ready\n", "")
check("stale callback does not show Lua menu over new wheel", h.menus == 0 and new.terminated == 0)
h.advance(10)
check("stale timers do not touch new wheel", h.menus == 0 and new.terminated == 0)
-- exit callback arrives AFTER the next press already started a new wheel (kill-timer freed the slot)
h = harness(); h.wheel.press(); old = h.tasks[1]; h.wheel.press()
h.advance(G.KILL_AFTER + 0.1); h.wheel.press(); new = h.tasks[2]; ready(new)
old.onExit(15, "", "")
check("late old exit after new launch is ignored", h.menus == 0 and new.terminated == 0 and h.wheel.active())

-- fallback menu then press closes the menu (not a new wheel) even though setting is enabled
h = harness(); h.wheel.press(); t = h.tasks[1]; t.onExit(1, "", "x")
check("fallback menu is up", h.menus == 1)
h.wheel.press()
check("press with fallback menu open closes it", h.closes == 1 and #h.tasks == 1)

-- key swallowing / autorepeat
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
