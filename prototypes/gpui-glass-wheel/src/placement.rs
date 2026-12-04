//! Place the wheel window near the cursor, clamped inside the display under it.

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub fn contains(&self, px: f32, py: f32) -> bool {
        px >= self.x && px < self.x + self.w && py >= self.y && py < self.y + self.h
    }
}

/// Global rectangles for GPUI displays. GPUI reports every display at origin (0, 0), so
/// the true origin comes from `global_bounds` (CG space, same space as the cursor).
/// When the lookup fails the display keeps its GPUI size at the origin, which is only
/// right for the primary display.
pub fn global_rects(
    displays: &[(u64, (f32, f32))],
    global_bounds: impl Fn(u64) -> Option<(f32, f32, f32, f32)>,
) -> Vec<Rect> {
    displays
        .iter()
        .map(|&(id, (w, h))| match global_bounds(id) {
            Some((x, y, w, h)) => Rect { x, y, w, h },
            None => Rect { x: 0.0, y: 0.0, w, h },
        })
        .collect()
}

/// Returns `(display index, window origin relative to that display's origin)`.
/// The wheel is centred on the cursor, then clamped so it stays fully on-screen.
/// A cursor outside every display falls back to display 0.
pub fn place(cursor: (f32, f32), displays: &[Rect], size: f32) -> Option<(usize, (f32, f32))> {
    let idx = displays
        .iter()
        .position(|d| d.contains(cursor.0, cursor.1))
        .or(if displays.is_empty() { None } else { Some(0) })?;
    let d = displays[idx];
    let x = (cursor.0 - size / 2.0).clamp(d.x, (d.x + d.w - size).max(d.x));
    let y = (cursor.1 - size / 2.0).clamp(d.y, (d.y + d.h - size).max(d.y));
    Some((idx, (x - d.x, y - d.y)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gpui_zero_origins_would_misplace_a_secondary_display_but_global_rects_do_not() {
        // Two displays as GPUI reports them: both at the origin.
        let gpui = [(1u64, (1512.0, 982.0)), (2u64, (1920.0, 1080.0))];
        let naive: Vec<Rect> = gpui.iter().map(|&(_, (w, h))| Rect { x: 0.0, y: 0.0, w, h }).collect();
        // Cursor on the secondary display, which sits to the right of the main one.
        let cursor = (1512.0 + 500.0, 400.0);
        // Naive: the cursor matches display 0 (first rect containing it is none; falls back to 0).
        assert_eq!(place(cursor, &naive, 300.0).unwrap().0, 0);

        let lookup = |id| match id {
            1 => Some((0.0, 0.0, 1512.0, 982.0)),
            2 => Some((1512.0, 0.0, 1920.0, 1080.0)),
            _ => None,
        };
        let rects = global_rects(&gpui, lookup);
        let (idx, (x, y)) = place(cursor, &rects, 300.0).unwrap();
        assert_eq!(idx, 1);
        // Origin is display-relative: global (2012-150) minus display x 1512.
        assert_eq!((x, y), (350.0, 250.0));
    }

    #[test]
    fn left_display_with_negative_origin_is_selected_and_made_relative() {
        let gpui = [(1u64, (1512.0, 982.0)), (2u64, (1920.0, 1080.0))];
        let lookup = |id| match id {
            1 => Some((0.0, 0.0, 1512.0, 982.0)),
            2 => Some((-1920.0, -200.0, 1920.0, 1080.0)),
            _ => None,
        };
        let rects = global_rects(&gpui, lookup);
        let (idx, (x, y)) = place((-1000.0, -150.0), &rects, 300.0).unwrap();
        assert_eq!(idx, 1);
        // y is clamped to the display top (-200), so relative y = 0.
        assert_eq!((x, y), (770.0, 0.0));
    }

    #[test]
    fn failed_lookup_falls_back_to_gpui_size_at_origin() {
        let rects = global_rects(&[(9, (800.0, 600.0))], |_| None);
        assert_eq!(rects, vec![Rect { x: 0.0, y: 0.0, w: 800.0, h: 600.0 }]);
    }

    const MAIN: Rect = Rect { x: 0.0, y: 0.0, w: 1512.0, h: 982.0 };
    // A display left of and above the main one, as with a secondary monitor.
    const LEFT: Rect = Rect { x: -1920.0, y: -200.0, w: 1920.0, h: 1080.0 };

    #[test]
    fn centred_on_cursor_when_there_is_room() {
        assert_eq!(place((700.0, 500.0), &[MAIN], 300.0), Some((0, (550.0, 350.0))));
    }

    #[test]
    fn clamped_at_every_edge() {
        assert_eq!(place((5.0, 5.0), &[MAIN], 300.0), Some((0, (0.0, 0.0))));
        assert_eq!(
            place((1510.0, 980.0), &[MAIN], 300.0),
            Some((0, (1212.0, 682.0)))
        );
    }

    #[test]
    fn origin_is_relative_to_the_display_under_the_cursor() {
        let (i, (x, y)) = place((-1000.0, 100.0), &[MAIN, LEFT], 300.0).unwrap();
        assert_eq!(i, 1);
        assert_eq!((x, y), (-1000.0 - 150.0 + 1920.0, 100.0 - 150.0 + 200.0));
        // Clamped at that display's left edge.
        let (_, (x, _)) = place((-1915.0, 100.0), &[MAIN, LEFT], 300.0).unwrap();
        assert_eq!(x, 0.0);
    }

    #[test]
    fn stray_cursor_falls_back_to_first_display_and_empty_is_none() {
        assert_eq!(place((9999.0, 9999.0), &[MAIN], 300.0).map(|p| p.0), Some(0));
        assert_eq!(place((0.0, 0.0), &[], 300.0), None);
    }
}
