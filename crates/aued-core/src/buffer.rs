use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use ropey::Rope;

/// A recorded change, kept so it can be inverted for undo/redo.
///
/// `cursor_before` is the cursor position to restore on undo. It can't be
/// derived from `at`/`text` alone: a backward delete (Backspace) leaves the
/// cursor before the removed range, while a forward delete (Delete key)
/// leaves it after — both at `at`, but `cursor_before` differs.
enum Edit {
    Insert {
        at: usize,
        text: String,
    },
    Delete {
        at: usize,
        text: String,
        cursor_before: usize,
    },
}

/// A single open document: its text, cursor and undo/redo history.
pub struct Buffer {
    rope: Rope,
    path: Option<PathBuf>,
    dirty: bool,
    cursor: usize,
    undo_stack: Vec<Edit>,
    redo_stack: Vec<Edit>,
}

impl Buffer {
    /// Creates a new, empty, unsaved buffer.
    pub fn new() -> Self {
        Self {
            rope: Rope::new(),
            path: None,
            dirty: false,
            cursor: 0,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
        }
    }

    /// Reads a UTF-8 file from disk into a new buffer.
    pub fn open(path: impl AsRef<Path>) -> io::Result<Self> {
        let path = path.as_ref();
        let text = fs::read_to_string(path)?;
        Ok(Self {
            rope: Rope::from_str(&text),
            path: Some(path.to_path_buf()),
            dirty: false,
            cursor: 0,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
        })
    }

    /// Writes the buffer to its associated path.
    ///
    /// Fails with [`io::ErrorKind::InvalidInput`] if the buffer has no path
    /// yet; use [`Buffer::save_as`] for that.
    pub fn save(&mut self) -> io::Result<()> {
        let path = self.path.clone().ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                "buffer has no associated path; use save_as",
            )
        })?;
        self.save_as(path)
    }

    /// Writes the buffer to `path` and adopts it as the buffer's path.
    pub fn save_as(&mut self, path: impl AsRef<Path>) -> io::Result<()> {
        let path = path.as_ref();
        fs::write(path, self.rope.to_string())?;
        self.path = Some(path.to_path_buf());
        self.dirty = false;
        Ok(())
    }

    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    pub fn is_dirty(&self) -> bool {
        self.dirty
    }

    /// Cursor position as a char index into the buffer.
    pub fn cursor(&self) -> usize {
        self.cursor
    }

    pub fn len_chars(&self) -> usize {
        self.rope.len_chars()
    }

    pub fn text(&self) -> String {
        self.rope.to_string()
    }

    /// Inserts `text` at the cursor and advances the cursor past it.
    pub fn insert(&mut self, text: &str) {
        if text.is_empty() {
            return;
        }
        let at = self.cursor;
        self.rope.insert(at, text);
        self.cursor = at + text.chars().count();
        self.push_edit(Edit::Insert {
            at,
            text: text.to_string(),
        });
        self.dirty = true;
    }

    /// Deletes up to `count` chars before the cursor (Backspace semantics).
    pub fn delete_backward(&mut self, count: usize) {
        let cursor_before = self.cursor;
        let at = self.cursor.saturating_sub(count);
        if at == cursor_before {
            return;
        }
        let removed = self.remove_range(at, cursor_before);
        self.cursor = at;
        self.push_edit(Edit::Delete {
            at,
            text: removed,
            cursor_before,
        });
        self.dirty = true;
    }

    /// Deletes up to `count` chars after the cursor (Delete key semantics).
    pub fn delete_forward(&mut self, count: usize) {
        let cursor_before = self.cursor;
        let at = self.cursor;
        let end = (at + count).min(self.rope.len_chars());
        if end == at {
            return;
        }
        let removed = self.remove_range(at, end);
        self.push_edit(Edit::Delete {
            at,
            text: removed,
            cursor_before,
        });
        self.dirty = true;
    }

    fn remove_range(&mut self, start: usize, end: usize) -> String {
        let removed = self.rope.slice(start..end).to_string();
        self.rope.remove(start..end);
        removed
    }

    fn push_edit(&mut self, edit: Edit) {
        self.undo_stack.push(edit);
        self.redo_stack.clear();
    }

    pub fn move_left(&mut self, count: usize) {
        self.cursor = self.cursor.saturating_sub(count);
    }

    pub fn move_right(&mut self, count: usize) {
        self.cursor = (self.cursor + count).min(self.rope.len_chars());
    }

    /// Reverts the last edit. Returns `false` if there was nothing to undo.
    pub fn undo(&mut self) -> bool {
        let Some(edit) = self.undo_stack.pop() else {
            return false;
        };
        match &edit {
            Edit::Insert { at, text } => {
                let len = text.chars().count();
                self.rope.remove(*at..*at + len);
                self.cursor = *at;
            }
            Edit::Delete {
                at,
                text,
                cursor_before,
            } => {
                self.rope.insert(*at, text);
                self.cursor = *cursor_before;
            }
        }
        self.redo_stack.push(edit);
        self.dirty = true;
        true
    }

    /// Reapplies the last undone edit. Returns `false` if there was nothing
    /// to redo.
    pub fn redo(&mut self) -> bool {
        let Some(edit) = self.redo_stack.pop() else {
            return false;
        };
        match &edit {
            Edit::Insert { at, text } => {
                self.rope.insert(*at, text);
                self.cursor = *at + text.chars().count();
            }
            Edit::Delete { at, text, .. } => {
                let len = text.chars().count();
                self.rope.remove(*at..*at + len);
                self.cursor = *at;
            }
        }
        self.undo_stack.push(edit);
        self.dirty = true;
        true
    }
}

impl Default for Buffer {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU32, Ordering};

    static COUNTER: AtomicU32 = AtomicU32::new(0);

    fn temp_path(name: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        std::env::temp_dir().join(format!("aued_core_test_{}_{n}_{name}", std::process::id()))
    }

    #[test]
    fn insert_and_undo_redo() {
        let mut buf = Buffer::new();
        buf.insert("café ñ 你好 🙂");
        assert_eq!(buf.text(), "café ñ 你好 🙂");
        assert_eq!(buf.cursor(), buf.len_chars());

        assert!(buf.undo());
        assert_eq!(buf.text(), "");
        assert_eq!(buf.cursor(), 0);

        assert!(buf.redo());
        assert_eq!(buf.text(), "café ñ 你好 🙂");
        assert!(!buf.redo());
    }

    #[test]
    fn delete_backward_and_undo() {
        let mut buf = Buffer::new();
        buf.insert("niño");
        buf.delete_backward(1); // removes the trailing 'o'
        assert_eq!(buf.text(), "niñ");
        assert_eq!(buf.cursor(), 3);

        assert!(buf.undo());
        assert_eq!(buf.text(), "niño");
        assert_eq!(buf.cursor(), 4);
    }

    #[test]
    fn delete_forward_and_undo() {
        let mut buf = Buffer::new();
        buf.insert("你好");
        buf.move_left(2);
        buf.delete_forward(1); // removes '你'
        assert_eq!(buf.text(), "好");

        assert!(buf.undo());
        assert_eq!(buf.text(), "你好");
        assert_eq!(buf.cursor(), 0); // cursor returns to where it was before the delete
    }

    #[test]
    fn cursor_bounds() {
        let mut buf = Buffer::new();
        buf.insert("ab");
        buf.move_left(100);
        assert_eq!(buf.cursor(), 0);
        buf.move_right(100);
        assert_eq!(buf.cursor(), 2);
    }

    #[test]
    fn save_and_reopen_round_trip() {
        let path = temp_path("roundtrip.txt");
        let mut buf = Buffer::new();
        buf.insert("café niño 你好 🙂\nsecond line");
        buf.save_as(&path).expect("save_as should succeed");
        assert!(!buf.is_dirty());
        assert_eq!(buf.path(), Some(path.as_path()));

        let reopened = Buffer::open(&path).expect("open should succeed");
        assert_eq!(reopened.text(), "café niño 你好 🙂\nsecond line");

        let _ = fs::remove_file(&path);
    }

    #[test]
    fn delete_backward_at_start_is_noop() {
        let mut buf = Buffer::new();
        buf.insert("a");
        buf.move_left(1);
        buf.delete_backward(1);
        assert_eq!(buf.text(), "a");
    }
}
