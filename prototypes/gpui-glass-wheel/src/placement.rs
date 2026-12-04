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
