//! Pure decisions for dismissal and for when an action may be accepted.
use std::time::Duration;

const DISMISS_GRACE_MARGIN: Duration = Duration::from_millis(10);

/// What to do when the panel reports an activation change.
#[derive(Debug, PartialEq, Eq)]
pub enum Deactivation {
    /// Active: nothing to do.
    Ignore,
    /// Inactive after the grace period: dismiss now.
    Dismiss,
    /// Inactive inside the grace period: dismissal is now pending and will happen after
    /// this long **even if the panel is reactivated meanwhile**. Re-activation does not
    /// cancel a click-away, and no action is accepted while it is pending.
    DismissAfter(Duration),
}

pub fn on_activation_change(active: bool, since_open: Duration, grace: Duration) -> Deactivation {
    if active {
        Deactivation::Ignore
    } else if since_open > grace {
        Deactivation::Dismiss
    } else {
        // Just past the end of the grace period.
        Deactivation::DismissAfter(grace - since_open + DISMISS_GRACE_MARGIN)
    }
}

/// An action is accepted only while the wheel is neither finished nor waiting to be
/// dismissed.
pub fn actions_allowed(finished: bool, dismiss_pending: bool) -> bool {
    !finished && !dismiss_pending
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
    fn click_away_inside_grace_schedules_unconditional_dismissal_after_grace() {
        match on_activation_change(false, Duration::from_millis(100), G) {
            Deactivation::DismissAfter(d) => assert!(Duration::from_millis(100) + d > G),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn click_away_after_grace_dismisses() {
        assert_eq!(on_activation_change(false, Duration::from_millis(401), G), Deactivation::Dismiss);
    }

    #[test]
    fn actions_blocked_while_dismissal_pending_or_finished() {
        assert!(actions_allowed(false, false));
        assert!(!actions_allowed(false, true), "pending dismissal must block actions");
        assert!(!actions_allowed(true, false));
        assert!(!actions_allowed(true, true));
    }
}
