//! macOS native bridge: NSGlassEffectView (via the Objective-C runtime, so the crate
//! still loads on macOS < 26), cursor position, CGEvent key posting and the
//! runtime introspection used by `--selftest`. It deliberately posts no keyboard events.
use super::Backdrop;
use objc2::encode::{Encode, Encoding, RefEncode};
use objc2::msg_send;
use objc2::runtime::{AnyClass, AnyObject, Bool};
use std::ffi::{c_void, CStr};
use std::ptr::{self, NonNull};

const NS_VISUAL_EFFECT_MATERIAL_HUD_WINDOW: isize = 13;
const NS_VISUAL_EFFECT_BLEND_BEHIND_WINDOW: isize = 0;
const NS_VISUAL_EFFECT_STATE_ACTIVE: isize = 1;
const NS_WINDOW_STYLE_TITLED: usize = 1;
const NS_WINDOW_STYLE_NONACTIVATING_PANEL: usize = 1 << 7;
const NS_EVENT_LEFT_MOUSE_DOWN: usize = 1;
const NS_EVENT_LEFT_MOUSE_UP: usize = 2;
const NS_EVENT_MOUSE_MOVED: usize = 5;
const MAX_VIEW_TREE_DEPTH: usize = 6;
const GLASS_TINT: (f64, f64, f64, f64) = (0.04, 0.05, 0.08, 0.32);

#[repr(C)]
#[derive(Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}
unsafe impl Encode for CGPoint {
    const ENCODING: Encoding = Encoding::Struct("CGPoint", &[Encoding::Double, Encoding::Double]);
}
unsafe impl RefEncode for CGPoint {
    const ENCODING_REF: Encoding = Encoding::Pointer(&<Self as Encode>::ENCODING);
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGSize {
    w: f64,
    h: f64,
}
unsafe impl Encode for CGSize {
    const ENCODING: Encoding = Encoding::Struct("CGSize", &[Encoding::Double, Encoding::Double]);
}
unsafe impl RefEncode for CGSize {
    const ENCODING_REF: Encoding = Encoding::Pointer(&<Self as Encode>::ENCODING);
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}
unsafe impl Encode for CGRect {
    const ENCODING: Encoding = Encoding::Struct(
        "CGRect",
        &[<CGPoint as Encode>::ENCODING, <CGSize as Encode>::ENCODING],
    );
}
unsafe impl RefEncode for CGRect {
    const ENCODING_REF: Encoding = Encoding::Pointer(&<Self as Encode>::ENCODING);
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGEventCreate(source: *const c_void) -> *mut c_void;
    fn CGEventGetLocation(event: *const c_void) -> CGPoint;
    fn CGDisplayBounds(display: u32) -> CGRect;
}
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(cf: *const c_void);
}
#[link(name = "AppKit", kind = "framework")]
extern "C" {}

fn class(name: &CStr) -> Option<&'static AnyClass> {
    AnyClass::get(name)
}

/// Global cursor position, points, origin top-left of the primary display (CG space).
pub fn cursor_location() -> Option<(f32, f32)> {
    unsafe {
        let e = CGEventCreate(ptr::null());
        if e.is_null() {
            return None;
        }
        let p = CGEventGetLocation(e);
        CFRelease(e);
        Some((p.x as f32, p.y as f32))
    }
}

/// Global bounds of a display in CG space (points, origin top-left of the primary
/// display, may be negative). GPUI's own `Display::bounds()` is always at (0, 0).
/// `id` is GPUI's `DisplayId` as `u64`, which on macOS is the `CGDirectDisplayID`.
pub fn display_global_bounds(id: u64) -> Option<(f32, f32, f32, f32)> {
    let id = u32::try_from(id).ok()?;
    let r = unsafe { CGDisplayBounds(id) };
    (r.size.w > 0.0 && r.size.h > 0.0)
        .then_some((r.origin.x as f32, r.origin.y as f32, r.size.w as f32, r.size.h as f32))
}

/// Drops the +1 reference `make_backdrop` returned. `NativeView::new` takes its own
/// retain, so the creator's reference must be released or the view leaks.
///
/// # Safety
/// `view` must be the pointer from `make_backdrop`, released at most once, and only
/// after `NativeView::new` has been called with it.
pub unsafe fn release_created(view: NonNull<c_void>) {
    let v: *mut AnyObject = view.as_ptr().cast();
    let _: () = msg_send![v, release];
}

/// Objective-C retain count (indicative only; used by `--selftest`).
pub fn retain_count(view: NonNull<c_void>) -> usize {
    unsafe {
        let v: *mut AnyObject = view.as_ptr().cast();
        msg_send![v, retainCount]
    }
}

/// Creates the backdrop view. `Glass` falls back to `Blur` when the class is missing
/// (macOS < 26). Returns `None` for `Plain` or if no native class exists.
/// The pointer is owned (+1); the caller passes it to `NativeView::new` (which retains
/// for itself) and then calls `release_created` exactly once.
pub fn make_backdrop(prefer: Backdrop, diameter: f32) -> Option<(NonNull<c_void>, Backdrop)> {
    unsafe {
        if prefer == Backdrop::Plain {
            return None;
        }
        if prefer == Backdrop::Glass {
            if let Some(cls) = class(c"NSGlassEffectView") {
                let v: *mut AnyObject = msg_send![cls, new];
                if let Some(nn) = NonNull::new(v) {
                    // Regular glass; a dark tint keeps white labels legible on bright wallpaper.
                    let tint: *mut AnyObject = msg_send![
                        class(c"NSColor")?,
                        colorWithSRGBRed: GLASS_TINT.0, green: GLASS_TINT.1, blue: GLASS_TINT.2, alpha: GLASS_TINT.3
                    ];
                    let _: () = msg_send![v, setTintColor: tint];
                    let nn = nn.cast();
                    set_backdrop_geometry(nn, Backdrop::Glass, diameter);
                    return Some((nn, Backdrop::Glass));
                }
            }
        }
        let cls = class(c"NSVisualEffectView")?;
        let v: *mut AnyObject = msg_send![cls, new];
        let nn = NonNull::new(v)?.cast();
        let _: () = msg_send![v, setMaterial: NS_VISUAL_EFFECT_MATERIAL_HUD_WINDOW];
        let _: () = msg_send![v, setBlendingMode: NS_VISUAL_EFFECT_BLEND_BEHIND_WINDOW];
        let _: () = msg_send![v, setState: NS_VISUAL_EFFECT_STATE_ACTIVE];
        let _: () = msg_send![v, setWantsLayer: Bool::YES];
        set_backdrop_geometry(nn, Backdrop::Blur, diameter);
        Some((nn, Backdrop::Blur))
    }
}

/// Keep the backdrop circular: corner radius = half the (animated) diameter.
pub fn set_backdrop_geometry(view: NonNull<c_void>, kind: Backdrop, diameter: f32) {
    unsafe {
        let v: *mut AnyObject = view.as_ptr().cast();
        let r = (diameter / 2.0) as f64;
        match kind {
            Backdrop::Glass => {
                let _: () = msg_send![v, setCornerRadius: r];
            }
            Backdrop::Blur => {
                let layer: *mut AnyObject = msg_send![v, layer];
                if !layer.is_null() {
                    let _: () = msg_send![layer, setCornerRadius: r];
                    let _: () = msg_send![layer, setMasksToBounds: Bool::YES];
                }
            }
            Backdrop::Plain => {}
        }
    }
}

/// Deliver mouseMoved to the panel's views (GPUI only installs a tracking area for
/// pop-ups); needed for hover to follow in-process events as well.
pub fn set_accepts_mouse_moved(view: NonNull<c_void>) {
    unsafe {
        let v: *mut AnyObject = view.as_ptr().cast();
        let w: *mut AnyObject = msg_send![v, window];
        if !w.is_null() {
            let _: () = msg_send![w, setAcceptsMouseMovedEvents: Bool::YES];
        }
    }
}

/// Configure the GPUI panel itself, independent of any backdrop view: no window shadow and
/// no Titled style bit. GPUI creates PopUp panels with Titled set even with no titlebar,
/// which gives macOS a rounded window plate and a 1px top-edge rim highlight. The window is
/// reached through GPUI's own `HasWindowHandle` (AppKit content view -> its window); the
/// window stays owned by GPUI and only its style mask/shadow flags are touched (nonactivating
/// and full-size-content bits are preserved). Idempotent, so cheap per frame.
pub fn configure_panel(window: &gpui::Window) {
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    let Ok(handle) = HasWindowHandle::window_handle(window) else { return };
    let RawWindowHandle::AppKit(h) = handle.as_raw() else { return };
    unsafe {
        let v: *mut AnyObject = h.ns_view.as_ptr().cast();
        let w: *mut AnyObject = msg_send![v, window];
        if w.is_null() {
            return;
        }
        let _: () = msg_send![w, setHasShadow: Bool::NO];
        let mask: usize = msg_send![w, styleMask];
        if mask & NS_WINDOW_STYLE_TITLED != 0 {
            let _: () = msg_send![w, setStyleMask: mask & !NS_WINDOW_STYLE_TITLED];
        }
    }
}

/// GPUI says native views ignore opacity, so fade the whole window instead.
pub fn set_window_alpha(view: NonNull<c_void>, alpha: f32) {
    unsafe {
        let v: *mut AnyObject = view.as_ptr().cast();
        let w: *mut AnyObject = msg_send![v, window];
        if !w.is_null() {
            let _: () = msg_send![w, setAlphaValue: alpha as f64];
        }
    }
}

pub fn frontmost_pid() -> Option<i32> {
    unsafe {
        let ws: *mut AnyObject = msg_send![class(c"NSWorkspace")?, sharedWorkspace];
        let app: *mut AnyObject = msg_send![ws, frontmostApplication];
        if app.is_null() {
            return None;
        }
        let pid: i32 = msg_send![app, processIdentifier];
        Some(pid)
    }
}

pub fn own_pid() -> i32 {
    std::process::id() as i32
}

unsafe fn cls_name(o: *mut AnyObject) -> String {
    if o.is_null() {
        return "nil".into();
    }
    (*o).class().name().to_string_lossy().into_owned()
}

fn fmt_rect(r: CGRect) -> String {
    format!("{:.0},{:.0} {:.0}x{:.0}", r.origin.x, r.origin.y, r.size.w, r.size.h)
}

/// Runtime facts about the backdrop view and its window, for evidence.
pub fn describe_window(view: NonNull<c_void>) -> Vec<(String, String)> {
    let mut out = Vec::new();
    unsafe {
        let v: *mut AnyObject = view.as_ptr().cast();
        out.push(("backdrop_class".into(), cls_name(v)));
        let sup: *mut AnyObject = msg_send![v, superview];
        out.push(("backdrop_superview_class".into(), cls_name(sup)));
        let w: *mut AnyObject = msg_send![v, window];
        out.push(("window_class".into(), cls_name(w)));
        if w.is_null() {
            return out;
        }
        let num: isize = msg_send![w, windowNumber];
        let level: isize = msg_send![w, level];
        let key: Bool = msg_send![w, isKeyWindow];
        let opaque: Bool = msg_send![w, isOpaque];
        let vis: Bool = msg_send![w, isVisible];
        let alpha: f64 = msg_send![w, alphaValue];
        let mask: usize = msg_send![w, styleMask];
        let frame: CGRect = msg_send![w, frame];
        let vframe: CGRect = msg_send![v, frame];
        out.push(("window_number".into(), num.to_string()));
        out.push(("window_level".into(), level.to_string()));
        out.push(("window_is_key".into(), key.as_bool().to_string()));
        out.push(("window_opaque".into(), opaque.as_bool().to_string()));
        out.push(("window_visible".into(), vis.as_bool().to_string()));
        out.push(("window_alpha".into(), format!("{alpha:.2}")));
        out.push(("window_style_mask".into(), format!("{mask:#x}")));
        let has_shadow: Bool = msg_send![w, hasShadow];
        out.push(("window_has_shadow".into(), has_shadow.as_bool().to_string()));
        out.push(("window_nonactivating_mask".into(), ((mask & NS_WINDOW_STYLE_NONACTIVATING_PANEL) != 0).to_string()));
        out.push(("window_frame_bottom_left".into(), fmt_rect(frame)));
        out.push(("backdrop_frame_in_superview".into(), fmt_rect(vframe)));
        let glass_cls = class(c"NSGlassEffectView");
        let is_glass = glass_cls.is_some_and(|g| {
            let r: Bool = msg_send![v, isKindOfClass: g];
            r.as_bool()
        });
        out.push(("backdrop_is_kind_of_NSGlassEffectView".into(), is_glass.to_string()));
        if is_glass {
            let cr: f64 = msg_send![v, cornerRadius];
            let style: isize = msg_send![v, style];
            out.push(("glass_corner_radius".into(), format!("{cr:.1}")));
            out.push(("glass_style".into(), style.to_string()));
        }
        let content: *mut AnyObject = msg_send![w, contentView];
        let mut tree = String::new();
        walk(content, 0, &mut tree);
        out.push(("view_tree".into(), tree));
    }
    out
}

unsafe fn walk(v: *mut AnyObject, depth: usize, out: &mut String) {
    if v.is_null() || depth > MAX_VIEW_TREE_DEPTH {
        return;
    }
    out.push_str(&format!("{}{}; ", "-".repeat(depth), cls_name(v)));
    let subs: *mut AnyObject = msg_send![v, subviews];
    let n: usize = msg_send![subs, count];
    for i in 0..n {
        let s: *mut AnyObject = msg_send![subs, objectAtIndex: i];
        walk(s, depth + 1, out);
    }
}

#[derive(Clone, Copy, Debug)]
pub enum MouseKind {
    Move,
    Down,
    Up,
}

/// Queues a synthetic mouse event on this app's own event queue (no global effect, no
/// permissions). `(x, y)` are window-content coordinates, top-left origin, points.
pub fn post_mouse(view: NonNull<c_void>, kind: MouseKind, x: f32, y: f32) {
    unsafe {
        let v: *mut AnyObject = view.as_ptr().cast();
        let w: *mut AnyObject = msg_send![v, window];
        if w.is_null() {
            return;
        }
        let content: *mut AnyObject = msg_send![w, contentView];
        let cframe: CGRect = msg_send![content, frame];
        let loc = CGPoint { x: x as f64, y: cframe.size.h - y as f64 };
        let num: isize = msg_send![w, windowNumber];
        let (ty, clicks, pressure): (usize, isize, f32) = match kind {
            MouseKind::Move => (NS_EVENT_MOUSE_MOVED, 0, 0.0),
            MouseKind::Down => (NS_EVENT_LEFT_MOUSE_DOWN, 1, 1.0),
            MouseKind::Up => (NS_EVENT_LEFT_MOUSE_UP, 1, 0.0),
        };
        let ev: *mut AnyObject = msg_send![
            class(c"NSEvent").unwrap(),
            mouseEventWithType: ty,
            location: loc,
            modifierFlags: 0usize,
            timestamp: 0.0f64,
            windowNumber: num,
            context: ptr::null_mut::<AnyObject>(),
            eventNumber: 0isize,
            clickCount: clicks,
            pressure: pressure
        ];
        let app: *mut AnyObject = msg_send![class(c"NSApplication").unwrap(), sharedApplication];
        let _: () = msg_send![app, postEvent: ev, atStart: Bool::NO];
    }
}
