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
              startOk = opts.startOk ~= false, logs = {}, kills = {}, order = {},
              posts = {}, notes = {}, front = { pid = 1, bundle = "app.target" },
              send = opts.send, sendWhy = opts.sendWhy, onPost = opts.onPost }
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
    sendStatus = function() if h.send then return true end return false, h.sendWhy end,
    frontmost = function() return h.front end,
    post = function(key, down)
      h.posts[#h.posts + 1] = key .. (down and "+" or "-")
      if h.onPost then h.onPost(h, #h.posts) end
    end,
    notify = function(m) h.notes[#h.notes + 1] = m end,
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

-- ---- shortcut delivery -----------------------------------------------------
local function seq(h2) return table.concat(h2.posts, " ") end
local CHORDS = {
  spokenly = "cmd+ alt+ shift+ d+ d- shift- alt- cmd-",
  quicksend = "return+ return-",
  cancel = "escape+ escape-",
  textsniper = "cmd+ shift+ 2+ 2- shift- cmd-",
}
for id, want in pairs(CHORDS) do
  h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
  check(id .. ": launched with --emit and timeout", t.args[1] == "--timeout" and t.args[3] == "--emit")
  t.stream(READY); t.stream("event=choose id=" .. id .. "\n")
  check(id .. ": nothing sent while the wheel is still open", #h.posts == 0)
  t.exit(0); h.advance(2)
  check(id .. ": exact chord, once", seq(h) == want)
  check(id .. ": no notification, slot free", #h.notes == 0 and not h.wheel.active())
end
-- preview (send off): no --emit, nothing sent, no notice when merely disabled
h = harness(); h.wheel.press(); t = h.tasks[1]
t.stream("event=choose id=cancel\n"); t.exit(0); h.advance(2)
check("send disabled: no --emit, choice ignored, silent", #t.args == 2 and #h.posts == 0 and #h.notes == 0)
-- permission missing: preview with a reason
h = harness({ sendWhy = "Accessibility permission missing" }); h.wheel.press(); t = h.tasks[1]
t.stream("event=choose id=cancel\n"); t.exit(0); h.advance(2)
check("no permission: preview only, reason shown, nothing sent",
  #t.args == 2 and #h.posts == 0 and #h.notes == 1 and h.notes[1]:find("Accessibility", 1, true))
-- no target app
h = harness({ send = true }); h.front = nil; h.wheel.press(); t = h.tasks[1]
t.stream("event=choose id=cancel\n"); t.exit(0); h.advance(2)
check("no front app at open: preview only, nothing sent", #t.args == 2 and #h.posts == 0 and #h.notes == 1)

-- rejected messages
local function sendLines(lines, code)
  local h2 = harness({ send = true }); h2.wheel.press(); local t2 = h2.tasks[1]
  t2.stream(READY)
  for _, l in ipairs(lines) do t2.stream(l) end
  t2.exit(code or 0); h2.advance(2)
  return h2
end
check("duplicate identical choice: nothing sent", #sendLines({ "event=choose id=cancel\n", "event=choose id=cancel\n" }).posts == 0)
check("conflicting choices: nothing sent", #sendLines({ "event=choose id=cancel\n", "event=choose id=spokenly\n" }).posts == 0)
local bads = { "event=choose id=Cancel\n", "event=choose id=cancel \n", "event=choose id=enter\n", "event=choose id=\n",
  "event=choose\n", "event=chooseid=cancel\n", "event=choose id=cancel extra\n", "event=choose id=cancel;d\n",
  "xevent=choose id=cancel\n" }
for _, b in ipairs(bads) do
  local h2 = sendLines({ b })
  check("malformed " .. b:gsub("\n", "\\n") .. ": nothing sent", #h2.posts == 0)
end
h = sendLines({ "event=choose id=cancel" }) -- no newline: incomplete
check("unterminated line is not honoured", #h.posts == 0)
h = sendLines({ "event=choose id=can", "cel\n" })
check("line split across chunks is reassembled", seq(h) == CHORDS.cancel)
h = sendLines({ string.rep("x", 600) })
check("oversize unterminated output rejects", #h.posts == 0)
h = sendLines({ "event=choose id=cancel\n", string.rep("y", 600) })
check("oversize junk after a good choice rejects", #h.posts == 0)
check("malformed message is reported", #sendLines({ "event=choose id=zzz\n" }).notes == 1)
check("nonzero exit with a choice: nothing sent", #sendLines({ "event=choose id=cancel\n" }, 101).posts == 0)
check("startup failure with a choice: nothing sent, fallback only",
  (function() local h2 = sendLines({ "event=choose id=cancel\n" }, SF); return #h2.posts == 0 and h2.menus == 1 end)())

-- close / dismissal / cancellation sends nothing
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]; t.stream(READY); t.exit(0); h.advance(2)
check("dismissal (exit 0, no choice): nothing sent", #h.posts == 0 and #h.notes == 0 and not h.wheel.active())
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]; t.stream(READY)
t.stream("event=choose id=cancel\n"); h.wheel.press(); t.exit(15); h.advance(2)
check("F18 closes the wheel after a choice: choice dropped", #h.posts == 0)
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]; h.advance(3.5)
t.stream("event=choose id=cancel\n"); t.exit(SF); h.advance(2)
check("fallback instance never sends", #h.posts == 0)
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=cancel\n"); t.exit(0); t.stream("event=choose id=cancel\n"); h.advance(2)
check("duplicate arriving after the exit callback: rejects everything", #h.posts == 0 and #h.notes == 1)
-- exit arrives first, choice chunk shortly after (within SETTLE)
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY); t.exit(0); t.stream("event=choose id=cancel\n"); h.advance(2)
check("choice chunk arriving just after the exit callback still counts", seq(h) == CHORDS.cancel)
-- F18 presses during settle/dispatch are ignored; afterwards a new wheel opens
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0)
h.wheel.press(); h.wheel.press()
check("F18 during settle opens nothing", #h.tasks == 1)
h.advance(0.07)
h.wheel.press()
check("F18 mid-chord opens nothing", #h.tasks == 1 and #h.posts < 8)
h.advance(2)
check("chord completed", seq(h) == CHORDS.spokenly)
h.wheel.press()
check("F18 after the chord opens a new wheel", #h.tasks == 2)

-- target validation
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=cancel\n"); h.front = { pid = 2, bundle = "app.other" }; t.exit(0); h.advance(2)
check("focus changed before dispatch: nothing sent, user told", #h.posts == 0 and #h.notes == 1)
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=cancel\n"); h.front = { pid = 1, bundle = "app.other" }; t.exit(0); h.advance(2)
check("same pid, different bundle: rejected", #h.posts == 0)
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=cancel\n"); h.front = nil; t.exit(0); h.advance(2)
check("no front app at dispatch: rejected", #h.posts == 0 and #h.notes == 1)
-- focus changes DURING a chord, at every step boundary: stops, releases what is held
for stepAt = 1, 7 do
  h = harness({ send = true, onPost = function(hh, n) if n == stepAt then hh.front = { pid = 9, bundle = "app.other" } end end })
  h.wheel.press(); t = h.tasks[1]
  t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0); h.advance(2)
  local downs, ups = {}, {}
  for _, p in ipairs(h.posts) do
    local k, d = p:sub(1, -2), p:sub(-1)
    if d == "+" then downs[k] = (downs[k] or 0) + 1 else ups[k] = (ups[k] or 0) + 1 end
  end
  local balanced = true
  for k, c in pairs(downs) do if ups[k] ~= c then balanced = false end end
  check("focus change after event " .. stepAt .. ": stops, every key released",
    #h.posts >= stepAt and balanced and #h.notes == 1 and not h.wheel.active())
  check("focus change after event " .. stepAt .. ": no event beyond the release",
    #h.posts <= stepAt + stepAt) -- at most the keys held so far are released
end
h = harness({ send = true, onPost = function(hh, n) if n == 3 then error("tap died") end end })
h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0); h.advance(2)
check("post error mid-chord: aborts, releases held keys, informs",
  #h.notes == 1 and not h.wheel.active() and h.posts[#h.posts] == "cmd-")
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=cancel\n"); t.exit(0); h.advance(2)
check("slot free after dispatch: new press opens a wheel", (function() h.wheel.press(); return #h.tasks == 2 end)())

print(string.format("%d checks, %d failed", total, fails))
os.exit(fails == 0 and 0 or 1)
