# gpui-glass-wheel

Standalone Mac-first GPUI prototype of the Hammerspoon thumb-button radial menu
(`dot_hammerspoon`), using a real `NSGlassEffectView` as the wheel's backdrop.
It is a prototype: `prototypes/` is not deployed by chezmoi (`.chezmoiignore`) and
nothing is a login item. The only integration is the opt-in F18 launcher below.

Four actions, one per quadrant:

| Quadrant | Action | Chord |
| --- | --- | --- |
| top-left | Spokenly | Cmd-Option-Shift-D |
| top-right | Quick send | Return |
| bottom-left | Cancel | Escape |
| bottom-right | TextSniper | Cmd-Shift-2 |

The hub shows a close "×". Escape, clicking the hub, clicking outside the disc
(inside its window), or the app being deactivated dismisses the wheel.

## Run it

Needs macOS 26+ for glass (older macOS falls back, see below) and a Rust
toolchain. Zed's GPUI at the pinned rev wants Rust 1.100; the installed 1.98
builds it only with the workaround below. Installing 1.100
(`rustup toolchain install 1.100.0`) was **not** done and would make the two
env vars unnecessary.

```sh
cd prototypes/gpui-glass-wheel
RUSTC_BOOTSTRAP=1 RUSTFLAGS="-Zcrate-attr=feature(trim_prefix_suffix,drop_guard)" \
  cargo run -- [--at X,Y] [--backdrop glass|blur|plain] [--timeout SECS]
```

The `RUSTFLAGS` produce harmless "feature declared but not used" warnings. The
`runtime_shaders` GPUI feature is on because the Metal toolchain is not
installed here, and `font-kit` is on because without it GPUI's macOS backend
silently renders no text.

- Default is **dry-run**: clicking an action closes the wheel and prints
  `event=action ... mode=dry-run (no events sent)`; no keyboard events are posted.
- `--emit` (used by the Hammerspoon launcher when `glassWheel.send` is on): clicking an action
  logs `event=choose id=<id>`, flashes, then prints a final `event=result id=<id>` before
  exiting 0. A normal dismissal without a choice reports `id=none`. **The binary never
  sends keys**. The launcher uses the final result to deliver the chord. `--live` stays
  rejected. See "Shortcut delivery".
- `--at X,Y` shows it at a global point (otherwise at the cursor); the window is
  clamped to the display under that point.
- `--selftest` drives the window with in-process events and prints `CHECK` lines.
- `cargo test` runs the pure-logic tests.

## F18 launcher (Hammerspoon, opt-in, local only)

`dot_hammerspoon/glass_wheel.lua` (used by `init.lua`'s F18 tap) launches
`glass-wheel --timeout 15` only when a local setting names a binary. Rules, each owned by
its own launch so stale callbacks cannot touch a newer wheel:

- An open Lua menu is closed first; with no setting, a missing file or a failed start, F18
  shows the Lua menu.
- The wheel prints `event=ready` once its window exists. Exit status is the only lifecycle
  signal that is reliable whatever order the exit callback and stream chunks arrive in:
  `0` = window shown and closed (no fallback); `70` = explicit pre-window startup failure
  (no displays, `open_window` failed): the Lua menu opens at the verified exit; any other code
  or signal (panic, crash) is ambiguous: logged only, **no menu**, so a crashed shown wheel
  whose ready line arrives after the exit callback never opens an actionable menu. Unsupported
  edge: a crash before the window exists shows nothing; the next F18 press relaunches.
- No ready line within 3 s: SIGTERM, then the Lua menu once the exit callback confirms.
- Termination is only SIGTERM through the owned `hs.task` (no pid-based kill: PID reuse makes
  that unsafe). SIGTERM is re-sent every 2 s and on each F18 press. **Limitation:** a child
  that ignores SIGTERM keeps the launch slot; no fallback and no new wheel appear until it
  exits.
- A second press closes the wheel; presses while it is closing are ignored. Key-repeat is
  ignored. F18 down/up stay swallowed. Exit after ready is a normal close.

Dry-run only: the hub shows PREVIEW and actions print `mode=dry-run`. Tests drive the real
launcher through `press()`/`shutdown()` with fake tasks and a manual clock, feeding the binary's
output (including the final `event=result` line) and checking menus, notifications, SIGTERMs and
posted key events: `luajit prototypes/gpui-glass-wheel/lua-tests/glass_wheel_test.lua`. They do
not exercise the real `hs.task`, `hs.eventtap` or the GUI.

```sh
cargo build   # binary: <CARGO_TARGET_DIR>/debug/glass-wheel
hs -c 'hs.settings.set("glassWheel.path", "/abs/path/to/glass-wheel")'   # enable
hs -c 'hs.settings.set("glassWheel.path", nil)'                          # disable
```

The path lives in Hammerspoon's preferences, never in a committed file. Remote
(Deskflow/Hyprland) F18 is unaffected: the tap only sees F18 while the cursor is on the Mac.

## Trackpad trigger

A light four-finger tap toggles the same wheel. The Hammerspoon event tap passes
input through and rejects a hold, swipe, pinch, click, recent typing and ambiguous
multi-trackpad releases. Its recognizer handles the observed macOS sequence in
which fingers lift and the final gesture frame contains no touch records. The
gesture depends on the events macOS supplies to Hammerspoon and has not been
verified across applications, trackpads or macOS versions. The user confirmed a
physical four-finger tap opened the wheel on this Mac; dismissal and swipe
rejection have not been physically verified. It does not affect F18.
Run the recognizer checks from the repository root with
`luajit prototypes/gpui-glass-wheel/lua-tests/trackpad_wheel_test.lua`.

## Design

- `geometry`: hit testing of the ring and hub, sector angles, easing.
- `actions`: the four actions' labels and their wire ids on the launcher protocol. Its test
  checks every wire id against the launcher's whitelist (`M.ACTIONS` in
  `dot_hammerspoon/glass_wheel.lua`), where the chords themselves are defined.
- `placement`: cursor-centred placement clamped to the display. GPUI reports every
  display at origin (0, 0), so true global origins come from `CGDisplayBounds`
  (same space as the cursor and `--at`) and the window origin is made display-relative.
- `guard`: pure decisions for click-away during the opening grace period (dismissal is
  scheduled for when it ends and cannot be cancelled by re-activation) and for when an
  action is accepted (not while a dismissal is pending).
- `platform/macos.rs`: ObjC bridge. `NSGlassEffectView` is looked up at runtime
  so the binary still loads before macOS 26. Fallback chain: glass, then
  `NSVisualEffectView` HUD blur, then a translucent GPUI disc.
- `ui.rs`: GPUI view. The native view is hosted with GPUI's `NativeView` inside a
  `PopUp` (non-activating panel) window, composited beneath GPUI content; GPUI
  paints the sectors, icons, labels and hub on top. An `occlude()` overlay sits
  above the native view so mouse events reach GPUI rather than the glass.
- Native views ignore GPUI opacity and transforms, so the open animation fades
  the window's `alphaValue` and resizes the glass view and its corner radius.
- `NativeView::new` retains the view, so the creation reference is released right after
  the call, on success and on failure.
- Without `--emit` an action is only reported and flashed (`event=action ... mode=dry-run`,
  hub labelled PREVIEW); with `--emit` it prints the `choose` line and the PREVIEW label is
  hidden. The panel is non-activating, so the original app stays frontmost.
- `ActionId::wire` gives the protocol ids. Nothing in this crate plans or posts key events;
  the launcher does.

## Shortcut delivery

Opt-in and separate from the wheel itself: `hs -c 'hs.settings.set("glassWheel.send", true)'`
(`nil` returns to the labelled PREVIEW). Rules, implemented in `dot_hammerspoon/glass_wheel.lua`:

- The target captured when F18 opens is the frontmost app's pid + bundle id **plus its focused
  window id and focused UI element** (`hs.axuielement`, compared by identity; either is nil if
  the API cannot report it). Any change cancels, including a different window/field of the
  same app. This is only as reliable as the app's accessibility tree: an app that exposes no
  focused element or window is checked at app level only. The wheel is nonactivating, so it
  stays frontmost, and with `--emit` it stays up only ~150 ms after a click (700 ms in preview)
  to keep that window short.
- Output completeness is explicit: with `--emit` the binary's last stdout line is
  `event=result id=<wire id|none>`, printed before quit (never after SIGTERM/crash); the earlier
  `event=choose` line is only logged. Measured with the real `hs.task`: on a quick exit the tail
  of the output arrives inside the exit callback's stdout and/or a final stream chunk
  (`task=nil`) after the exit callback, in either order, and chunks can split a line. The
  launcher keeps three ordered strings (stream before exit `S`, stream after exit `P`, exit
  stdout `X`, each capped at 4096 bytes) and accepts `S..P..X` or `S..X..P` only if it ends in a
  newline, contains exactly one literal occurrence of `event=result` anywhere in the
  joined output, and ends with a well-formed result line with id `none` or a whitelisted
  action. More than one occurrence in `S..P..X` rejects the output even if the reverse
  join is valid. If both joins are valid, their ids must agree. If no valid result arrives
  within 1 s of a clean exit, the launcher alerts the user and sends nothing. The reverse
  join can accept when stray lines follow the result across sources (the last-line contract
  is trusted).
- Reload/quit mid-chord: `hs.shutdownCallback` calls `wheel.shutdown()`, which stops all timers'
  effects and synchronously releases every held key (reverse order), retrying up to 5 times with
  no timers, and notifies on persistent failure. A key leaves the held list only after its
  key-up posts. While any key is still held, F18 opens no wheel and sends no chord: each press
  makes one release attempt and reports "released, press F18 again" or "blocked". Background
  retries are bounded (5, 20 ms apart). A crash or `kill -9` of Hammerspoon cannot be covered.
- The chord is posted by Hammerspoon after the wheel has exited 0, **re-verifying the target
  before every key event**. If focus moved, the chord stops, every key still held is
  released, and an alert says so. Nothing is posted if the target changed before step 1.
- A valid final result with a whitelisted action id is required to send a chord.
  `id=none`, an F18 cancellation, fallback, and a non-zero exit send nothing.
- Sending needs Accessibility permission and a known front app; otherwise the wheel is a
  PREVIEW and an alert says why. F18 presses are ignored while a choice settles/dispatches.
- Posting is global (`hs.eventtap.event:post()`), not `post(app)`: a process-targeted event
  bypasses other processes' global event taps and hotkeys, so it can never trigger Spokenly's
  or TextSniper's hotkeys. The per-step target check is what bounds the risk.
  Residual risk: focus can still move within one 20 ms gap between a check and its post.

Controlled test app: `qa/keyrecorder.swift` (build with `swiftc -O`) records every key event
and activation change it receives; a second instance is the decoy.

## Why `--live` is still rejected

An earlier version posted the chord from the binary on a background thread and checked the
frontmost app once, so a mid-chord focus change could leak later events or leave a modifier
held. Delivery now lives in the launcher with the per-step check above, and the binary stays
unable to send input.

## Evidence

Verified by running on this machine (macOS 26, Darwin 25.6):

- Startup: in 4 plain launches and the selftest the only activation signal was
  `active=true` at 12-50 ms, so ordinary nonactivating startup reports no inactive event
  that a pending dismissal could misfire on.
- Click-away during the grace period: with Finder activated about 20 ms after launch (then
  the previous app restored) the log shows `active=false at_ms=34` followed by
  `dismiss reason=deactivated after_ms=428`, i.e. a pending dismissal executed when the
  grace ended (`clickaway_0.02.txt`). A 100 ms attempt landed after the grace period
  (inactive at 1578 ms) and so tests only the ordinary path, not the grace path.
- `.scratch/evidence/selftest.txt` (`--selftest`): the backdrop is an
  `NSGlassEffectView` (KVO subclass, `isKindOfClass` true) hosted in a
  `GPUIPanel`; hover resolves for all four sectors and the hub through the real
  event path; a click on Cancel produced exactly `action:Cancel` and the
  frontmost app pid was unchanged before and after.
- Screenshots (`crop_glass.png`, `crop_blur.png`, `crop_plain.png` in the same
  directory) show glass, HUD-blur and plain variants with icons, labels, hub.
  Evidence directories under `.scratch/` are git-ignored, so they are local.

Not verified:

- **Real Spokenly / TextSniper behaviour, physical thumb button and mouse**: the chords were
  verified at the posting layer only (a Hammerspoon tap swallowed the hotkey keys so no real
  app reacted); the exact modifier/key sequence was observed, not the apps' response.
- **Re-activation during a pending dismissal**: the unconditional dismissal and the action
  block are implemented, and their decisions are unit-tested, but I could not make the
  nonactivating panel become active again during the grace window, so that exact
  sequence was not observed at runtime. One plain launch also showed an unexplained
  `active=false` at 839 ms (a focus change on the machine, cause not established).
- **Multi-display placement**: only one display is attached here. The global-origin logic is
  unit-tested with synthetic layouts; real secondary-display placement was not observed.
- **Native view release**: reasoned from GPUI's source (it retains); `retainCount` printed by
  `--selftest` (3) is indicative, not proof of balance.
- Hover highlight, press flash and the dry-run caption were never captured visually.
- The open animation was not captured as video; only final frames.
- macOS < 26 fallbacks (selected by code, not tested on such a system) and any
  non-macOS build (a stub compiles in principle; not built).
- Multi-display placement beyond unit tests.

## Limitations

- F18 launch is spawn-per-press (no daemon); the debug binary starts in well under a second
  but was not tuned. Real thumb-button hardware was not exercised, only a synthetic F18.
- Outside-click dismissal relies on app deactivation, not a global mouse tap.
- `Accessory` activation policy can flash the Dock briefly on launch.
- Glass tint and style are eyeballed, not matched to the Lua menu's colours.
- Requires the unstable-feature workaround above until Rust 1.100 is installed.

## Open questions

- Should launch integration be a persistent daemon or spawn-per-invocation?
- Should the per-step check become a stricter single-post chord (all events with flags in one tick) to
  close the residual 20 ms gap, at the cost of apps that need spaced modifier events?
