//! The GPUI wheel view: a backdrop (native glass when available) with the sector,
//! hub, icon and label layer drawn by GPUI on top.
use crate::actions::ActionId;
use crate::guard::{actions_allowed, on_activation_change, Deactivation};
use crate::geometry::{
    hit_test, label_center, open_progress, sector_angles, Target, HUB_RADIUS, OUTER_RADIUS,
    WINDOW_SIZE,
};
use crate::platform::{self, Backdrop};
use gpui::{
    canvas, div, hsla, point, prelude::*, px, App, Bounds, Context, FocusHandle,
    FontWeight, Hsla, KeyDownEvent, LineCap, LineJoin, MouseButton, MouseDownEvent,
    MouseMoveEvent, NativeView, Path, PathBuilder, PathStyle, Pixels, Point, Render,
    SharedString, StrokeOptions, Window,
};
use std::ffi::c_void;
use std::ptr::NonNull;
use std::time::{Duration, Instant};

const OPEN_MS: f32 = 160.0;
const SEAM_DEG: f32 = 3.0;
const FLASH: Duration = Duration::from_millis(700);
const MILLISECONDS_PER_SECOND: f32 = 1000.0;
const ICON_STROKE_WIDTH: f32 = 2.2;
const ICON_VERTICAL_OFFSET: f32 = 26.0;
const RING_HUB_GAP: f32 = 4.0;
const RING_OUTER_INSET: f32 = 5.0;
const CONTENT_START_SCALE: f32 = 0.86;
const CONTENT_SCALE_GROWTH: f32 = 0.14;
const BACKDROP_START_SCALE: f32 = 0.78;
const BACKDROP_SCALE_GROWTH: f32 = 0.22;
const BACKDROP_RESIZE_EPSILON: f32 = 0.01;
const LABEL_WIDTH: f32 = 116.0;
const LABEL_VERTICAL_OFFSET: f32 = 4.0;
const SECTOR_FLASH_OPACITY: f32 = 0.42;
const SECTOR_HOVER_OPACITY: f32 = 0.24;
const SECTOR_PLAIN_OPACITY: f32 = 0.10;
const SECTOR_GLASS_OPACITY: f32 = 0.07;
const ICON_OPACITY: f32 = 0.95;
const HUB_HOVER_LIGHTNESS: f32 = 0.25;
const HUB_HOVER_OPACITY: f32 = 0.55;
const HUB_IDLE_OPACITY: f32 = 0.38;
const EDGE_INSET: f32 = 0.5;
const EDGE_STROKE_WIDTH: f32 = 1.0;
const EDGE_OPACITY: f32 = 0.28;
const PLAIN_BACKGROUND: (f32, f32, f32, f32) = (0.62, 0.15, 0.07, 0.94);
const PLAIN_BORDER_OPACITY: f32 = 0.15;
const TITLE_TEXT_SIZE: f32 = 15.0;
const SUBTITLE_TEXT_SIZE: f32 = 10.5;
const SUBTITLE_OPACITY: f32 = 0.85;
const CLOSE_WIDTH: f32 = 40.0;
const CLOSE_HEIGHT: f32 = 34.0;
const CLOSE_VERTICAL_OFFSET: f32 = 21.0;
const CLOSE_TEXT_SIZE: f32 = 24.0;
const CLOSE_OPACITY: f32 = 0.92;
const PREVIEW_WIDTH: f32 = 60.0;
const PREVIEW_VERTICAL_OFFSET: f32 = 12.0;
const PREVIEW_TEXT_SIZE: f32 = 8.5;
const PREVIEW_COLOR: (f32, f32, f32, f32) = (0.12, 0.95, 0.65, 0.95);
/// With --emit the launcher delivers the chord after we exit, so keep the window up only
/// briefly: the longer it lives, the more the focus can drift away from the target.
const FLASH_EMIT: Duration = Duration::from_millis(150);
/// The chosen wire id, reported by the final `event=result` line.
pub static CHOSEN: std::sync::Mutex<Option<&'static str>> = std::sync::Mutex::new(None);

/// The very last stdout line of a normal quit with --emit (never printed after SIGTERM or a
/// crash): ONE line `event=result id=<wire|none>`, so the launcher has a single self-contained
/// completion marker. Printed BEFORE `cx.quit()` because quitting ends the process without
/// returning from `run`.
fn print_end() {
    use std::io::Write;
    println!("event=result id={}", CHOSEN.lock().ok().and_then(|g| *g).unwrap_or("none"));
    let _ = std::io::stdout().flush();
}

#[derive(Clone, Debug)]
pub struct Config {
    /// Auto-dismiss after this long (the Lua menu uses 15 s).
    pub timeout: Option<Duration>,
    pub backdrop: Backdrop,
    /// Report `event=result id=<wire|none>` as the final stdout line on normal quit.
    /// The binary never sends key events itself. Without this it is a dry-run preview.
    pub emit: bool,
}

/// Activation changes this soon after opening may be AppKit churn; they are rechecked.
const ACTIVATION_GRACE: Duration = Duration::from_millis(400);

pub struct Native {
    pub handle: NativeView,
    pub raw: NonNull<c_void>,
}

pub struct WheelView {
    focus: FocusHandle,
    /// What is actually backing the disc (may differ from the request).
    pub backdrop: Backdrop,
    pub native: Option<Native>,
    pub hovered: Option<Target>,
    opened: Instant,
    flash: Option<(ActionId, Instant)>,
    /// Set once an action or dismissal has started, so repeated clicks do nothing.
    finished: bool,
    /// A click-away was seen during the opening grace period; the wheel will be
    /// dismissed regardless of later re-activation and accepts no action meanwhile.
    dismiss_pending: bool,
    last_diameter: f32,
    emit: bool,
    pub events: Vec<String>,
}

impl WheelView {
    pub fn new(
        cfg: Config,
        backdrop: Backdrop,
        native: Option<Native>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let focus = cx.focus_handle();
        window.focus(&focus, cx);
        let opened = Instant::now();
        // A pop-up that loses key status was clicked away from: dismiss, like the
        // Lua menu's click-outside tap. The grace period ignores AppKit's spurious
        // activation churn while the panel is opening.
        cx.observe_window_activation(window, move |this, window, cx| {
            let active = window.is_window_active();
            println!("event=activation active={active} at_ms={}", this.opened.elapsed().as_millis());
            match on_activation_change(active, this.opened.elapsed(), ACTIVATION_GRACE) {
                Deactivation::Ignore => {}
                Deactivation::Dismiss => this.dismiss("deactivated", window, cx),
                Deactivation::DismissAfter(after) => {
                    if this.dismiss_pending {
                        return;
                    }
                    this.dismiss_pending = true;
                    cx.spawn_in(window, async move |this, cx| {
                        cx.background_executor().timer(after).await;
                        // Unconditional: re-activation must not cancel a click-away.
                        this.update_in(cx, |this, window, cx| this.dismiss("deactivated", window, cx)).ok();
                    })
                    .detach();
                }
            }
        })
        .detach();
        if let Some(timeout) = cfg.timeout {
            cx.spawn_in(window, async move |this, cx| {
                cx.background_executor().timer(timeout).await;
                this.update_in(cx, |this, window, cx| this.dismiss("timeout", window, cx)).ok();
            })
            .detach();
        }
        Self {
            focus,
            backdrop,
            native,
            hovered: None,
            opened,
            flash: None,
            finished: false,
            dismiss_pending: false,
            last_diameter: 0.0,
            emit: cfg.emit,
            events: Vec::new(),
        }
    }

    pub fn dismiss(&mut self, why: &str, window: &mut Window, cx: &mut Context<Self>) {
        if self.finished {
            return;
        }
        self.finished = true;
        self.events.push(format!("dismiss:{why}"));
        println!("event=dismiss reason={why} after_ms={}", self.opened.elapsed().as_millis());
        window.remove_window();
        if self.emit { print_end(); }
        cx.quit();
    }

    pub fn activate(&mut self, target: Target, window: &mut Window, cx: &mut Context<Self>) {
        let id = match target {
            Target::Close => return self.dismiss("close-hub", window, cx),
            Target::Action(id) => id,
        };
        if !actions_allowed(self.finished, self.dismiss_pending) {
            return;
        }
        self.finished = true;
        let spec = id.spec();
        self.events.push(format!("action:{id:?}"));
        // This process never sends key events. With --emit it reports the choice once
        // (`finished` guards that) and the launcher validates and delivers it after exit.
        if self.emit {
            if let Ok(mut g) = CHOSEN.lock() { *g = Some(id.wire()); }
            println!("event=choose id={}", id.wire());
        } else {
            println!(
                "event=action id={id:?} chord=\"{}\" mode=dry-run (no events sent)",
                spec.chord_label
            );
        }
        self.flash = Some((id, Instant::now()));
        cx.notify();
        let emit = self.emit;
        cx.spawn_in(window, async move |this, cx| {
            cx.background_executor().timer(if emit { FLASH_EMIT } else { FLASH }).await;
            this.update_in(cx, |_this, window, cx| {
                window.remove_window();
                if emit { print_end(); }
                cx.quit();
            })
            .ok();
        })
        .detach();
    }

    fn target_at(&self, position: Point<Pixels>) -> Option<Target> {
        let c = WINDOW_SIZE / 2.0;
        hit_test(f32::from(position.x) - c, f32::from(position.y) - c)
    }
}

fn white(a: f32) -> Hsla {
    hsla(0.0, 0.0, 1.0, a)
}

fn pt(c: Point<Pixels>, dx: f32, dy: f32) -> Point<Pixels> {
    point(c.x + px(dx), c.y + px(dy))
}

fn polar(c: Point<Pixels>, r: f32, deg: f32) -> Point<Pixels> {
    let a = deg.to_radians();
    pt(c, r * a.cos(), r * a.sin())
}

fn sector_path(c: Point<Pixels>, r_in: f32, r_out: f32, a0: f32, a1: f32) -> Option<Path> {
    let mut b = PathBuilder::fill();
    b.move_to(polar(c, r_out, a0));
    b.arc_to(point(px(r_out), px(r_out)), px(0.0), false, true, polar(c, r_out, a1));
    b.line_to(polar(c, r_in, a1));
    b.arc_to(point(px(r_in), px(r_in)), px(0.0), false, false, polar(c, r_in, a0));
    b.close();
    b.build().ok()
}

fn circle_path(c: Point<Pixels>, r: f32, stroke: Option<f32>) -> Option<Path> {
    let mut b = match stroke {
        Some(w) => PathBuilder::stroke(px(w)),
        None => PathBuilder::fill(),
    };
    b.move_to(pt(c, -r, 0.0));
    b.arc_to(point(px(r), px(r)), px(0.0), false, true, pt(c, r, 0.0));
    b.arc_to(point(px(r), px(r)), px(0.0), false, true, pt(c, -r, 0.0));
    b.close();
    b.build().ok()
}

fn stroke_style(width: f32) -> PathBuilder {
    PathBuilder::stroke(px(width)).with_style(PathStyle::Stroke(StrokeOptions {
        line_width: width,
        line_cap: LineCap::Round,
        line_join: LineJoin::Round,
        ..Default::default()
    }))
}

fn polyline(c: Point<Pixels>, pts: &[(f32, f32)]) -> Option<Path> {
    let mut b = stroke_style(ICON_STROKE_WIDTH);
    b.move_to(pt(c, pts[0].0, pts[0].1));
    for p in &pts[1..] {
        b.line_to(pt(c, p.0, p.1));
    }
    b.build().ok()
}

/// Icons ported from the Hammerspoon canvas, centred on `c`.
fn icon_paths(id: ActionId, c: Point<Pixels>) -> Vec<Path> {
    let mut v = Vec::new();
    match id {
        ActionId::Spokenly => {
            // Microphone capsule + cradle + stand.
            let mut b = stroke_style(ICON_STROKE_WIDTH);
            b.move_to(pt(c, -5.0, -6.0));
            b.arc_to(point(px(5.0), px(5.0)), px(0.0), false, true, pt(c, 5.0, -6.0));
            b.line_to(pt(c, 5.0, 1.0));
            b.arc_to(point(px(5.0), px(5.0)), px(0.0), false, true, pt(c, -5.0, 1.0));
            b.close();
            v.extend(b.build().ok());
            v.extend(polyline(c, &[(-10.0, 0.0), (-10.0, 3.0), (-7.0, 8.0), (0.0, 10.0), (7.0, 8.0), (10.0, 3.0), (10.0, 0.0)]));
            v.extend(polyline(c, &[(0.0, 10.0), (0.0, 14.0)]));
            v.extend(polyline(c, &[(-5.0, 14.0), (5.0, 14.0)]));
        }
        ActionId::QuickSend => {
            v.extend(polyline(c, &[(9.0, -9.0), (9.0, 3.0), (-9.0, 3.0)]));
            v.extend(polyline(c, &[(-4.0, -2.0), (-9.0, 3.0), (-4.0, 8.0)]));
        }
        ActionId::Cancel => {
            v.extend(polyline(c, &[(-8.0, -8.0), (8.0, 8.0)]));
            v.extend(polyline(c, &[(8.0, -8.0), (-8.0, 8.0)]));
        }
        ActionId::TextSniper => {
            v.extend(polyline(c, &[(-12.0, -5.0), (-12.0, -11.0), (-6.0, -11.0)]));
            v.extend(polyline(c, &[(6.0, -11.0), (12.0, -11.0), (12.0, -5.0)]));
            v.extend(polyline(c, &[(-12.0, 5.0), (-12.0, 11.0), (-6.0, 11.0)]));
            v.extend(polyline(c, &[(6.0, 11.0), (12.0, 11.0), (12.0, 5.0)]));
            v.extend(polyline(c, &[(-6.0, -3.0), (6.0, -3.0)]));
            v.extend(polyline(c, &[(-6.0, 3.0), (4.0, 3.0)]));
        }
    }
    v
}

struct PaintState {
    p: f32,
    hovered: Option<Target>,
    flash: Option<ActionId>,
    backdrop: Backdrop,
}

fn paint_wheel(bounds: Bounds<Pixels>, s: PaintState, window: &mut Window) {
    let c = bounds.center();
    let scale = CONTENT_START_SCALE + CONTENT_SCALE_GROWTH * s.p;
    let r_in = (HUB_RADIUS + RING_HUB_GAP) * scale;
    let r_out = (OUTER_RADIUS - RING_OUTER_INSET) * scale;
    let plain = s.backdrop == Backdrop::Plain;
    for id in ActionId::ALL {
        let hot = s.hovered == Some(Target::Action(id));
        let flashed = s.flash == Some(id);
        let a = if flashed { SECTOR_FLASH_OPACITY } else if hot { SECTOR_HOVER_OPACITY } else if plain { SECTOR_PLAIN_OPACITY } else { SECTOR_GLASS_OPACITY };
        let (a0, a1) = sector_angles(id, SEAM_DEG);
        if let Some(path) = sector_path(c, r_in, r_out, a0, a1) {
            window.paint_path(path, white(a * s.p));
        }
        let (lx, ly) = label_center(id);
        for path in icon_paths(id, pt(c, lx * scale, ly * scale - ICON_VERTICAL_OFFSET)) {
            window.paint_path(path, white(ICON_OPACITY * s.p));
        }
    }
    let hub_hot = s.hovered == Some(Target::Close);
    if let Some(path) = circle_path(c, HUB_RADIUS * scale, None) {
        window.paint_path(path, hsla(0.0, 0.0, if hub_hot { HUB_HOVER_LIGHTNESS } else { 0.0 }, if hub_hot { HUB_HOVER_OPACITY } else { HUB_IDLE_OPACITY } * s.p));
    }
    // Edge definition: glass has no hard border of its own.
    if let Some(path) = circle_path(c, (OUTER_RADIUS - EDGE_INSET) * scale, Some(EDGE_STROKE_WIDTH)) {
        window.paint_path(path, white(EDGE_OPACITY * s.p));
    }
}

impl Render for WheelView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let elapsed = self.opened.elapsed().as_secs_f32() * MILLISECONDS_PER_SECOND;
        let p = open_progress(elapsed, OPEN_MS);
        let diameter = 2.0 * OUTER_RADIUS * (BACKDROP_START_SCALE + BACKDROP_SCALE_GROWTH * p);
        // Window-level setup must not depend on a native backdrop (plain / failed native view).
        platform::configure_panel(window);
        if let Some(n) = &self.native {
            if (diameter - self.last_diameter).abs() > BACKDROP_RESIZE_EPSILON {
                platform::set_backdrop_geometry(n.raw, self.backdrop, diameter);
                self.last_diameter = diameter;
            }
            // Native views ignore GPUI opacity, so fade the whole window.
            platform::set_window_alpha(n.raw, p);
            platform::set_accepts_mouse_moved(n.raw);
        }
        if p < 1.0 {
            window.request_animation_frame();
        }
        if let Some((_, at)) = self.flash {
            if at.elapsed() < FLASH {
                window.request_animation_frame();
            }
        }

        let state = PaintState {
            p,
            hovered: self.hovered,
            flash: self.flash.map(|f| f.0),
            backdrop: self.backdrop,
        };
        let offset = (WINDOW_SIZE - diameter) / 2.0;
        let backdrop = div().absolute().left(px(offset)).top(px(offset)).size(px(diameter));
        let backdrop = match &self.native {
            Some(n) => backdrop.child(n.handle.clone()),
            None => backdrop
                .rounded_full()
                .bg(hsla(PLAIN_BACKGROUND.0, PLAIN_BACKGROUND.1, PLAIN_BACKGROUND.2, PLAIN_BACKGROUND.3 * p))
                .border_1()
                .border_color(white(PLAIN_BORDER_OPACITY)),
        };

        let scale = CONTENT_START_SCALE + CONTENT_SCALE_GROWTH * p;
        let mut labels = Vec::new();
        for id in ActionId::ALL {
            let spec = id.spec();
            let (lx, ly) = label_center(id);
            let flashed = self.flash.is_some_and(|f| f.0 == id);
            let subtitle: SharedString = if flashed && !self.emit {
                format!("dry-run: {}", spec.chord_label).into()
            } else {
                spec.subtitle.into()
            };
            labels.push(
                div()
                    .absolute()
                    .left(px(WINDOW_SIZE / 2.0 + lx * scale - LABEL_WIDTH / 2.0))
                    .top(px(WINDOW_SIZE / 2.0 + ly * scale - LABEL_VERTICAL_OFFSET))
                    .w(px(LABEL_WIDTH))
                    .flex()
                    .flex_col()
                    .items_center()
                    .font_family("Helvetica Neue").text_color(white(1.0))
                    .child(div().text_size(px(TITLE_TEXT_SIZE)).font_weight(FontWeight::BOLD).child(spec.title))
                    .child(div().text_size(px(SUBTITLE_TEXT_SIZE)).text_color(white(SUBTITLE_OPACITY)).child(subtitle)),
            );
        }
        let close = div()
            .absolute()
            .left(px(WINDOW_SIZE / 2.0 - CLOSE_WIDTH / 2.0))
            .top(px(WINDOW_SIZE / 2.0 - CLOSE_VERTICAL_OFFSET))
            .w(px(CLOSE_WIDTH))
            .h(px(CLOSE_HEIGHT))
            .flex()
            .items_center()
            .justify_center()
            .font_family("Helvetica Neue").text_size(px(CLOSE_TEXT_SIZE))
            .text_color(white(CLOSE_OPACITY))
            .child("×");

        div()
            .id("wheel")
            .track_focus(&self.focus)
            .relative()
            .size(px(WINDOW_SIZE))
            .on_key_down(cx.listener(|this, ev: &KeyDownEvent, window, cx| {
                if ev.keystroke.key == "escape" {
                    this.dismiss("escape", window, cx);
                }
            }))
            .child(backdrop)
            .child(
                // Painted after the native view and `occlude`s, so mouse input reaches GPUI
                // rather than the NSGlassEffectView underneath.
                div()
                    .id("hit-layer")
                    .absolute()
                    .top_0()
                    .left_0()
                    .size(px(WINDOW_SIZE))
                    .occlude()
                    .on_mouse_move(cx.listener(|this, ev: &MouseMoveEvent, _window, cx| {
                        let t = this.target_at(ev.position);
                        if t != this.hovered {
                            this.hovered = t;
                            cx.notify();
                        }
                    }))
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(|this, ev: &MouseDownEvent, window, cx| {
                            match this.target_at(ev.position) {
                                Some(t) => this.activate(t, window, cx),
                                None => this.dismiss("click-outside-disc", window, cx),
                            }
                        }),
                    )
                    .child(
                        canvas(|_, _, _| (), move |b, _, window, _: &mut App| paint_wheel(b, state, window))
                            .absolute()
                            .size_full(),
                    )
                    .children(labels)
                    .child(close)
                    .children((!self.emit).then(|| {
                        div()
                            .absolute()
                            .left(px(WINDOW_SIZE / 2.0 - PREVIEW_WIDTH / 2.0))
                            .top(px(WINDOW_SIZE / 2.0 + PREVIEW_VERTICAL_OFFSET))
                            .w(px(PREVIEW_WIDTH))
                            .flex()
                            .justify_center()
                            .font_family("Helvetica Neue")
                            .text_size(px(PREVIEW_TEXT_SIZE))
                            .font_weight(FontWeight::BOLD)
                            .text_color(hsla(PREVIEW_COLOR.0, PREVIEW_COLOR.1, PREVIEW_COLOR.2, PREVIEW_COLOR.3))
                            .child("PREVIEW")
                    })),
            )
    }
}
