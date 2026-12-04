use super::Backdrop;
use crate::actions::KeyStep;
use std::ffi::c_void;
use std::ptr::NonNull;

pub fn cursor_location() -> Option<(f32, f32)> { None }
pub fn make_backdrop(_prefer: Backdrop, _diameter: f32) -> Option<(NonNull<c_void>, Backdrop)> { None }
pub fn set_backdrop_geometry(_view: NonNull<c_void>, _kind: Backdrop, _diameter: f32) {}
pub fn set_window_alpha(_view: NonNull<c_void>, _alpha: f32) {}
pub fn frontmost_pid() -> Option<i32> { None }
pub fn own_pid() -> i32 { std::process::id() as i32 }
pub fn post_steps_blocking(_steps: &[KeyStep], _gap_ms: u64) {}
pub fn describe_window(_view: NonNull<c_void>) -> Vec<(String, String)> { Vec::new() }
pub fn post_mouse(_view: NonNull<c_void>, _kind: MouseKind, _x: f32, _y: f32) {}
#[derive(Clone, Copy, Debug)]
pub enum MouseKind { Move, Down, Up }
pub fn set_accepts_mouse_moved(_view: NonNull<c_void>) {}
pub fn display_global_bounds(_id: u64) -> Option<(f32, f32, f32, f32)> { None }
pub unsafe fn release_created(_view: NonNull<c_void>) {}
pub fn retain_count(_view: NonNull<c_void>) -> usize { 0 }
