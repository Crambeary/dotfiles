# gpui-glass-wheel

Standalone Mac-first GPUI prototype of the Hammerspoon thumb-button radial menu
(`dot_hammerspoon`), using a real `NSGlassEffectView` as the wheel's backdrop.
It is a prototype: nothing here is wired into Hammerspoon, login items or
chezmoi targets (`.chezmoiignore` skips `prototypes/`).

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
  cargo run -- [--live] [--at X,Y] [--backdrop glass|blur|plain] [--timeout SECS]
```

The `RUSTFLAGS` produce harmless "feature declared but not used" warnings. The
`runtime_shaders` GPUI feature is on because the Metal toolchain is not
installed here, and `font-kit` is on because without it GPUI's macOS backend
silently renders no text.

- Default is **dry-run**: clicking an action closes the wheel and prints
  `event=action ... mode=dry-run (no events sent)`; no keyboard events are posted.
- `--live` posts the chord via CGEvent to the session event tap. macOS needs
  Accessibility permission for the host process. Not exercised in verification.
- `--at X,Y` shows it at a global point (otherwise at the cursor); the window is
  clamped to the display under that point.
- `--selftest` drives the window with in-process events and prints `CHECK` lines.
- `cargo test` runs the pure-logic tests.

## Design

- `geometry`: hit testing of the ring and hub, sector angles, easing.
- `actions`: action table and chord planning (modifiers down, key down/up with
  cumulative flags, modifiers up in reverse).
- `placement`: cursor-centred placement clamped to the display. GPUI reports every
  display at origin (0, 0), so true global origins come from `CGDisplayBounds`
  (same space as the cursor and `--at`) and the window origin is made display-relative.
- `guard`: pure decisions for click-away during the opening grace period (recheck, don't
  drop) and for live dispatch (emit only if the app that was frontmost at open still is).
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
- Actions close the window first, then emit the chord after a short delay on a
  background thread; the panel is non-activating so the original app stays
  frontmost.

## Evidence

Verified by running on this machine (macOS 26, Darwin 25.6):

- Click-away during the grace period: activating Finder 20 ms and 100 ms after launch (then
  restoring the previous app) dismissed with `reason=deactivated` at 508 ms and 417 ms
  (`clickaway_*.txt`), i.e. via the recheck, not lost until the timeout. The exact moment
  AppKit reported inactivity relative to the grace period was not logged.
- `.scratch/evidence/selftest.txt` (`--selftest`): the backdrop is an
  `NSGlassEffectView` (KVO subclass, `isKindOfClass` true) hosted in a
  `GPUIPanel`; hover resolves for all four sectors and the hub through the real
  event path; a click on Cancel produced exactly `action:Cancel` and the
  frontmost app pid was unchanged before and after.
- Screenshots (`crop_glass.png`, `crop_blur.png`, `crop_plain.png` in the same
  directory) show glass, HUD-blur and plain variants with icons, labels, hub.
  Evidence directories under `.scratch/` are git-ignored, so they are local.

Not verified:

- **Live chord delivery** (`--live`): never run, so no claim that the chord
  reaches the original app, or on timing.
- **Multi-display placement**: only one display is attached here. The global-origin logic is
  unit-tested with synthetic layouts; real secondary-display placement was not observed.
- **Live dispatch guard**: unit-tested only. Never exercised with `--live`.
- **Native view release**: reasoned from GPUI's source (it retains); `retainCount` printed by
  `--selftest` (3) is indicative, not proof of balance.
- Hover highlight, press flash and the dry-run caption were never captured visually.
- The open animation was not captured as video; only final frames.
- macOS < 26 fallbacks (selected by code, not tested on such a system) and any
  non-macOS build (a stub compiles in principle; not built).
- Multi-display placement beyond unit tests.

## Limitations

- No global F18/thumb-button capture, and no launch integration: this is a
  manual invocation. A follow-on would have Hammerspoon spawn the binary at the
  cursor.
- Outside-click dismissal relies on app deactivation, not a global mouse tap.
- `Accessory` activation policy can flash the Dock briefly on launch.
- Glass tint and style are eyeballed, not matched to the Lua menu's colours.
- Requires the unstable-feature workaround above until Rust 1.100 is installed.

## Open questions

- Should launch integration be a persistent daemon or spawn-per-invocation?
- Keep the dry-run default, or mirror the Lua menu and always emit?
