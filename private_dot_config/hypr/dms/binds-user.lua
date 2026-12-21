-- Your keybinds. dms setup never overwrites this file.
-- Loaded after binds.lua: binding a stock key here replaces it, hl.unbind("SUPER + X") frees it.
-- Saving in the DMS keybind editor rewrites this file and keeps only hl.bind/hl.unbind lines.
-- Anything fancier (locals, loops, timers) belongs in binds-custom.lua.

hl.unbind("CTRL + SHIFT + space")
hl.bind("CTRL + SHIFT + space", hl.dsp.global("com.nousresearch.hermes:A8CF8E0A14CB70FA6C7797D2E4E11160-Ctrl+Shift+Space"), { description = "Hermes shortcut: Ctrl+Shift+Space" })
