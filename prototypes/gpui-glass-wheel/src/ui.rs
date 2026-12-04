//! The GPUI wheel view: a backdrop (native glass when available) with the sector,
//! hub, icon and label layer drawn by GPUI on top.
use crate::actions::{chord_steps, ActionId};
use crate::guard::{may_emit, on_activation_change, Deactivation};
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
const GAP_MS: u64 = 20;
/// Close first, then emit, like the Hammerspoon menu (`doAfter(0.05, ...)`).
const EMIT_DELAY: Duration = Duration::from_millis(50);
const FLASH: Duration = Duration::from_millis(700);

#[derive(Clone, Debug)]
pub struct Config {
    /// Emit real synthetic key events. Off by default: actions are only demonstrated.
    pub live: bool,
    /// Auto-dismiss after this long (the Lua menu uses 15 s).
    pub timeout: Option<Duration>,
    pub backdrop: Backdrop,
    /// Pid of the app that was frontmost when the wheel opened; a live chord is only
    /// emitted while it is still frontmost.
    pub target_pid: Option<i32>,
}

/// Activation changes this soon after opening may be AppKit churn; they are rechecked.
const ACTIVATION_GRACE: Duration = Duration::from_millis(400);

pub struct Native {
    pub handle: NativeView,
    pub raw: NonNull<c_void>,
}

pub struct WheelView {
    focus: FocusHandle,
    cfg: Config,
    /// What is actually backing the disc (may differ from the request).
    pub backdrop: Backdrop,
    pub native: Option<Native>,
    pub hovered: Option<Target>,
    opened: Instant,
    flash: Option<(ActionId, Instant)>,
    /// Set once an action or dismissal has started, so repeated clicks do nothing.
    finished: bool,
    last_diameter: f32,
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
            match on_activation_change(window.is_window_active(), this.opened.elapsed(), ACTIVATION_GRACE) {
                Deactivation::Ignore => {}
                Deactivation::Dismiss => this.dismiss("deactivated", window, cx),
                Deactivation::Recheck(after) => {
                    // A click-away during the grace period must not be lost: look
                    // again once it has ended.
                    cx.spawn_in(window, async move |this, cx| {
                        cx.background_executor().timer(after).await;
                        this.update_in(cx, |this, window, cx| {
                            if !window.is_window_active() {
                                this.dismiss("deactivated", window, cx);
                            }
                        })
                        .ok();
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
            cfg,
            backdrop,
            native,
            hovered: None,
            opened,
            flash: None,
            finished: false,
            last_diameter: 0.0,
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
        cx.quit();
    }

    pub fn activate(&mut self, target: Target, window: &mut Window, cx: &mut Context<Self>) {
        let id = match target {
            Target::Close => return self.dismiss("close-hub", window, cx),
            Target::Action(id) => id,
        };
        if self.finished {
            return;
        }
        self.finished = true;
        let spec = id.spec();
        self.events.push(format!("action:{id:?}"));
        if self.cfg.live {
            println!("event=action id={id:?} chord=\"{}\" mode=live", spec.chord_label);
            // Close first so the original app keeps focus, then emit.
            window.remove_window();
            let steps = chord_steps(spec.modifiers, spec.keycode);
            let expected = self.cfg.target_pid;
            cx.spawn(async move |_this, cx| {
                cx.background_executor().timer(EMIT_DELAY).await;
                cx.background_executor()
                    .spawn(async move {
                        // Re-check right before posting: the click-away or a window
                        // switch may have changed the frontmost app.
                        let now = platform::frontmost_pid();
                        if may_emit(expected, now, platform::own_pid()) {
                            platform::post_steps_blocking(&steps, GAP_MS);
                        } else {
                            println!("event=action-skipped reason=frontmost-changed expected={expected:?} now={now:?}");
                        }
                    })
                    .await;
                cx.update(|cx| cx.quit());
            })
            .detach();
        } else {
            println!(
                "event=action id={id:?} chord=\"{}\" mode=dry-run (no events sent)",
                spec.chord_label
            );
            self.flash = Some((id, Instant::now()));
            cx.notify();
            cx.spawn_in(window, async move |this, cx| {
                cx.background_executor().timer(FLASH).await;
                this.update_in(cx, |_this, window, cx| {
                    window.remove_window();
                    cx.quit();
                })
                .ok();
            })
            .detach();
        }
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
    let mut b = stroke_style(2.2);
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
            let mut b = stroke_style(2.2);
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
    let scale = 0.86 + 0.14 * s.p;
    let r_in = (HUB_RADIUS + 4.0) * scale;
    let r_out = (OUTER_RADIUS - 5.0) * scale;
    let plain = s.backdrop == Backdrop::Plain;
    for id in ActionId::ALL {
        let hot = s.hovered == Some(Target::Action(id));
        let flashed = s.flash == Some(id);
        let a = if flashed { 0.42 } else if hot { 0.24 } else if plain { 0.10 } else { 0.07 };
        let (a0, a1) = sector_angles(id, SEAM_DEG);
        if let Some(path) = sector_path(c, r_in, r_out, a0, a1) {
            window.paint_path(path, white(a * s.p));
        }
        let (lx, ly) = label_center(id);
        for path in icon_paths(id, pt(c, lx * scale, ly * scale - 26.0)) {
            window.paint_path(path, white(0.95 * s.p));
        }
    }
    // Hub.
    let hub_hot = s.hovered == Some(Target::Close);
    if let Some(path) = circle_path(c, HUB_RADIUS * scale, None) {
        window.paint_path(path, hsla(0.0, 0.0, if hub_hot { 0.25 } else { 0.0 }, if hub_hot { 0.55 } else { 0.38 } * s.p));
    }
    // Edge definition: glass has no hard border of its own.
    if let Some(path) = circle_path(c, (OUTER_RADIUS - 0.5) * scale, Some(1.0)) {
        window.paint_path(path, white(0.28 * s.p));
    }
}

impl Render for WheelView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let elapsed = self.opened.elapsed().as_secs_f32() * 1000.0;
        let p = open_progress(elapsed, OPEN_MS);
        let diameter = 2.0 * OUTER_RADIUS * (0.78 + 0.22 * p);
        if let Some(n) = &self.native {
            if (diameter - self.last_diameter).abs() > 0.01 {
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
                .bg(hsla(0.62, 0.15, 0.07, 0.94 * p))
                .border_1()
                .border_color(white(0.15)),
        };

        let scale = 0.86 + 0.14 * p;
        let dry = !self.cfg.live;
        let mut labels = Vec::new();
        for id in ActionId::ALL {
            let spec = id.spec();
            let (lx, ly) = label_center(id);
            let flashed = self.flash.is_some_and(|f| f.0 == id);
            let subtitle: SharedString = if flashed && dry {
                format!("dry-run: {}", spec.chord_label).into()
            } else {
                spec.subtitle.into()
            };
            labels.push(
                div()
                    .absolute()
                    .left(px(WINDOW_SIZE / 2.0 + lx * scale - 58.0))
                    .top(px(WINDOW_SIZE / 2.0 + ly * scale - 4.0))
                    .w(px(116.0))
                    .flex()
                    .flex_col()
                    .items_center()
                    .font_family("Helvetica Neue").text_color(white(1.0))
                    .child(div().text_size(px(15.0)).font_weight(FontWeight::BOLD).child(spec.title))
                    .child(div().text_size(px(10.5)).text_color(white(0.85)).child(subtitle)),
            );
        }
        let close = div()
            .absolute()
            .left(px(WINDOW_SIZE / 2.0 - 20.0))
            .top(px(WINDOW_SIZE / 2.0 - 17.0))
            .w(px(40.0))
            .h(px(34.0))
            .flex()
            .items_center()
            .justify_center()
            .font_family("Helvetica Neue").text_size(px(24.0))
            .text_color(white(0.92))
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
                                // Inside the window but outside the disc: click-away.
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
                    .child(close),
            )
    }
}
