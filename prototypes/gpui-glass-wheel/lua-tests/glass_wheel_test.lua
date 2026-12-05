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
      local t = { path = path, args = args,  onExit = onExit, onOutput = onOutput,
                  terminated = 0, running = false, nextpid = 100 + #h.tasks }
      local api = {}
      function api.start() t.running = h.startOk; return h.startOk and api or nil end
      function api.terminate() t.terminated = t.terminated + 1; return api end
      function api.isRunning() return t.running end
      t.api = api
      -- helpers a test uses to play the OS / Hammerspoon
      function t.stream(out)
        for id in out:gmatch("event=choose id=([^\n]*)") do t.lastId = id end
        onOutput(t.running and api or nil, out, "")
      end
      -- a normal wheel prints its single result line last, before exiting; tests opt out
      -- with t.noEnd. The line travels in the exit callback's stdout (as the real hs.task does).
      function t.exit(code, out)
        if code == 0 and #args == 3 and not t.noEnd and not t.ended then
          t.ended = true; out = (out or "") .. "event=result id=" .. (t.lastId or "none") .. "\n"
        end
        t.running = false; onExit(code, out or "", "")
      end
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
local bads = { "event=choose id=Cancel\n", "event=choose id=cancel \n", "event=choose id=enter\n", "event=choose id=\n",
  "event=choose\n", "event=chooseid=cancel\n", "event=choose id=cancel extra\n", "event=choose id=cancel;d\n" }
for _, b in ipairs(bads) do
  local h2 = sendLines({ b })
  check("malformed " .. b:gsub("\n", "\\n") .. ": nothing sent", #h2.posts == 0)
end
h = sendLines({ "event=choose id=cancel" }) -- no newline: incomplete
check("unterminated line is not honoured", #h.posts == 0)
h = harness({ send = true }); h.wheel.press(); t = h.tasks[1]; t.noEnd = true
t.stream(READY .. "event=result id=can"); t.stream("cel\n"); t.exit(0); h.advance(2)
check("result line split across stream chunks is reassembled", seq(h) == CHORDS.cancel)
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
-- completeness: the single final `event=result id=<id|none>` line, whichever callback carries it
local function started()
  local hh = harness({ send = true }); hh.wheel.press(); local tt = hh.tasks[1]
  tt.noEnd = true; tt.stream(READY); return hh, tt
end
local function sentCount(hh) return #hh.posts end
h, t = started(); t.exit(0); h.advance(0.5)
check("exit first: nothing sent while the result line is missing", #h.posts == 0 and h.wheel.active())
t.stream("event=result id=cancel\n"); h.advance(2)
check("late final stream chunk (500 ms after exit) is delivered once", seq(h) == CHORDS.cancel)
h, t = started(); t.exit(0, "event=result id=quicksend\n"); h.advance(2)
check("result inside the exit callback's stdout is delivered", seq(h) == CHORDS.quicksend)
-- a line split across the two sources, in BOTH callback orders (the reviewer's reverse case)
h, t = started(); t.stream("event=result id="); t.exit(0, "cancel\n"); h.advance(2)
check("split: prefix in stream, suffix in exit stdout", seq(h) == CHORDS.cancel)
h, t = started(); t.exit(0, "event=result id="); h.advance(0.3); t.stream("cancel\n"); h.advance(2)
check("split: prefix in exit stdout, suffix arrives later in stream", seq(h) == CHORDS.cancel)
h, t = started(); t.exit(0, "cancel\n"); h.advance(0.3); t.stream("event=result id="); h.advance(2)
check("split in reverse order, suffix in exit stdout, prefix streamed late", seq(h) == CHORDS.cancel)
h, t = started(); t.stream("event=result id=can"); h.advance(0.3); t.exit(0, "c"); t.stream("el\n"); h.advance(2)
check("split three ways (stream, exit stdout, late stream) decodes once", seq(h) == CHORDS.cancel)
h, t = started(); t.stream("event=result id=cancel\n"); t.exit(0, "event=result id=cancel\n"); h.advance(2)
check("two result lines (one per source): rejected", #h.posts == 0 and #h.notes == 1)
h, t = started(); t.stream("event=result id=cancel\nevent=result id=spokenly\n"); t.exit(0); h.advance(2)
check("conflicting result lines: rejected", #h.posts == 0 and #h.notes == 1)
h, t = started(); t.stream("event=result id=cancel\n"); t.exit(0, "event=log\n"); h.advance(2)
check("result followed by other output is not the final line: nothing sent", #h.posts == 0)
h, t = started(); t.stream("event=result id=cancel"); t.exit(0); h.advance(G.COMPLETE_WAIT + 0.5)
check("unterminated result: nothing sent, user told, lock released", #h.posts == 0 and #h.notes == 1 and not h.wheel.active())
t.stream("\n"); h.advance(2)
check("completion after the deadline does not resurrect it", #h.posts == 0 and #h.notes == 1)
h, t = started(); t.stream("event=result id=Cancel\n"); t.exit(0); h.advance(2)
check("non-whitelisted id: nothing sent", #h.posts == 0)
h, t = started(); t.exit(0, "event=result id=none\n"); h.advance(2)
check("result none: nothing sent, silent, lock released", #h.posts == 0 and #h.notes == 0 and not h.wheel.active())
h, t = started(); t.stream("event=result id=cancel\n"); h.advance(2)
check("result without a verified exit: nothing sent", #h.posts == 0)
h, t = started(); t.stream("event=result id=cancel\n"); t.exit(15); h.advance(2)
check("result but killed by signal: nothing sent", #h.posts == 0)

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

-- the target includes the focused window and element, not just the app
h = harness({ send = true }); h.front = { pid = 1, bundle = "app.target", win = 10, focus = "fieldA" }
h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=quicksend\n")
h.front = { pid = 1, bundle = "app.target", win = 11, focus = "fieldA" }; t.exit(0); h.advance(2)
check("same app, different window: nothing sent, told", #h.posts == 0 and #h.notes == 1)
h = harness({ send = true }); h.front = { pid = 1, bundle = "app.target", win = 10, focus = "fieldA" }
h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=quicksend\n")
h.front = { pid = 1, bundle = "app.target", win = 10, focus = "fieldB" }; t.exit(0); h.advance(2)
check("same window, different focused element: nothing sent", #h.posts == 0 and #h.notes == 1)
h = harness({ send = true }); h.front = { pid = 1, bundle = "app.target", win = 10, focus = "fieldA" }
h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=quicksend\n"); t.exit(0); h.advance(2)
check("same app+window+element: delivered", seq(h) == CHORDS.quicksend)
h = harness({ send = true, onPost = function(hh, n) if n == 2 then hh.front = { pid = 1, bundle = "app.target", win = 99 } end end })
h.front = { pid = 1, bundle = "app.target", win = 10 }
h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0); h.advance(2)
check("window changes mid-chord: stops and releases", #h.notes == 1 and h.posts[#h.posts] == "cmd-" or h.posts[#h.posts] == "alt-")

-- Hammerspoon reload/quit mid-chord: shutdown() releases synchronously, nothing more is posted
for stepAt = 1, 7 do
  h = harness({ send = true })
  h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0)
  h.advance(0.001)
  while #h.posts < stepAt do h.advance(0.02) end
  local before = #h.posts
  h.wheel.shutdown()
  local downs, ups = {}, {}
  for _, p in ipairs(h.posts) do
    local k, d = p:sub(1, -2), p:sub(-1)
    if d == "+" then downs[k] = (downs[k] or 0) + 1 else ups[k] = (ups[k] or 0) + 1 end
  end
  local balanced = true
  for k, c in pairs(downs) do if ups[k] ~= c then balanced = false end end
  local after = #h.posts
  h.advance(2)
  check("shutdown after event " .. stepAt .. ": synchronous, every key released, nothing more posted",
    balanced and #h.posts == after and not h.wheel.active())
end

-- a failing key-up is never forgotten: it stays held and is retried
local fail = 2
h = harness({ send = true, onPost = function(hh, n)
  local last = hh.posts[#hh.posts]
  if last == "cmd-" and fail > 0 then fail = fail - 1; error("up failed") end
end })
h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0); h.advance(2)
local cmdUps = 0
for _, p in ipairs(h.posts) do if p == "cmd-" then cmdUps = cmdUps + 1 end end
check("failed key-up is retried until it succeeds", cmdUps == 3 and fail == 0)
-- persistent key-up failure: bounded retries, user told, and the launcher stays BLOCKED
local deadKey = true
h = harness({ send = true, onPost = function(hh) if deadKey and hh.posts[#hh.posts] == "alt-" then error("dead") end end })
h.wheel.press(); t = h.tasks[1]
t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0); h.advance(10)
local function count(hh, k) local c = 0 for _, p in ipairs(hh.posts) do if p == k then c = c + 1 end end return c end
local altUps = count(h, "alt-")
check("persistent key-up failure: bounded retries, user told",
  altUps == 2 + G.RELEASE_RETRIES and h.notes[#h.notes]:find("still held", 1, true) ~= nil)
local before, tasksBefore = #h.posts, #h.tasks
h.wheel.press()
check("new F18 while a key is still held: no wheel, no chord, release retried, user told",
  #h.tasks == tasksBefore and #h.posts == before + 1 and h.posts[#h.posts] == "alt-"
  and h.notes[#h.notes]:find("blocked", 1, true) ~= nil)
h.wheel.press(); h.wheel.press()
check("still blocked on repeated F18 (bounded: one attempt per press)", #h.tasks == tasksBefore and count(h, "alt-") == altUps + 3)
deadKey = false
h.wheel.press()
check("F18 after the key-up works: stuck key released, reported, still no wheel yet",
  #h.tasks == tasksBefore and h.notes[#h.notes]:find("released", 1, true) ~= nil)
h.wheel.press()
check("next F18 opens a wheel again", #h.tasks == tasksBefore + 1)
-- shutdown: bounded synchronous retries, no timers left behind
local flaky = 3
h = harness({ send = true, onPost = function(hh) if hh.posts[#hh.posts] == "cmd-" and flaky > 0 then flaky = flaky - 1; error("up failed") end end })
h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0)
while #h.posts < 4 do h.advance(0.02) end
local timersBefore = #h.timers
h.wheel.shutdown()
check("shutdown retries a transient key-up failure synchronously until it succeeds",
  flaky == 0 and count(h, "cmd-") == 4)
check("shutdown scheduled no timers", #h.timers == timersBefore)
local timersAfter = #h.timers
h.advance(5)
check("pending chord/retry timers are no-ops after shutdown", #h.timers == timersAfter and not h.wheel.active())
local dead = true
h = harness({ send = true, onPost = function(hh) if dead and hh.posts[#hh.posts] == "cmd-" then error("dead") end end })
h.wheel.press(); t = h.tasks[1]; t.stream(READY .. "event=choose id=spokenly\n"); t.exit(0)
while #h.posts < 4 do h.advance(0.02) end
h.wheel.shutdown()
check("shutdown with a persistent failure: bounded attempts, reported",
  count(h, "cmd-") == G.RELEASE_RETRIES and h.notes[#h.notes]:find("on reload", 1, true) ~= nil)

print(string.format("%d checks, %d failed", total, fails))
os.exit(fails == 0 and 0 or 1)
