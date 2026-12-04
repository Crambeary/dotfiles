//! Pure decisions that keep a live chord from reaching the wrong app and keep a
//! click-away from being lost during the opening grace period.
use std::time::Duration;

/// What to do when the panel reports it is not active.
#[derive(Debug, PartialEq, Eq)]
pub enum Deactivation {
    /// Still active: nothing to do.
    Ignore,
    /// Inactive after the grace period: dismiss now.
    Dismiss,
    /// Inactive inside the grace period (may be AppKit activation churn): look again
    /// after this long instead of dropping the signal.
    Recheck(Duration),
}

pub fn on_activation_change(active: bool, since_open: Duration, grace: Duration) -> Deactivation {
    if active {
        Deactivation::Ignore
    } else if since_open > grace {
        Deactivation::Dismiss
    } else {
        // Just past the end of the grace period, so the recheck always dismisses.
        Deactivation::Recheck(grace - since_open + Duration::from_millis(10))
    }
}

/// A live chord is emitted only while the app that was frontmost when the wheel opened
/// is still frontmost. Unknown on either side, or the wheel's own process taking focus,
/// means skip: emitting into a different app is worse than dropping the action.
pub fn may_emit(expected_front: Option<i32>, current_front: Option<i32>, own_pid: i32) -> bool {
    match (expected_front, current_front) {
        (Some(e), Some(c)) => e == c && c != own_pid,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const G: Duration = Duration::from_millis(400);

    #[test]
    fn active_is_ignored_at_any_time() {
        assert_eq!(on_activation_change(true, Duration::ZERO, G), Deactivation::Ignore);
        assert_eq!(on_activation_change(true, Duration::from_secs(5), G), Deactivation::Ignore);
    }

    #[test]
    fn click_away_inside_grace_is_rechecked_not_lost() {
        match on_activation_change(false, Duration::from_millis(100), G) {
            Deactivation::Recheck(d) => {
                // The recheck lands after the grace period has ended.
                assert!(Duration::from_millis(100) + d > G);
            }
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn click_away_after_grace_dismisses() {
        assert_eq!(on_activation_change(false, Duration::from_millis(401), G), Deactivation::Dismiss);
    }

    #[test]
    fn emit_only_when_original_app_still_frontmost() {
        assert!(may_emit(Some(10), Some(10), 99));
        assert!(!may_emit(Some(10), Some(11), 99), "focus moved to another app");
        assert!(!may_emit(Some(10), Some(99), 99), "focus is on the wheel itself");
        assert!(!may_emit(Some(99), Some(99), 99), "wheel was opened over itself");
        assert!(!may_emit(None, Some(10), 99), "unknown original app");
        assert!(!may_emit(Some(10), None, 99), "unknown current app");
    }
}
