//! Platform bridge. Only macOS has an implementation; other platforms get inert
//! stubs so the crate (and its pure tests) still compile.
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
pub use macos::*;

#[cfg(not(target_os = "macos"))]
mod stub;
#[cfg(not(target_os = "macos"))]
pub use stub::*;

/// What actually backs the wheel disc. Reported at runtime so a fallback is never
/// mistaken for glass.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Backdrop {
    /// Genuine `NSGlassEffectView` (macOS 26+).
    Glass,
    /// `NSVisualEffectView` HUD blur (older macOS, or `--backdrop blur`).
    Blur,
    /// No native view: a translucent GPUI disc.
    Plain,
}
