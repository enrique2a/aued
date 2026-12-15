//! Keys for a column selection (see `aued_core::Block`): Alt+Shift with
//! an arrow starts or grows one anywhere; while one is active, the arrows
//! grow it too (so Ctrl+B and the arrows work where Alt+Shift doesn't get
//! through, as on a phone), typing, Backspace, Delete and Ctrl+V act on
//! every line, Ctrl+C copies it and Esc ends it.

use aued_core::{BlockMove, Buffer};
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

/// What a key did.
#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    /// Not a column key: the editor goes on with it as usual. A plain
    /// move other than the arrows (Home, PgDn…) then calls
    /// `Buffer::block_follow_cursor`.
    NotMine,
    /// Done; the status message is cleared.
    Done,
    /// Ctrl+C: this text is to go on the clipboard. The block has ended.
    Copy(String),
}

/// Handles `key` for a column selection. `clipboard` is what Ctrl+V
/// pastes; while `read_only`, editing keys are left to the editor, which
/// says the document is locked.
pub fn handle_key(
    buffer: &mut Buffer,
    key: &KeyEvent,
    clipboard: &str,
    read_only: bool,
) -> Outcome {
    let mods = key.modifiers;
    let alt_shift = mods.contains(KeyModifiers::ALT | KeyModifiers::SHIFT);
    let ctrl = mods.contains(KeyModifiers::CONTROL);
    let plain = !mods.intersects(KeyModifiers::CONTROL | KeyModifiers::ALT);
    let arrow = match key.code {
        KeyCode::Up => Some(BlockMove::Up),
        KeyCode::Down => Some(BlockMove::Down),
        KeyCode::Left => Some(BlockMove::Left),
        KeyCode::Right => Some(BlockMove::Right),
        _ => None,
    };
    if let (Some(dir), true) = (arrow, alt_shift) {
        buffer.move_block_head(dir);
        return Outcome::Done;
    }
    if buffer.block().is_none() {
        return Outcome::NotMine;
    }
    match key.code {
        _ if arrow.is_some() && plain && !mods.contains(KeyModifiers::SHIFT) => {
            buffer.move_block_head(arrow.unwrap_or(BlockMove::Down));
            Outcome::Done
        }
        KeyCode::Esc => {
            buffer.clear_block();
            Outcome::Done
        }
        KeyCode::Char('c' | 'C') if ctrl => {
            let text = buffer.block_text().unwrap_or_default();
            buffer.clear_block();
            Outcome::Copy(text)
        }
        _ if read_only => Outcome::NotMine,
        KeyCode::Char('v' | 'V') if ctrl && !clipboard.is_empty() => {
            paste(buffer, clipboard);
            Outcome::Done
        }
        KeyCode::Char(c) if plain => {
            buffer.block_insert(&c.to_string());
            Outcome::Done
        }
        KeyCode::Backspace => {
            buffer.block_backspace();
            Outcome::Done
        }
        KeyCode::Delete => {
            buffer.block_delete_forward();
            Outcome::Done
        }
        // Enter breaks the lines: the block ends and Enter goes on.
        KeyCode::Enter => {
            buffer.clear_block();
            Outcome::NotMine
        }
        _ => Outcome::NotMine,
    }
}

/// Pastes `text` into the block: one line on every line, or one line on
/// each when they are as many; any other text ends the block and is
/// pasted at the cursor as usual.
pub fn paste(buffer: &mut Buffer, text: &str) {
    if !buffer.block_insert(text) {
        buffer.clear_block();
        buffer.insert(text);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(code: KeyCode, modifiers: KeyModifiers) -> KeyEvent {
        KeyEvent::new(code, modifiers)
    }

    fn press(buffer: &mut Buffer, code: KeyCode, modifiers: KeyModifiers) -> Outcome {
        handle_key(buffer, &key(code, modifiers), "", false)
    }

    fn buffer(text: &str) -> Buffer {
        let mut buf = Buffer::new();
        buf.insert(text);
        buf.set_cursor(0);
        buf
    }

    const ALT_SHIFT: KeyModifiers = KeyModifiers::ALT.union(KeyModifiers::SHIFT);
    const NONE: KeyModifiers = KeyModifiers::NONE;

    #[test]
    fn alt_shift_arrows_select_and_typing_goes_on_every_line() {
        let mut buf = buffer("abc\nabc\nabc");
        for _ in 0..2 {
            assert_eq!(press(&mut buf, KeyCode::Down, ALT_SHIFT), Outcome::Done);
        }
        assert_eq!(buf.block_bounds(), Some((0, 2, 0, 0)));
        press(&mut buf, KeyCode::Char('-'), NONE);
        press(&mut buf, KeyCode::Char(' '), NONE);
        assert_eq!(buf.text(), "- abc\n- abc\n- abc");
        press(&mut buf, KeyCode::Backspace, NONE);
        assert_eq!(buf.text(), "-abc\n-abc\n-abc");
        press(&mut buf, KeyCode::Delete, NONE);
        assert_eq!(buf.text(), "-bc\n-bc\n-bc");
    }

    #[test]
    fn ctrl_b_then_arrows_select_and_ctrl_c_copies() {
        let mut buf = buffer("abcd\nefgh");
        assert_eq!(press(&mut buf, KeyCode::Right, NONE), Outcome::NotMine);
        buf.toggle_block(); // Ctrl+B, handled by the editor
        press(&mut buf, KeyCode::Down, NONE);
        press(&mut buf, KeyCode::Right, NONE);
        press(&mut buf, KeyCode::Right, NONE);
        assert_eq!(
            press(&mut buf, KeyCode::Char('c'), KeyModifiers::CONTROL),
            Outcome::Copy("ab\nef".to_string())
        );
        assert_eq!(buf.block(), None);
    }

    #[test]
    fn ctrl_v_pastes_into_the_block_or_as_usual() {
        let mut buf = buffer("a\nb");
        press(&mut buf, KeyCode::Down, ALT_SHIFT);
        let ctrl_v = key(KeyCode::Char('v'), KeyModifiers::CONTROL);
        assert_eq!(handle_key(&mut buf, &ctrl_v, "1\n2", false), Outcome::Done);
        assert_eq!(buf.text(), "1a\n2b");

        // Three lines into two: pasted at the cursor.
        press(&mut buf, KeyCode::Up, ALT_SHIFT);
        handle_key(&mut buf, &ctrl_v, "x\ny\nz", false);
        assert_eq!(buf.block(), None);
        assert!(buf.text().contains("x\ny\nz"));
    }

    #[test]
    fn esc_ends_it_and_a_locked_document_is_not_changed() {
        let mut buf = buffer("ab\nab");
        press(&mut buf, KeyCode::Down, ALT_SHIFT);
        let typed = key(KeyCode::Char('x'), NONE);
        assert_eq!(handle_key(&mut buf, &typed, "", true), Outcome::NotMine);
        assert_eq!(buf.text(), "ab\nab");
        assert_eq!(press(&mut buf, KeyCode::Esc, NONE), Outcome::Done);
        assert_eq!(buf.block(), None);
    }

    #[test]
    fn enter_and_other_keys_are_left_to_the_editor() {
        let mut buf = buffer("ab\nab");
        press(&mut buf, KeyCode::Down, ALT_SHIFT);
        assert_eq!(
            press(&mut buf, KeyCode::Char('s'), KeyModifiers::CONTROL),
            Outcome::NotMine
        );
        assert!(buf.block().is_some(), "saving keeps it");
        assert_eq!(press(&mut buf, KeyCode::Enter, NONE), Outcome::NotMine);
        assert_eq!(buf.block(), None);
    }
}
