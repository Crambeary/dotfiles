use gpui_glass_wheel::actions::ActionId;
use gpui_glass_wheel::geometry::{label_center, OUTER_RADIUS, WINDOW_SIZE};
use gpui_glass_wheel::placement::{global_rects, place, Rect};
use gpui_glass_wheel::platform::{self, Backdrop, MouseKind};
use gpui_glass_wheel::ui::{Config, Native, WheelView};
use gpui::{
    AppContext as _, TaskExt as _, px, size, ActivationPolicy, App, AsyncApp, Bounds, NativeView, WindowBackgroundAppearance,
    WindowBounds, WindowHandle, WindowKind, WindowOptions,
};
use std::time::Duration;

const HELP: &str = "\
glass-wheel: GPUI prototype of the thumb-button radial action wheel (macOS)

USAGE: glass-wheel [OPTIONS]

  --backdrop KIND     glass (default) | blur | plain
  --at X,Y            show at this global point instead of the cursor
  --timeout SECS      auto-dismiss (default 15, 0 = never)
  --emit              print a final `event=result id=<id|none>` for the launcher (default: dry-run)
  --selftest          drive the wheel with in-process events and print CHECK lines
  -h, --help
";

struct StderrLog;
impl log::Log for StderrLog {
    fn enabled(&self, m: &log::Metadata) -> bool {
        m.level() <= log::Level::Error
    }
    fn log(&self, r: &log::Record) {
        eprintln!("log {} {}: {}", r.level(), r.target(), r.args());
    }
    fn flush(&self) {}
}

/// Exit-code contract with the Hammerspoon launcher (dot_hammerspoon/glass_wheel.lua):
///  * 0  : the window was shown and then closed.
///  * 70 : explicit pre-window startup failure (no displays, open_window failed). Only this
///         code makes the launcher open its fallback menu.
///  * 2  : bad arguments (a usage bug, not a startup failure).
///  * anything else (panic 101, signals, ...): ambiguous crash; the launcher opens nothing.
const EXIT_STARTUP_FAILURE: i32 = 70;
const EXIT_BAD_ARGUMENTS: i32 = 2;
const DEFAULT_TIMEOUT_SECONDS: u64 = 15;
const FALLBACK_CURSOR_POSITION: (f32, f32) = (400.0, 300.0);
const SELFTEST_INITIAL_DELAY_MS: u64 = 700;
const SELFTEST_HOVER_DELAY_MS: u64 = 120;
const SELFTEST_BEFORE_CLICK_DELAY_MS: u64 = 80;
const SELFTEST_AFTER_CLICK_DELAY_MS: u64 = 150;

fn fail(msg: &str) -> ! {
    eprintln!("{msg}");
    std::process::exit(EXIT_BAD_ARGUMENTS);
}

fn main() {
    let _ = log::set_logger(&StderrLog).map(|()| log::set_max_level(log::LevelFilter::Error));
    let mut cfg = Config { timeout: Some(Duration::from_secs(DEFAULT_TIMEOUT_SECONDS)), backdrop: Backdrop::Glass, emit: false };
    let mut at: Option<(f32, f32)> = None;
    let mut selftest = false;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--live" => {
                eprintln!("--live was removed: this binary never sends key events; use --emit and let the launcher deliver (see README)\n{HELP}");
                std::process::exit(EXIT_BAD_ARGUMENTS);
            }
            "--selftest" => selftest = true,
            "--emit" => cfg.emit = true,
            "--backdrop" => {
                cfg.backdrop = match args.next().as_deref() {
                    Some("glass") => Backdrop::Glass,
                    Some("blur") => Backdrop::Blur,
                    Some("plain") => Backdrop::Plain,
                    other => fail(&format!("bad --backdrop {other:?}\n{HELP}")),
                }
            }
            "--at" => {
                let v = args.next().unwrap_or_default();
                let mut it = v.split(',').filter_map(|s| s.trim().parse::<f32>().ok());
                match (it.next(), it.next()) {
                    (Some(x), Some(y)) => at = Some((x, y)),
                    _ => fail(&format!("--at wants X,Y\n{HELP}")),
                }
            }
            "--timeout" => {
                let s: u64 = args.next().and_then(|s| s.parse().ok()).unwrap_or(DEFAULT_TIMEOUT_SECONDS);
                cfg.timeout = (s > 0).then(|| Duration::from_secs(s));
            }
            "-h" | "--help" => return print!("{HELP}"),
            other => fail(&format!("unknown option {other}\n{HELP}")),
        }
    }

    let before_front = platform::frontmost_pid();
    gpui_platform::application().run(move |cx: &mut App| {
        // An overlay, not an app: no Dock icon, no menu bar.
        cx.set_activation_policy(ActivationPolicy::Accessory);

        let cursor = at.or_else(platform::cursor_location).unwrap_or(FALLBACK_CURSOR_POSITION);
        let displays: Vec<_> = cx.displays();
        // GPUI reports every display at origin (0, 0); take the real global origins from
        // CoreGraphics, the same space as the cursor and `--at`.
        let sizes: Vec<(u64, (f32, f32))> = displays
            .iter()
            .map(|d| {
                let b = d.bounds();
                (u64::from(d.id()), (f32::from(b.size.width), f32::from(b.size.height)))
            })
            .collect();
        let rects: Vec<Rect> = global_rects(&sizes, platform::display_global_bounds);
        for (i, r) in rects.iter().enumerate() {
            println!("event=display index={i} id={} global={:.0},{:.0} {:.0}x{:.0}", sizes[i].0, r.x, r.y, r.w, r.h);
        }
        let Some((idx, (ox, oy))) = place(cursor, &rects, WINDOW_SIZE) else {
            eprintln!("no displays");
            std::process::exit(EXIT_STARTUP_FAILURE);
        };
        println!("event=place cursor={:.0},{:.0} display={idx} origin={ox:.0},{oy:.0}", cursor.0, cursor.1);
        let bounds = Bounds {
            origin: gpui::point(px(ox), px(oy)),
            size: size(px(WINDOW_SIZE), px(WINDOW_SIZE)),
        };
        let cfg2 = cfg.clone();
        let opened = cx
            .open_window(
                WindowOptions {
                    window_bounds: Some(WindowBounds::Windowed(bounds)),
                    titlebar: None,
                    kind: WindowKind::PopUp,
                    focus: true,
                    show: true,
                    is_movable: false,
                    is_resizable: false,
                    is_minimizable: false,
                    display_id: Some(displays[idx].id()),
                    window_background: WindowBackgroundAppearance::Transparent,
                    inactive_frame_interval: None,
                    low_power_frame_interval: None,
                    thermal_frame_interval: None,
                    ..Default::default()
                },
                move |window, cx| {
                    let (native, kind) = match platform::make_backdrop(cfg2.backdrop, 2.0 * OUTER_RADIUS) {
                        Some((raw, kind)) => {
                            // SAFETY: `raw` is a fresh +1 NSView with no superview.
                            let made = unsafe { NativeView::new(raw, window, cx) };
                            // NativeView::new retains for itself; drop our creation
                            // reference on success and on failure alike.
                            unsafe { platform::release_created(raw) };
                            match made {
                                Ok(handle) => (Some(Native { handle, raw }), kind),
                                Err(e) => {
                                    eprintln!("native view unavailable: {e}");
                                    (None, Backdrop::Plain)
                                }
                            }
                        }
                        None => (None, Backdrop::Plain),
                    };
                    println!("event=backdrop requested={:?} actual={kind:?}", cfg2.backdrop);
                    cx.new(|cx| WheelView::new(cfg2, kind, native, window, cx))
                },
            );
        if selftest {
            cx.spawn(async move |cx| match opened.await {
                Ok(handle) => run_selftest(handle, before_front, cx).await,
                Err(e) => {
                    eprintln!("open_window failed: {e}");
                    std::process::exit(EXIT_STARTUP_FAILURE);
                }
            })
            .detach();
        } else {
            // Readiness handshake for the launcher: printed only once the window exists.
            cx.spawn(async move |_cx| match opened.await {
                Ok(_) => println!("event=ready"),
                Err(e) => {
                    eprintln!("open_window failed: {e}");
                    std::process::exit(EXIT_STARTUP_FAILURE);
                }
            })
            .detach();
        }
    });
}

/// Scripted in-process checks. Evidence lines are `CHECK name=value`.
async fn run_selftest(view_handle: WindowHandle<WheelView>, before_front: Option<i32>, cx: &mut AsyncApp) {
    let exec = cx.background_executor().clone();
    {
        let wait = |ms: u64| exec.timer(Duration::from_millis(ms));
        wait(SELFTEST_INITIAL_DELAY_MS).await;
        let raw = view_handle
            .update(cx, |v, _, _| v.native.as_ref().map(|n| n.raw))
            .ok()
            .flatten();
        println!("CHECK frontmost_pid_before_launch={before_front:?}");
        println!("CHECK frontmost_pid_now={:?} own_pid={}", platform::frontmost_pid(), platform::own_pid());
        let Some(raw) = raw else {
            println!("CHECK native_view=none");
            return cx.update(|cx| cx.quit());
        };
        println!("CHECK backdrop_retain_count_after_release={}", platform::retain_count(raw));
        for (k, v) in platform::describe_window(raw) {
            println!("CHECK {k}={v}");
        }
        // Hover each sector's label centre, then the hub, through the real event path.
        let c = WINDOW_SIZE / 2.0;
        let mut moves = ActionId::ALL.map(|id| {
            let (x, y) = label_center(id);
            (format!("{id:?}"), c + x, c + y)
        }).to_vec();
        moves.push(("Close".into(), c, c));
        for (name, x, y) in moves {
            platform::post_mouse(raw, MouseKind::Move, x, y);
            wait(SELFTEST_HOVER_DELAY_MS).await;
            let hovered = view_handle.update(cx, |v, _, _| format!("{:?}", v.hovered)).unwrap_or_default();
            println!("CHECK hover_at_{name}={hovered}");
        }
        // Click a sector (dry-run) and confirm the wheel reports an action.
        platform::post_mouse(raw, MouseKind::Move, c + label_center(ActionId::Cancel).0, c + label_center(ActionId::Cancel).1);
        wait(SELFTEST_BEFORE_CLICK_DELAY_MS).await;
        platform::post_mouse(raw, MouseKind::Down, c + label_center(ActionId::Cancel).0, c + label_center(ActionId::Cancel).1);
        wait(SELFTEST_AFTER_CLICK_DELAY_MS).await;
        let evs = view_handle.update(cx, |v, _, _| v.events.clone()).unwrap_or_default();
        println!("CHECK events_after_click={evs:?}");
        println!("CHECK frontmost_pid_after={:?}", platform::frontmost_pid());
    }
}
