//! The four wheel actions: their labels and their ids on the launcher protocol.
//! The chords themselves are posted by the Hammerspoon launcher
//! (`dot_hammerspoon/glass_wheel.lua`, `M.ACTIONS`); this crate never sends keys.

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ActionId {
    Spokenly,
    QuickSend,
    Cancel,
    TextSniper,
}

pub struct ActionSpec {
    pub title: &'static str,
    pub subtitle: &'static str,
    /// Human-readable chord, for dry-run output.
    pub chord_label: &'static str,
}

impl ActionId {
    pub const ALL: [ActionId; 4] = [
        ActionId::Spokenly,
        ActionId::QuickSend,
        ActionId::Cancel,
        ActionId::TextSniper,
    ];

    /// Stable id on the launcher protocol (`event=result id=<wire>`).
    pub fn wire(self) -> &'static str {
        match self {
            ActionId::Spokenly => "spokenly",
            ActionId::QuickSend => "quicksend",
            ActionId::Cancel => "cancel",
            ActionId::TextSniper => "textsniper",
        }
    }

    pub fn spec(self) -> ActionSpec {
        match self {
            ActionId::Spokenly => ActionSpec {
                title: "Spokenly",
                subtitle: "Start / stop",
                chord_label: "Cmd-Option-Shift-D",
            },
            ActionId::QuickSend => ActionSpec {
                title: "Quick send",
                subtitle: "Stop + Enter",
                chord_label: "Return",
            },
            ActionId::Cancel => ActionSpec {
                title: "Cancel",
                subtitle: "Discard speech",
                chord_label: "Escape",
            },
            ActionId::TextSniper => ActionSpec {
                title: "TextSniper",
                subtitle: "Capture text",
                chord_label: "Cmd-Shift-2",
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LAUNCHER: &str = include_str!("../../../dot_hammerspoon/glass_wheel.lua");

    /// Ids the launcher will deliver: the keys of its `M.ACTIONS` table.
    fn launcher_whitelist() -> Vec<&'static str> {
        let table = LAUNCHER.split_once("M.ACTIONS = {").expect("launcher defines M.ACTIONS").1;
        let table = table.split_once("\n}").expect("M.ACTIONS is closed").0;
        table
            .lines()
            .filter_map(|line| line.trim().split_once(" = {").map(|(key, _)| key))
            .collect()
    }

    /// A wheel choice the launcher does not whitelist is rejected as an "unexpected message",
    /// so the action silently stops working. The launcher only parses `id=(%l+)`.
    #[test]
    fn every_wheel_action_is_deliverable_by_the_launcher() {
        let whitelist = launcher_whitelist();
        assert_eq!(whitelist.len(), ActionId::ALL.len(), "launcher actions: {whitelist:?}");
        for id in ActionId::ALL {
            let wire = id.wire();
            assert!(wire.chars().all(|c| c.is_ascii_lowercase()), "{wire:?} fails the launcher's id grammar");
            assert!(whitelist.contains(&wire), "{wire:?} not in launcher actions {whitelist:?}");
        }
    }
}
