//! Wheel geometry and hit testing, in points, y-down, relative to the wheel centre.
use crate::actions::ActionId;

/// Outer radius of the glass disc.
pub const OUTER_RADIUS: f32 = 146.0;
/// Radius of the central close hub.
pub const HUB_RADIUS: f32 = 34.0;
/// Window edge length. The disc is centred in it with a small margin.
pub const WINDOW_SIZE: f32 = 300.0;
const LABEL_RADIAL_OFFSET: f32 = 4.0;
const SECTOR_DEGREES: f32 = 90.0;
const TOP_LEFT_START_DEGREES: f32 = 180.0;
const TOP_RIGHT_START_DEGREES: f32 = 270.0;
const BOTTOM_RIGHT_START_DEGREES: f32 = 0.0;
const BOTTOM_LEFT_START_DEGREES: f32 = 90.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Target {
    Action(ActionId),
    Close,
}

/// Which target a point (relative to the centre) is over; `None` outside the disc.
/// Quadrants match the Hammerspoon menu: Spokenly top-left, Quick send top-right,
/// Cancel bottom-left, TextSniper bottom-right.
pub fn hit_test(dx: f32, dy: f32) -> Option<Target> {
    let r = dx.hypot(dy);
    if r > OUTER_RADIUS {
        return None;
    }
    if r <= HUB_RADIUS {
        return Some(Target::Close);
    }
    Some(Target::Action(match (dx < 0.0, dy < 0.0) {
        (true, true) => ActionId::Spokenly,
        (false, true) => ActionId::QuickSend,
        (true, false) => ActionId::Cancel,
        (false, false) => ActionId::TextSniper,
    }))
}

/// Quadrant bounds in degrees, y-down (0 = east, increasing clockwise), shrunk by
/// `gap` on each side so neighbouring sectors show a seam.
pub fn sector_angles(id: ActionId, gap: f32) -> (f32, f32) {
    let start = match id {
        ActionId::Spokenly => TOP_LEFT_START_DEGREES,
        ActionId::QuickSend => TOP_RIGHT_START_DEGREES,
        ActionId::TextSniper => BOTTOM_RIGHT_START_DEGREES,
        ActionId::Cancel => BOTTOM_LEFT_START_DEGREES,
    };
    (start + gap, start + SECTOR_DEGREES - gap)
}

/// Centre of a sector's label, at the radial midpoint of the ring.
pub fn label_center(id: ActionId) -> (f32, f32) {
    let (a, b) = sector_angles(id, 0.0);
    let mid = ((a + b) / 2.0).to_radians();
    let r = (HUB_RADIUS + OUTER_RADIUS) / 2.0 + LABEL_RADIAL_OFFSET;
    (r * mid.cos(), r * mid.sin())
}

/// Ease-out cubic, clamped.
pub fn ease_out(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    1.0 - (1.0 - t).powi(3)
}

/// Open-animation progress for `elapsed_ms`, 0..=1.
pub fn open_progress(elapsed_ms: f32, duration_ms: f32) -> f32 {
    ease_out(elapsed_ms / duration_ms)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hit_test_regions() {
        assert_eq!(hit_test(0.0, 0.0), Some(Target::Close));
        assert_eq!(hit_test(HUB_RADIUS, 0.0), Some(Target::Close));
        assert_eq!(hit_test(-80.0, -80.0), Some(Target::Action(ActionId::Spokenly)));
        assert_eq!(hit_test(80.0, -80.0), Some(Target::Action(ActionId::QuickSend)));
        assert_eq!(hit_test(-80.0, 80.0), Some(Target::Action(ActionId::Cancel)));
        assert_eq!(hit_test(80.0, 80.0), Some(Target::Action(ActionId::TextSniper)));
        assert!(matches!(hit_test(HUB_RADIUS + 1.0, 0.1), Some(Target::Action(_))));
        assert_eq!(hit_test(OUTER_RADIUS + 1.0, 0.0), None);
        assert_eq!(hit_test(110.0, 110.0), None);
    }

    #[test]
    fn label_centers_lie_in_their_own_sector() {
        for id in ActionId::ALL {
            let (x, y) = label_center(id);
            assert_eq!(hit_test(x, y), Some(Target::Action(id)), "{id:?}");
        }
    }

    #[test]
    fn sector_angles_cover_distinct_quadrants_with_gap() {
        const ANGLE_TOLERANCE_DEGREES: f32 = 1e-4;
        let mut spans: Vec<_> = ActionId::ALL.iter().map(|&id| sector_angles(id, 3.0)).collect();
        spans.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap());
        for pair in spans.windows(2) {
            assert!((pair[1].0 - pair[0].1 - 6.0).abs() < ANGLE_TOLERANCE_DEGREES, "{pair:?}");
        }
        assert!((spans[0].0 + 360.0 - spans[3].1 - 6.0).abs() < ANGLE_TOLERANCE_DEGREES);
    }

    #[test]
    fn easing_is_monotone_and_clamped() {
        assert_eq!(open_progress(-5.0, 140.0), 0.0);
        assert_eq!(open_progress(500.0, 140.0), 1.0);
        let mut last = 0.0;
        for ms in 0..=140 {
            let p = open_progress(ms as f32, 140.0);
            assert!(p >= last);
            last = p;
        }
    }
}
