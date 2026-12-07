-- Run: luajit prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua  (or `nvim -l`)
-- Drives the real launcher (dot_hammerspoon/glass_wheel.lua) through its public entry points,
-- press() and shutdown(), with the Hammerspoon calls faked. Each test plays the wheel binary
-- by feeding the output it prints (`event=ready`, the debug `event=choose`, and with --emit the
-- final `event=result id=<id|none>` line) through the stream and exit callbacks, and checks
-- only what the user would see: menus, notifications, launched processes, SIGTERMs and the
-- key events posted. This exercises the launcher logic only; it is not proof of hs.task,
-- hs.eventtap or GUI behaviour.
-- The fake task exposes ONLY the hs.task methods the launcher may use (start, terminate);
-- calling anything else (kill9, pid, ...) raises.
package.path = "dot_hammerspoon/?.lua;../../dot_hammerspoon/?.lua;" .. package.path
local G = require("glass_wheel")

local fails, total = 0, 0
local function check(name, cond)
  total = total + 1
  if not cond then fails = fails + 1; print("FAIL " .. name) else print("ok   " .. name) end
end

local TASK_METHODS = { start = true, terminate = true }

local function harness(opts)
  opts = opts or {}
  local h = { menus = 0, closes = 0, tasks = {}, timers = {}, now = 0, menu = opts.menuOpen or false,
              path = opts.path == nil and "/bin/wheel" or opts.path, fileOk = opts.fileOk ~= false,
              startOk = opts.startOk ~= false, logs = {},
              attempts = {}, posts = {}, notes = {}, front = { pid = 1, bundle = "app.target" },
              send = opts.send, sendWhy = opts.sendWhy, onPost = opts.onPost }
  local d = {
    settingsPath = function() return h.path end,
    fileOk = function() return h.fileOk end,
    newTask = function(path, args, onExit, onOutput)
      local t = { path = path, args = args, terminated = 0, running = false }
      local api = setmetatable({}, { __index = function(_, k)
        if not TASK_METHODS[k] then error("launcher used hs.task method " .. tostring(k), 2) end
      end })
      rawset(api, "start", function() t.running = h.startOk; return h.startOk and api or nil end)
      rawset(api, "terminate", function() t.terminated = t.terminated + 1; return api end)
      -- the OS / hs.task side, played by the tests
      function t.stream(out) onOutput(t.running and api or nil, out, "") end -- nil task = final chunk
      function t.exit(code, out) t.running = false; onExit(code, out or "", "") end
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
      for _, t in ipairs(h.tasks) do if t.running then h.menuOverLive = true end end
    end,
    log = function(m) h.logs[#h.logs + 1] = m end,
    sendStatus = function() if h.send then return true end return false, h.sendWhy end,
    frontmost = function() return h.front end,
    -- every attempt is recorded; only one that did not raise counts as posted
    post = function(key, down)
      local ev = key .. (down and "+" or "-")
      h.attempts[#h.attempts + 1] = ev
      if h.onPost then h.onPost(h, ev, #h.attempts) end
      h.posts[#h.posts + 1] = ev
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

-- What the binary prints.
local READY = "event=backdrop x\nevent=ready\n"
local function CHOOSE(id) return "event=choose id=" .. id .. "\n" end -- debug line, ignored by the launcher
local function RESULT(id) return "event=result id=" .. id .. "\n" end -- final line with --emit
local DRY_RUN = 'event=action id=Cancel chord="Escape" mode=dry-run (no events sent)\n'
local SIGTERM_EXIT = 15

-- Observations.
local function hasArg(t, a) for _, v in ipairs(t.args) do if v == a then return true end end return false end
local function seq(h) return table.concat(h.posts, " ") end
local function count(list, k) local c = 0 for _, p in ipairs(list) do if p == k then c = c + 1 end end return c end
local function balanced(h) -- every key successfully pressed down was released again
  local net = {}
  for _, p in ipairs(h.posts) do
    local k = p:sub(1, -2)
    net[k] = (net[k] or 0) + (p:sub(-1) == "+" and 1 or -1)
  end
  for _, v in pairs(net) do if v ~= 0 then return false end end
  return true
end
local function opensNewWheel(h) -- the launcher is idle: F18 launches a fresh wheel
  local n = #h.tasks; h.wheel.press(); return #h.tasks == n + 1
end
local function lastNote(h) return h.notes[#h.notes] or "" end

-- The shortcut each wheel action must deliver (README table), as posted key events.
local CHORDS = {
  spokenly = "cmd+ alt+ shift+ d+ d- shift- alt- cmd-",
  quicksend = "return+ return-",
  cancel = "escape+ escape-",
  textsniper = "cmd+ shift+ 2+ 2- shift- cmd-",
}
local SPOKENLY = {}
for e in CHORDS.spokenly:gmatch("%S+") do SPOKENLY[#SPOKENLY + 1] = e end
local SPOKENLY_KEYS_DOWN = select(2, CHORDS.spokenly:gsub("%+", ""))

-- An emitting wheel that the user clicks `id` on: ready, choose, then the final result line
-- in the exit callback's stdout (where hs.task delivers a quick exit's tail).
local function emitting(opts)
  opts = opts or {}; opts.send = true
  local h = harness(opts); h.wheel.press(); return h, h.tasks[1]
end
local function pick(t, id) t.stream(READY .. CHOOSE(id)); t.exit(0, RESULT(id)) end

---------------------------------------------------------------------------------------------
-- Launch and fallback
local h, t, n
h = harness({ path = false }); h.wheel.press()
check("missing setting shows Lua menu", h.menus == 1 and #h.tasks == 0)
h = harness({ fileOk = false }); h.wheel.press()
check("missing binary shows Lua menu", h.menus == 1 and #h.tasks == 0)
h = harness({ startOk = false }); h.wheel.press()
check("start failure shows Lua menu", h.menus == 1)
h = harness({ menuOpen = true }); h.wheel.press()
check("open Lua menu is closed first", h.closes == 1 and #h.tasks == 0 and h.menu == false)

h = harness(); h.wheel.press(); t = h.tasks[1]
check("launch passes a timeout and, with sending off, no --emit", hasArg(t, "--timeout") and not hasArg(t, "--emit"))
t.stream(READY); h.advance(10)
check("ready cancels the timeout", h.menus == 0 and t.terminated == 0)
t.exit(0); h.advance(10)
check("normal exit after ready: no fallback, next F18 opens a new wheel", h.menus == 0 and opensNewWheel(h))
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); t.exit(9); h.advance(10)
check("nonzero exit after ready: no fallback", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]
t.stream("event=re"); t.stream("ady\n"); h.advance(10)
check("split ready marker detected", h.menus == 0 and t.terminated == 0)

local SF = G.STARTUP_FAILURE
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(0); t.stream(READY)   -- final chunk long after the exit callback: still nothing
h.advance(5)
check("exit 0: normal close, never a fallback, even with late/absent ready", h.menus == 0 and opensNewWheel(h))
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(SF)
check("explicit startup failure: fallback at the verified exit", h.menus == 1 and not h.menuOverLive)
t.stream(READY); h.advance(5)
check("late ready chunk after startup failure adds nothing", h.menus == 1)
h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT - 0.5); t.exit(SF)
check("startup failure shortly before the ready timeout still falls back", h.menus == 1)
-- crash of a shown wheel whose ready line is delivered only after the exit callback
h = harness(); h.wheel.press(); t = h.tasks[1]
t.exit(101); h.advance(5); t.stream(READY); h.advance(5)
check("nonzero crash, ready delivered after exit (beyond any grace): no menu", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); t.exit(101)
check("nonzero crash after ready: no menu", h.menus == 0)
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(1)
check("ambiguous exit before ready (not startup failure): no menu", h.menus == 0)
check("next press relaunches after an ambiguous crash", opensNewWheel(h))
h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(-9) -- signal-style code
check("signal exit: no menu", h.menus == 0)

h = harness(); h.wheel.press(); t = h.tasks[1]; h.advance(G.READY_TIMEOUT + 0.1)
check("ready timeout: SIGTERM only, no menu yet", t.terminated == 1 and h.menus == 0)
t.stream(READY)
h.advance(G.RETRY_AFTER * 5)
check("child ignores SIGTERM: asked again, still no menu", t.terminated >= 5 and h.menus == 0)
h.wheel.press()
check("press while waiting re-sends SIGTERM, never launches or shows menu", #h.tasks == 1 and h.menus == 0)
t.exit(SIGTERM_EXIT)  -- delayed exit, long after termination was requested
check("menu appears only after the delayed exit is confirmed", h.menus == 1 and not h.menuOverLive)
n = t.terminated; h.advance(30)
check("no further SIGTERM or menu after exit", t.terminated == n and h.menus == 1)
h.wheel.press()
check("F18 then closes the fallback menu, and the next F18 opens a new wheel",
  h.menu == false and opensNewWheel(h))

h = harness(); h.wheel.press(); t = h.tasks[1]; t.stream(READY); h.wheel.press()
check("second press SIGTERMs a ready wheel, no menu", t.terminated == 1 and h.menus == 0)
h.advance(G.RETRY_AFTER * 3)
check("wedged closing wheel: retried SIGTERM, still no menu, no new wheel", t.terminated >= 3 and h.menus == 0 and #h.tasks == 1)
h.wheel.press()
check("press on wedged closing wheel launches nothing", #h.tasks == 1 and h.menus == 0)
t.exit(SIGTERM_EXIT)
check("deliberate close finally exits: no fallback", h.menus == 0)
check("then a new wheel may launch", opensNewWheel(h))

h = harness(); h.wheel.press(); t = h.tasks[1]; h.wheel.press()
t.exit(SIGTERM_EXIT); h.advance(10)
check("press during launch closes it, no fallback", t.terminated == 1 and h.menus == 0 and #h.tasks == 1)

h = harness(); h.wheel.press(); local old = h.tasks[1]; old.stream(READY); h.wheel.press()
old.exit(SIGTERM_EXIT)
h.wheel.press(); local new = h.tasks[2]; new.stream(READY)
old.exit(SIGTERM_EXIT); old.stream("event=ready\n")   -- stale delivery after the new wheel exists
h.advance(10)
check("stale callbacks/timers do not touch the new wheel", h.menus == 0 and new.terminated == 0)
h.wheel.press()
check("the new wheel is still the one F18 closes", new.terminated == 1 and #h.tasks == 2)

h = harness(); h.wheel.press(); t = h.tasks[1]; t.exit(SF); h.advance(0.5)
h.wheel.press()
check("press with fallback menu open closes it, no new wheel", h.closes == 1 and #h.tasks == 1)

---------------------------------------------------------------------------------------------
-- F18 event tap decision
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

---------------------------------------------------------------------------------------------
-- Shortcut delivery
for id, want in pairs(CHORDS) do
  h, t = emitting()
  check(id .. ": launched with --emit and timeout", hasArg(t, "--timeout") and hasArg(t, "--emit"))
  t.stream(READY .. CHOOSE(id))
  check(id .. ": nothing sent while the wheel is still open", #h.posts == 0)
  t.exit(0, RESULT(id)); h.advance(2)
  check(id .. ": exact chord, once", seq(h) == want)
  check(id .. ": no notification, next F18 opens a new wheel", #h.notes == 0 and opensNewWheel(h))
end
-- preview (send off): no --emit; even a result line in the output is never acted on
h = harness(); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. DRY_RUN); t.exit(0, RESULT("cancel")); h.advance(2)
check("send disabled: no --emit, nothing sent, silent", not hasArg(t, "--emit") and #h.posts == 0 and #h.notes == 0)
-- permission missing: preview with a reason
h = harness({ sendWhy = "Accessibility permission missing" }); h.wheel.press(); t = h.tasks[1]
t.stream(READY .. DRY_RUN); t.exit(0, RESULT("cancel")); h.advance(2)
check("no permission: preview only, reason shown, nothing sent",
  not hasArg(t, "--emit") and #h.posts == 0 and #h.notes == 1 and h.notes[1]:find("Accessibility", 1, true))
-- no target app
h = harness({ send = true }); h.front = nil; h.wheel.press(); t = h.tasks[1]
t.stream(READY .. DRY_RUN); t.exit(0, RESULT("cancel")); h.advance(2)
check("no front app at open: preview only, nothing sent", not hasArg(t, "--emit") and #h.posts == 0 and #h.notes == 1)

-- malformed or non-whitelisted final lines are never delivered, and the user is told
local function finalOutput(out, code)
  local h2, t2 = emitting(); t2.stream(READY); t2.exit(code or 0, out); h2.advance(G.COMPLETE_WAIT + 1)
  return h2
end
local bads = { "event=result id=Cancel\n", "event=result id=cancel \n", "event=result id=enter\n",
  "event=result id=\n", "event=result\n", "event=resultid=cancel\n", "event=result id=cancel extra\n",
  "event=result id=cancel;d\n", " event=result id=cancel\n" }
for _, b in ipairs(bads) do
  local h2 = finalOutput(b)
  check("malformed " .. b:gsub("\n", "\\n") .. ": nothing sent, user told", #h2.posts == 0 and #h2.notes == 1)
end
h = finalOutput("event=result id=cancel") -- no newline: incomplete
check("unterminated result line is not honoured", #h.posts == 0)
h, t = emitting(); t.stream(READY .. "event=result id=can"); t.stream("cel\n"); t.exit(0); h.advance(2)
check("result line split across stream chunks is reassembled", seq(h) == CHORDS.cancel)
h = finalOutput(string.rep("x", 600))
check("oversize unterminated output rejects", #h.posts == 0)
h = finalOutput(RESULT("cancel") .. string.rep("y", 600))
check("oversize junk after a good result rejects", #h.posts == 0)
h = finalOutput(RESULT("cancel"), 101)
check("nonzero exit with a result: nothing sent", #h.posts == 0)
h = finalOutput(RESULT("cancel"), SF)
check("startup failure with a result: nothing sent, fallback only", #h.posts == 0 and h.menus == 1)

-- close / dismissal / cancellation sends nothing
h, t = emitting(); t.stream(READY); t.exit(0, RESULT("none")); h.advance(2)
check("dismissal (result none): nothing sent, silent, next F18 opens a new wheel",
  #h.posts == 0 and #h.notes == 0 and opensNewWheel(h))
h, t = emitting(); t.stream(READY .. CHOOSE("cancel")); h.wheel.press()
t.exit(SIGTERM_EXIT, RESULT("cancel")); h.advance(2)
check("F18 closes the wheel after a choice: choice dropped", #h.posts == 0)
h, t = emitting(); h.advance(G.READY_TIMEOUT + 0.5)
t.stream(CHOOSE("cancel")); t.exit(0, RESULT("cancel")); h.advance(2)
check("instance that timed out into the fallback never sends", #h.posts == 0 and h.menus == 1)

-- completeness: the single final result line, whichever callback carries it
h, t = emitting(); t.stream(READY .. CHOOSE("cancel")); t.exit(0); h.advance(0.5)
check("exit first: nothing sent while the result line is missing", #h.posts == 0)
h.wheel.press()
check("F18 while the result is outstanding opens nothing", #h.tasks == 1)
t.stream(RESULT("cancel")); h.advance(2)
check("late final stream chunk (500 ms after exit) is delivered once", seq(h) == CHORDS.cancel)
h, t = emitting(); t.stream(READY); t.exit(0, RESULT("quicksend")); h.advance(2)
check("result inside the exit callback's stdout is delivered", seq(h) == CHORDS.quicksend)
-- a line split across the two sources, in BOTH callback orders
h, t = emitting(); t.stream(READY .. "event=result id="); t.exit(0, "cancel\n"); h.advance(2)
check("split: prefix in stream, suffix in exit stdout", seq(h) == CHORDS.cancel)
h, t = emitting(); t.stream(READY); t.exit(0, "event=result id="); h.advance(0.3); t.stream("cancel\n"); h.advance(2)
check("split: prefix in exit stdout, suffix arrives later in stream", seq(h) == CHORDS.cancel)
h, t = emitting(); t.stream(READY); t.exit(0, "cancel\n"); h.advance(0.3); t.stream("event=result id="); h.advance(2)
check("split in reverse order, suffix in exit stdout, prefix streamed late", seq(h) == CHORDS.cancel)
h, t = emitting(); t.stream(READY .. "event=result id=can"); h.advance(0.3); t.exit(0, "c"); t.stream("el\n"); h.advance(2)
check("split three ways (stream, exit stdout, late stream) decodes once", seq(h) == CHORDS.cancel)
h, t = emitting(); t.stream(READY .. RESULT("cancel")); t.exit(0, RESULT("cancel")); h.advance(2)
check("two result lines (one per source): rejected, user told", #h.posts == 0 and #h.notes == 1)
h, t = emitting(); t.stream(READY .. RESULT("cancel") .. RESULT("spokenly")); t.exit(0); h.advance(2)
check("conflicting result lines: rejected, user told", #h.posts == 0 and #h.notes == 1)
h, t = emitting(); t.stream(READY .. RESULT("cancel")); t.exit(0, "event=log\n"); h.advance(2)
check("result followed by other output is not the final line: nothing sent", #h.posts == 0)
h, t = emitting(); t.stream(READY .. "event=result id=cancel"); t.exit(0); h.advance(G.COMPLETE_WAIT + 0.5)
check("unterminated result: nothing sent, user told", #h.posts == 0 and #h.notes == 1)
t.stream("\n"); h.advance(2)
check("completion after the deadline does not resurrect it", #h.posts == 0 and #h.notes == 1)
check("after the deadline F18 opens a new wheel", opensNewWheel(h))
h, t = emitting(); t.stream(READY .. RESULT("cancel")); h.advance(2)
check("result without a verified exit: nothing sent", #h.posts == 0)
h, t = emitting(); t.stream(READY .. RESULT("cancel")); t.exit(SIGTERM_EXIT); h.advance(2)
check("result but killed by signal: nothing sent", #h.posts == 0)

-- F18 presses during settle/dispatch are ignored; afterwards a new wheel opens
h, t = emitting(); t.stream(READY .. CHOOSE("spokenly")); t.exit(0)
h.wheel.press(); h.wheel.press()
check("F18 during settle opens nothing", #h.tasks == 1)
t.stream(RESULT("spokenly")); h.advance(0.05)
h.wheel.press()
check("F18 mid-chord opens nothing", #h.tasks == 1 and #h.posts > 0 and #h.posts < #SPOKENLY)
h.advance(2)
check("chord completed", seq(h) == CHORDS.spokenly)
check("F18 after the chord opens a new wheel", opensNewWheel(h))

-- target validation
h, t = emitting(); t.stream(READY .. CHOOSE("cancel")); h.front = { pid = 2, bundle = "app.other" }
t.exit(0, RESULT("cancel")); h.advance(2)
check("focus changed before dispatch: nothing sent, user told", #h.posts == 0 and #h.notes == 1)
h, t = emitting(); t.stream(READY .. CHOOSE("cancel")); h.front = { pid = 1, bundle = "app.other" }
t.exit(0, RESULT("cancel")); h.advance(2)
check("same pid, different bundle: rejected", #h.posts == 0 and #h.notes == 1)
h, t = emitting(); t.stream(READY .. CHOOSE("cancel")); h.front = nil; t.exit(0, RESULT("cancel")); h.advance(2)
check("no front app at dispatch: rejected", #h.posts == 0 and #h.notes == 1)
-- focus changes DURING a chord, after every event but the last: stops, releases what is held
for stepAt = 1, #SPOKENLY - 1 do
  h, t = emitting({ onPost = function(hh, _, k) if k == stepAt then hh.front = { pid = 9, bundle = "app.other" } end end })
  pick(t, "spokenly"); h.advance(2)
  local prefix, onlyUps = true, true
  for i = 1, stepAt do if h.posts[i] ~= SPOKENLY[i] then prefix = false end end
  for i = stepAt + 1, #h.posts do if h.posts[i]:sub(-1) ~= "-" then onlyUps = false end end
  check("focus change after event " .. stepAt .. ": stops, then only releases held keys",
    prefix and onlyUps and balanced(h) and #h.notes == 1)
  check("focus change after event " .. stepAt .. ": next F18 opens a new wheel", opensNewWheel(h))
end
h, t = emitting({ onPost = function(_, _, k) if k == 3 then error("tap died") end end })
pick(t, "spokenly"); h.advance(2)
check("post error mid-chord: aborts, releases held keys, informs",
  #h.notes == 1 and h.posts[#h.posts] == "cmd-" and count(h.posts, "d+") == 0
  and count(h.posts, "alt-") == 1 and count(h.posts, "cmd-") == 1)
check("post error mid-chord: next F18 opens a new wheel", opensNewWheel(h))

-- the target includes the focused window and element, not just the app
local A = { pid = 1, bundle = "app.target", win = 10, focus = "fieldA" }
h = harness({ send = true }); h.front = A; h.wheel.press(); t = h.tasks[1]; t.stream(READY .. CHOOSE("quicksend"))
h.front = { pid = 1, bundle = "app.target", win = 11, focus = "fieldA" }; t.exit(0, RESULT("quicksend")); h.advance(2)
check("same app, different window: nothing sent, told", #h.posts == 0 and #h.notes == 1)
h = harness({ send = true }); h.front = A; h.wheel.press(); t = h.tasks[1]; t.stream(READY .. CHOOSE("quicksend"))
h.front = { pid = 1, bundle = "app.target", win = 10, focus = "fieldB" }; t.exit(0, RESULT("quicksend")); h.advance(2)
check("same window, different focused element: nothing sent", #h.posts == 0 and #h.notes == 1)
h = harness({ send = true }); h.front = A; h.wheel.press(); pick(h.tasks[1], "quicksend"); h.advance(2)
check("same app+window+element: delivered", seq(h) == CHORDS.quicksend)
h = harness({ send = true, onPost = function(hh, _, k) if k == 2 then hh.front = { pid = 1, bundle = "app.target", win = 99 } end end })
h.front = { pid = 1, bundle = "app.target", win = 10 }; h.wheel.press(); pick(h.tasks[1], "spokenly"); h.advance(2)
check("window changes mid-chord: stops and releases", #h.notes == 1 and balanced(h) and count(h.posts, "d+") == 0)

-- Hammerspoon reload/quit mid-chord: shutdown() releases synchronously, nothing more is posted
for stepAt = 1, #SPOKENLY - 1 do
  h, t = emitting(); pick(t, "spokenly")
  while #h.posts < stepAt do h.advance(G.GAP) end
  h.wheel.shutdown()
  local after = #h.posts
  h.advance(2)
  check("shutdown after event " .. stepAt .. ": synchronous, every key released, nothing more posted",
    balanced(h) and #h.posts == after)
end

-- a failing key-up is never forgotten: it stays held and is retried
local failures = 2
h, t = emitting({ onPost = function(_, ev)
  if ev == "cmd-" and failures > 0 then failures = failures - 1; error("up failed") end
end })
pick(t, "spokenly"); h.advance(2)
check("failed key-up is retried until it succeeds", count(h.attempts, "cmd-") == 3 and failures == 0 and balanced(h))
-- persistent key-up failure: bounded retries, user told, and the launcher stays BLOCKED
local deadKey = true
h, t = emitting({ onPost = function(_, ev) if deadKey and ev == "alt-" then error("dead") end end })
pick(t, "spokenly"); h.advance(10)
local altUps = count(h.attempts, "alt-")
-- the chord's own key-up, one immediate release attempt, then RELEASE_RETRIES timed retries
check("persistent key-up failure: bounded retries, user told",
  altUps == 2 + G.RELEASE_RETRIES and lastNote(h):find("still held", 1, true) ~= nil)
local before, tasksBefore = #h.attempts, #h.tasks
h.wheel.press()
check("new F18 while a key is still held: no wheel, no chord, release retried, user told",
  #h.tasks == tasksBefore and #h.attempts == before + 1 and h.attempts[#h.attempts] == "alt-"
  and lastNote(h):find("blocked", 1, true) ~= nil)
h.wheel.press(); h.wheel.press()
check("still blocked on repeated F18 (bounded: one attempt per press)", #h.tasks == tasksBefore and count(h.attempts, "alt-") == altUps + 3)
deadKey = false
h.wheel.press()
check("F18 after the key-up works: stuck key released, reported, still no wheel yet",
  #h.tasks == tasksBefore and lastNote(h):find("released", 1, true) ~= nil and balanced(h))
check("next F18 opens a wheel again", opensNewWheel(h))
-- shutdown: bounded synchronous retries, no timers left behind
local transientFailures = 3
h, t = emitting({ onPost = function(_, ev)
  if ev == "cmd-" and transientFailures > 0 then transientFailures = transientFailures - 1; error("up failed") end
end })
pick(t, "spokenly")
while #h.posts < SPOKENLY_KEYS_DOWN do h.advance(G.GAP) end
local timersBefore = #h.timers
h.wheel.shutdown()
check("shutdown retries a transient key-up failure synchronously until it succeeds",
  transientFailures == 0 and count(h.attempts, "cmd-") == 3 + 1 and balanced(h))
check("shutdown scheduled no timers", #h.timers == timersBefore)
local postsAfter = #h.posts
h.advance(5)
check("pending chord/retry timers post nothing after shutdown", #h.posts == postsAfter)
local dead = true
h, t = emitting({ onPost = function(_, ev) if dead and ev == "cmd-" then error("dead") end end })
pick(t, "spokenly")
while #h.posts < SPOKENLY_KEYS_DOWN do h.advance(G.GAP) end
h.wheel.shutdown()
check("shutdown with a persistent failure: bounded attempts, reported",
  count(h.attempts, "cmd-") == G.RELEASE_RETRIES and lastNote(h):find("on reload", 1, true) ~= nil)

print(string.format("%d checks, %d failed", total, fails))
os.exit(fails == 0 and 0 or 1)
