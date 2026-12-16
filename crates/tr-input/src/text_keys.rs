//! 字元對照成 W3C `KeyboardEvent.code`，給不處理 JSON `text` 的主機（Linux）用。
//!
//! 對照表假設主機是美式鍵盤配置；主機用別的配置時打出來的符號會不一樣。
//! 這張表是本專案自己整理的，還沒有對任何主機實測過。

/// 一個字元對應的實體鍵，以及要不要同時按 Shift
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeyStroke {
    pub code: &'static str,
    pub shift: bool,
}

/// 合成 Shift 時用的鍵
pub const SHIFT_CODE: &str = "ShiftLeft";

const LETTER_CODES: [&str; 26] = [
    "KeyA", "KeyB", "KeyC", "KeyD", "KeyE", "KeyF", "KeyG", "KeyH", "KeyI", "KeyJ", "KeyK", "KeyL", "KeyM",
    "KeyN", "KeyO", "KeyP", "KeyQ", "KeyR", "KeyS", "KeyT", "KeyU", "KeyV", "KeyW", "KeyX", "KeyY", "KeyZ",
];

const DIGIT_CODES: [&str; 10] = [
    "Digit0", "Digit1", "Digit2", "Digit3", "Digit4", "Digit5", "Digit6", "Digit7", "Digit8", "Digit9",
];

/// 數字列加 Shift 打出來的符號，索引就是數字
const SHIFTED_DIGITS: [char; 10] = [')', '!', '@', '#', '$', '%', '^', '&', '*', '('];

/// (不加 Shift 的字元, 加 Shift 的字元, code)
const SYMBOL_KEYS: [(char, char, &str); 11] = [
    ('-', '_', "Minus"),
    ('=', '+', "Equal"),
    ('[', '{', "BracketLeft"),
    (']', '}', "BracketRight"),
    ('\\', '|', "Backslash"),
    (';', ':', "Semicolon"),
    ('\'', '"', "Quote"),
    (',', '<', "Comma"),
    ('.', '>', "Period"),
    ('/', '?', "Slash"),
    ('`', '~', "Backquote"),
];

/// 美式鍵盤上打得出來的 ASCII 字元對照成按鍵；其他字元（含所有非 ASCII）回 `None`
pub fn us_key_for_char(ch: char) -> Option<KeyStroke> {
    let plain = |code| Some(KeyStroke { code, shift: false });
    let shifted = |code| Some(KeyStroke { code, shift: true });
    match ch {
        'a'..='z' => plain(LETTER_CODES[(ch as u8 - b'a') as usize]),
        'A'..='Z' => shifted(LETTER_CODES[(ch as u8 - b'A') as usize]),
        '0'..='9' => plain(DIGIT_CODES[(ch as u8 - b'0') as usize]),
        ' ' => plain("Space"),
        '\n' | '\r' => plain("Enter"),
        '\t' => plain("Tab"),
        _ => {
            if let Some(i) = SHIFTED_DIGITS.iter().position(|&c| c == ch) {
                return shifted(DIGIT_CODES[i]);
            }
            SYMBOL_KEYS.iter().find_map(|&(lower, upper, code)| {
                if ch == lower {
                    plain(code)
                } else if ch == upper {
                    shifted(code)
                } else {
                    None
                }
            })
        }
    }
}

/// 是不是修飾鍵的 code（打字期間要暫時放開的那幾顆）
pub fn is_modifier_code(code: &str) -> bool {
    matches!(
        code,
        "ShiftLeft"
            | "ShiftRight"
            | "ControlLeft"
            | "ControlRight"
            | "AltLeft"
            | "AltRight"
            | "MetaLeft"
            | "MetaRight"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_printable_ascii_character_has_a_key() {
        for b in 0x20u8..=0x7E {
            let ch = b as char;
            assert!(us_key_for_char(ch).is_some(), "no key for {ch:?}");
        }
    }

    #[test]
    fn letters_digits_and_symbols_map_to_the_expected_codes() {
        let key = |ch| us_key_for_char(ch).map(|k| (k.code, k.shift));
        assert_eq!(key('a'), Some(("KeyA", false)));
        assert_eq!(key('Z'), Some(("KeyZ", true)));
        assert_eq!(key('7'), Some(("Digit7", false)));
        assert_eq!(key('&'), Some(("Digit7", true)));
        assert_eq!(key(')'), Some(("Digit0", true)));
        assert_eq!(key('_'), Some(("Minus", true)));
        assert_eq!(key('\\'), Some(("Backslash", false)));
        assert_eq!(key('"'), Some(("Quote", true)));
        assert_eq!(key('~'), Some(("Backquote", true)));
        assert_eq!(key(' '), Some(("Space", false)));
        assert_eq!(key('\n'), Some(("Enter", false)));
        assert_eq!(key('\t'), Some(("Tab", false)));
    }

    #[test]
    fn non_ascii_and_control_characters_have_no_key() {
        for ch in ['測', 'é', '😀', '\u{0}', '\u{7f}', '\u{1b}', '\u{3000}'] {
            assert_eq!(us_key_for_char(ch), None, "{ch:?}");
        }
    }

    #[test]
    fn modifier_codes_are_recognized() {
        assert!(is_modifier_code("ShiftLeft"));
        assert!(is_modifier_code("MetaRight"));
        assert!(!is_modifier_code("KeyA"));
        assert!(!is_modifier_code("CapsLock"));
    }
}
