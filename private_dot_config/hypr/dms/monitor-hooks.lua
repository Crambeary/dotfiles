-- Post-processing after the output set changes (dock/undock, DMS display
-- profile switch). Debounced, since one switch fires several events.
--   * hyprsplit: a disabled monitor's workspaces (e.g. 31-40) land on the
--     surviving monitor outside its 1-10 block; pull their windows back in.
--   * waynergy: it only reads output geometry on its own events and ends up at
--     0x0 after an output vanishes, which kills absolute mouse motion.
local hyprsplit = require("hyprsplit")

local pending = false

local function settle()
	pending = false
	hyprsplit.dsp.grab_rogue_windows()()
	hl.exec_cmd("systemctl --user restart waynergy")
end

local function schedule()
	if pending then
		return
	end
	pending = true
	hl.timer(settle, { timeout = 2000, type = "oneshot" })
end

hl.on("monitor.added", schedule)
hl.on("monitor.removed", schedule)

-- Split view: in side-by-side (PBP) mode the U2724D advertises 1280x1440 at
-- 59.9 Hz for our half. DMS profiles can't express this (they match on the set
-- of outputs, which doesn't change), and outputs.lua keeps asking for the full
-- mode, so follow the kernel's preferred mode instead.
-- Hyprland only re-reads a monitor's mode list on reconnect: after toggling
-- split on the monitor, the cable may need replugging.
-- Only crosses between full and split; any other mode picked by hand is kept.
local OUTPUT = "HDMI-A-1"
local SPLIT_WIDTH, SPLIT_HEIGHT = 1280, 1440
local SPLIT_MODE = "1280x1440@59.90"
local FULL_MODE = "2560x1440@120"
local POLL_MS = 3000

local function preferred_mode()
	for card = 0, 3 do
		local file = io.open("/sys/class/drm/card" .. card .. "-" .. OUTPUT .. "/modes")
		if file then
			local first = file:read("*l")
			file:close()
			return first
		end
	end
end

-- The last switch asked for, so a refused mode isn't retried (and the screen
-- re-modeset) on every poll.
local attempted

local function sync_split_view()
	local preferred = preferred_mode()
	local monitor = hl.get_monitor(OUTPUT)
	if not preferred or not monitor then
		attempted = nil
		return
	end

	local split = preferred == SPLIT_WIDTH .. "x" .. SPLIT_HEIGHT
	if split == (monitor.width == SPLIT_WIDTH and monitor.height == SPLIT_HEIGHT) then
		attempted = nil
		return
	end

	local mode = split and SPLIT_MODE or FULL_MODE
	if mode == attempted then
		return
	end
	attempted = mode

	hl.monitor({ output = OUTPUT, mode = mode, position = "0x0", scale = 1 })
	schedule()
end

hl.on("monitor.added", function()
	attempted = nil
end)
hl.timer(sync_split_view, { timeout = POLL_MS, type = "repeat" })
