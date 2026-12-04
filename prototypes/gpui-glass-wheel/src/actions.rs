//! The four wheel actions and the key chords they emit, as a pure plan.

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ActionId {
    Spokenly,
    QuickSend,
    Cancel,
    TextSniper,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Modifier {
    Cmd,
    Alt,
    Shift,
}

impl Modifier {
    /// macOS virtual key code (left-hand modifier).
    pub fn keycode(self) -> u16 {
        match self {
            Modifier::Cmd => 55,
            Modifier::Shift => 56,
            Modifier::Alt => 58,
        }
    }
    /// CGEventFlags mask.
    pub fn flag(self) -> u64 {
        match self {
            Modifier::Cmd => 0x0010_0000,
            Modifier::Alt => 0x0008_0000,
            Modifier::Shift => 0x0002_0000,
        }
    }
}

pub struct ActionSpec {
    pub title: &'static str,
    pub subtitle: &'static str,
    /// Human-readable chord, for dry-run output.
    pub chord_label: &'static str,
    pub modifiers: &'static [Modifier],
    /// macOS virtual key code.
    pub keycode: u16,
}

impl ActionId {
    pub const ALL: [ActionId; 4] = [
        ActionId::Spokenly,
        ActionId::QuickSend,
        ActionId::Cancel,
        ActionId::TextSniper,
    ];

    /// Stable id on the launcher protocol (`event=choose id=<wire>`).
    pub fn wire(self) -> &'static str {
        match self {
            ActionId::Spokenly => "spokenly",
            ActionId::QuickSend => "quicksend",
            ActionId::Cancel => "cancel",
            ActionId::TextSniper => "textsniper",
        }
    }

    /// Strict inverse of `wire`: exact lowercase match only.
    pub fn from_wire(s: &str) -> Option<ActionId> {
        ActionId::ALL.into_iter().find(|id| id.wire() == s)
    }

    pub fn spec(self) -> ActionSpec {
        match self {
            ActionId::Spokenly => ActionSpec {
                title: "Spokenly",
                subtitle: "Start / stop",
                chord_label: "Cmd-Option-Shift-D",
                modifiers: &[Modifier::Cmd, Modifier::Alt, Modifier::Shift],
                keycode: 2, // kVK_ANSI_D
            },
            ActionId::QuickSend => ActionSpec {
                title: "Quick send",
                subtitle: "Stop + Enter",
                chord_label: "Return",
                modifiers: &[],
                keycode: 36, // kVK_Return
            },
            ActionId::Cancel => ActionSpec {
                title: "Cancel",
                subtitle: "Discard speech",
                chord_label: "Escape",
                modifiers: &[],
                keycode: 53, // kVK_Escape
            },
            ActionId::TextSniper => ActionSpec {
                title: "TextSniper",
                subtitle: "Capture text",
                chord_label: "Cmd-Shift-2",
                modifiers: &[Modifier::Cmd, Modifier::Shift],
                keycode: 19, // kVK_ANSI_2
            },
        }
    }
}

/// One synthetic keyboard event: key, direction, and the modifier flags in effect
/// after the event.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct KeyStep {
    pub keycode: u16,
    pub down: bool,
    pub flags: u64,
}

/// Modifiers down in order, key down/up carrying every flag, modifiers up in reverse,
/// matching the Hammerspoon `typeChord`.
pub fn chord_steps(modifiers: &[Modifier], keycode: u16) -> Vec<KeyStep> {
    let mut steps = Vec::with_capacity(modifiers.len() * 2 + 2);
    let mut flags = 0u64;
    for m in modifiers {
        flags |= m.flag();
        steps.push(KeyStep { keycode: m.keycode(), down: true, flags });
    }
    steps.push(KeyStep { keycode, down: true, flags });
    steps.push(KeyStep { keycode, down: false, flags });
    for m in modifiers.iter().rev() {
        flags &= !m.flag();
        steps.push(KeyStep { keycode: m.keycode(), down: false, flags });
    }
    steps
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_action_chord_is_balanced_and_ends_with_no_modifiers() {
        for id in ActionId::ALL {
            let s = id.spec();
            let steps = chord_steps(s.modifiers, s.keycode);
            assert_eq!(steps.len(), s.modifiers.len() * 2 + 2);
            for key in steps.iter().map(|s| s.keycode) {
                let downs = steps.iter().filter(|s| s.keycode == key && s.down).count();
                let ups = steps.iter().filter(|s| s.keycode == key && !s.down).count();
                assert_eq!(downs, ups, "{id:?} key {key}");
            }
            assert_eq!(steps.last().unwrap().flags, 0, "{id:?} leaves modifiers held");
        }
    }

    #[test]
    fn wire_ids_round_trip_and_reject_everything_else() {
        for id in ActionId::ALL {
            assert_eq!(ActionId::from_wire(id.wire()), Some(id));
        }
        for bad in ["", "Spokenly", "spokenly ", " cancel", "quick-send", "enter", "cancel\n"] {
            assert_eq!(ActionId::from_wire(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn spokenly_chord_is_exact() {
        let s = ActionId::Spokenly.spec();
        let steps = chord_steps(s.modifiers, s.keycode);
        let cmd = Modifier::Cmd.flag();
        let all = cmd | Modifier::Alt.flag() | Modifier::Shift.flag();
        let expected = [
            (55, true, cmd),
            (58, true, cmd | Modifier::Alt.flag()),
            (56, true, all),
            (2, true, all),
            (2, false, all),
            (56, false, cmd | Modifier::Alt.flag()),
            (58, false, cmd),
            (55, false, 0),
        ];
        let got: Vec<_> = steps.iter().map(|s| (s.keycode, s.down, s.flags)).collect();
        assert_eq!(got, expected);
    }

    #[test]
    fn bare_keys_have_no_flags() {
        for id in [ActionId::QuickSend, ActionId::Cancel] {
            let s = id.spec();
            let steps = chord_steps(s.modifiers, s.keycode);
            assert_eq!(steps.len(), 2);
            assert!(steps.iter().all(|s| s.flags == 0));
        }
    }
}
