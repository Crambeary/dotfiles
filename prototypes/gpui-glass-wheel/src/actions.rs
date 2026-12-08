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
