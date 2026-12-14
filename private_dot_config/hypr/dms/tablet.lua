-- Wacom Cintiq Pro 13: keep pen and touch on its own screen instead of
-- stretching them across every monitor.
local OUTPUT = "DP-2"

hl.device({ name = "wacom-cintiq-pro-13-pen", output = OUTPUT })
hl.device({ name = "wacom-cintiq-pro-13-touch-finger", output = OUTPUT })

-- The Cintiq is the main screen: focus starts here, and it comes first in
-- hyprsplit.monitor_priority (dms/binds-user.lua), so it owns workspaces 1-10.
hl.config({ cursor = { default_monitor = OUTPUT } })
