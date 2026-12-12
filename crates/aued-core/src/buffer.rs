use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use ropey::Rope;
use unicode_normalization::char::{decompose_canonical, is_combining_mark};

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
    Replace {
        at: usize,
        old_text: String,
        new_text: String,
    },
}

/// Lowercases `c` and strips any accent, via canonical decomposition, so
/// search can be case- and accent-insensitive (e.g. "é" folds to "e").
/// One input char always folds to exactly one output char, which keeps
/// match positions simple to map back — text that arrives already
/// decomposed (a base letter followed by a separate combining-mark char,
/// rather than the usual precomposed form) won't fold as cleanly, but that
/// is not how typed or pasted text normally looks.
fn fold_char(c: char) -> char {
    let mut base = c;
    decompose_canonical(c, |decomposed| {
        if base == c && !is_combining_mark(decomposed) {
            base = decomposed;
        }
    });
    base.to_lowercase().next().unwrap_or(base)
}

/// A single open document: its text, cursor and undo/redo history.
pub struct Buffer {
    rope: Rope,
    path: Option<PathBuf>,
    dirty: bool,
    cursor: usize,
    mark: Option<usize>,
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
            mark: None,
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
            mark: None,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
        })
    }

    /// Creates a new, empty, unsaved buffer already associated with `path`,
    /// so a later [`Buffer::save`] writes there without needing `save_as`.
    pub fn new_with_path(path: impl AsRef<Path>) -> Self {
        let mut buffer = Self::new();
        buffer.path = Some(path.as_ref().to_path_buf());
        buffer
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

    /// The cursor's (line, column) position, both 0-based char counts.
    pub fn cursor_line_col(&self) -> (usize, usize) {
        let line = self.rope.char_to_line(self.cursor);
        let line_start = self.rope.line_to_char(line);
        (line, self.cursor - line_start)
    }

    pub fn len_lines(&self) -> usize {
        self.rope.len_lines()
    }

    /// The char index where `line` starts.
    pub fn line_start_char(&self, line: usize) -> usize {
        self.rope.line_to_char(line)
    }

    /// The content of `line`, excluding its line terminator (`\n` or
    /// `\r\n`).
    pub fn line_text(&self, line: usize) -> String {
        self.rope
            .line(line)
            .slice(..self.line_len_chars(line))
            .to_string()
    }

    /// Length of `line` in chars, excluding its line terminator (`\n` or
    /// `\r\n`).
    fn line_len_chars(&self, line: usize) -> usize {
        let slice = self.rope.line(line);
        let mut len = slice.len_chars();
        if len > 0 && slice.char(len - 1) == '\n' {
            len -= 1;
            if len > 0 && slice.char(len - 1) == '\r' {
                len -= 1;
            }
        }
        len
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

    /// Moves the cursor to an arbitrary char position, clamped to the
    /// document's length. Used to jump to a search match.
    pub fn set_cursor(&mut self, pos: usize) {
        self.cursor = pos.min(self.rope.len_chars());
    }

    /// Moves up one line, clamping the column to the target line's length.
    pub fn move_up(&mut self) {
        let (line, col) = self.cursor_line_col();
        let Some(target_line) = line.checked_sub(1) else {
            return;
        };
        let target_start = self.rope.line_to_char(target_line);
        self.cursor = target_start + col.min(self.line_len_chars(target_line));
    }

    /// Moves down one line, clamping the column to the target line's length.
    pub fn move_down(&mut self) {
        let (line, col) = self.cursor_line_col();
        let last_line = self.rope.len_lines().saturating_sub(1);
        if line >= last_line {
            return;
        }
        let target_line = line + 1;
        let target_start = self.rope.line_to_char(target_line);
        self.cursor = target_start + col.min(self.line_len_chars(target_line));
    }

    /// Moves the cursor to the start of the current line.
    pub fn move_line_start(&mut self) {
        let (line, _) = self.cursor_line_col();
        self.cursor = self.rope.line_to_char(line);
    }

    /// Moves the cursor to the end of the current line (before its line
    /// terminator, if any).
    pub fn move_line_end(&mut self) {
        let (line, _) = self.cursor_line_col();
        self.cursor = self.rope.line_to_char(line) + self.line_len_chars(line);
    }

    /// Moves the cursor to the middle of the current line.
    pub fn move_line_middle(&mut self) {
        let (line, _) = self.cursor_line_col();
        let mid = self.line_len_chars(line) / 2;
        self.cursor = self.rope.line_to_char(line) + mid;
    }

    /// Moves the cursor to the very start of the document.
    pub fn move_document_start(&mut self) {
        self.cursor = 0;
    }

    /// Moves the cursor to the very end of the document.
    pub fn move_document_end(&mut self) {
        self.cursor = self.rope.len_chars();
    }

    /// Moves the cursor to the start of `line` (0-based), clamped to the
    /// last line if `line` is out of range.
    pub fn goto_line(&mut self, line: usize) {
        let line = line.min(self.rope.len_lines().saturating_sub(1));
        self.cursor = self.rope.line_to_char(line);
    }

    /// The mark position set by [`Buffer::toggle_mark`], if any.
    pub fn mark(&self) -> Option<usize> {
        self.mark
    }

    /// Sets the mark at the cursor, or clears it if already set.
    pub fn toggle_mark(&mut self) {
        self.mark = if self.mark.is_some() {
            None
        } else {
            Some(self.cursor)
        };
    }

    pub fn clear_mark(&mut self) {
        self.mark = None;
    }

    /// The char range between the mark and the cursor, sorted. `None` if
    /// no mark is set.
    pub fn selection_range(&self) -> Option<(usize, usize)> {
        self.mark.map(|m| (m.min(self.cursor), m.max(self.cursor)))
    }

    /// The text between the mark and the cursor. `None` if no mark is set.
    pub fn selected_text(&self) -> Option<String> {
        self.selection_range()
            .map(|(start, end)| self.rope.slice(start..end).to_string())
    }

    /// The word at (or, if the cursor sits on whitespace/punctuation, the
    /// next word after) the cursor. Word chars are Unicode alphanumerics
    /// plus `_`, so this works for Chinese text too. Doesn't move the
    /// cursor. `None` if there's no word to find.
    pub fn copy_word(&self) -> Option<String> {
        fn is_word_char(c: char) -> bool {
            c.is_alphanumeric() || c == '_'
        }

        let len = self.rope.len_chars();
        let mut start = self.cursor;
        if start >= len {
            return None;
        }
        if is_word_char(self.rope.char(start)) {
            while start > 0 && is_word_char(self.rope.char(start - 1)) {
                start -= 1;
            }
        } else {
            while start < len && !is_word_char(self.rope.char(start)) {
                start += 1;
            }
            if start >= len {
                return None;
            }
        }
        let mut end = start;
        while end < len && is_word_char(self.rope.char(end)) {
            end += 1;
        }
        Some(self.rope.slice(start..end).to_string())
    }

    /// The text of the line `offset` lines away from the cursor's current
    /// line (0 = current, -1 = previous, 1 = next), including its trailing
    /// `\n`. Doesn't move the cursor. `None` if `offset` goes out of range.
    pub fn copy_line(&self, offset: i32) -> Option<String> {
        let (line, _) = self.cursor_line_col();
        let target = line as i32 + offset;
        if target < 0 {
            return None;
        }
        let target = target as usize;
        if target >= self.rope.len_lines() {
            return None;
        }
        Some(format!("{}\n", self.line_text(target)))
    }

    /// All char ranges matching `query`, case- and accent-insensitive.
    /// Empty if `query` is empty or has no matches.
    pub fn find_all(&self, query: &str) -> Vec<(usize, usize)> {
        let needle: Vec<char> = query.chars().map(fold_char).collect();
        if needle.is_empty() {
            return Vec::new();
        }
        let haystack: Vec<char> = self.rope.chars().map(fold_char).collect();
        if needle.len() > haystack.len() {
            return Vec::new();
        }
        (0..=haystack.len() - needle.len())
            .filter(|&start| haystack[start..start + needle.len()] == needle[..])
            .map(|start| (start, start + needle.len()))
            .collect()
    }

    /// Replaces the chars in `start..end` with `replacement`, as a single
    /// undo step. Moves the cursor to just after the replacement. Returns
    /// `false` (doing nothing) if the range is invalid.
    pub fn replace_range(&mut self, start: usize, end: usize, replacement: &str) -> bool {
        if start > end || end > self.rope.len_chars() {
            return false;
        }
        let old_text = self.remove_range(start, end);
        self.rope.insert(start, replacement);
        self.cursor = start + replacement.chars().count();
        self.push_edit(Edit::Replace {
            at: start,
            old_text,
            new_text: replacement.to_string(),
        });
        self.dirty = true;
        true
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
            Edit::Replace {
                at,
                old_text,
                new_text,
            } => {
                let new_len = new_text.chars().count();
                self.rope.remove(*at..*at + new_len);
                self.rope.insert(*at, old_text);
                self.cursor = *at + old_text.chars().count();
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
            Edit::Replace {
                at,
                old_text,
                new_text,
            } => {
                let old_len = old_text.chars().count();
                self.rope.remove(*at..*at + old_len);
                self.rope.insert(*at, new_text);
                self.cursor = *at + new_text.chars().count();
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
    fn set_cursor_clamps_to_document_length() {
        let mut buf = Buffer::new();
        buf.insert("abc");
        buf.set_cursor(1);
        assert_eq!(buf.cursor(), 1);
        buf.set_cursor(1000);
        assert_eq!(buf.cursor(), 3);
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
    fn cursor_line_col_tracks_lines() {
        let mut buf = Buffer::new();
        buf.insert("你好\n世界!\nend");
        assert_eq!(buf.cursor_line_col(), (2, 3)); // after "end"

        buf.move_left(3); // start of "end"
        assert_eq!(buf.cursor_line_col(), (2, 0));
    }

    #[test]
    fn move_up_and_down_clamp_column_to_target_line() {
        let mut buf = Buffer::new();
        buf.insert("你好吗\nhi\n世界"); // lines of 3, 2, 2 chars
                                        // cursor is at the end, line 2 col 2
        assert_eq!(buf.cursor_line_col(), (2, 2));

        buf.move_up(); // line 1 ("hi") is shorter: column clamps to 2
        assert_eq!(buf.cursor_line_col(), (1, 2));

        buf.move_up(); // line 0 ("你好吗") can keep column 2
        assert_eq!(buf.cursor_line_col(), (0, 2));

        buf.move_up(); // already on the first line: no-op
        assert_eq!(buf.cursor_line_col(), (0, 2));

        buf.move_down();
        buf.move_down();
        assert_eq!(buf.cursor_line_col(), (2, 2));

        buf.move_down(); // already on the last line: no-op
        assert_eq!(buf.cursor_line_col(), (2, 2));
    }

    #[test]
    fn line_start_end_and_middle() {
        let mut buf = Buffer::new();
        buf.insert("你好吗世界"); // 5 chars, one line
        buf.move_line_start();
        assert_eq!(buf.cursor(), 0);
        buf.move_line_end();
        assert_eq!(buf.cursor(), 5);
        buf.move_line_middle();
        assert_eq!(buf.cursor(), 2); // 5 / 2 == 2
    }

    #[test]
    fn line_navigation_is_per_line_on_multiline_text() {
        let mut buf = Buffer::new();
        buf.insert("ab\n你好世界\nz");
        buf.move_up(); // land on the middle line, keeping column 1 (end of "z")
        assert_eq!(buf.cursor_line_col(), (1, 1));

        buf.move_line_end();
        assert_eq!(buf.cursor_line_col(), (1, 4)); // end of "你好世界"

        buf.move_line_start();
        assert_eq!(buf.cursor_line_col(), (1, 0));

        buf.move_line_middle();
        assert_eq!(buf.cursor_line_col(), (1, 2));
    }

    #[test]
    fn document_start_and_end() {
        let mut buf = Buffer::new();
        buf.insert("café\n你好\nend");
        buf.move_document_start();
        assert_eq!(buf.cursor(), 0);
        buf.move_document_end();
        assert_eq!(buf.cursor(), buf.len_chars());
    }

    #[test]
    fn line_text_strips_terminators() {
        let mut buf = Buffer::new();
        buf.insert("café\r\n你好\nlast");
        assert_eq!(buf.line_text(0), "café");
        assert_eq!(buf.line_text(1), "你好");
        assert_eq!(buf.line_text(2), "last");
    }

    #[test]
    fn crlf_line_length_excludes_both_terminator_chars() {
        let mut buf = Buffer::new();
        buf.insert("ab\r\nc");
        buf.goto_line(0);
        buf.move_line_end();
        assert_eq!(buf.cursor_line_col(), (0, 2)); // end of "ab", not "ab\r"
    }

    #[test]
    fn goto_line_clamps_out_of_range() {
        let mut buf = Buffer::new();
        buf.insert("a\nb\n你好");
        buf.goto_line(1);
        assert_eq!(buf.cursor_line_col(), (1, 0));
        buf.goto_line(100); // clamp to the last line
        assert_eq!(buf.cursor_line_col(), (2, 0));
    }

    #[test]
    fn mark_and_selection() {
        let mut buf = Buffer::new();
        buf.insert("café 你好 end");
        assert_eq!(buf.mark(), None);
        assert_eq!(buf.selected_text(), None);

        buf.goto_line(0);
        buf.move_right(5); // after "café "
        buf.toggle_mark();
        assert_eq!(buf.mark(), Some(5));

        buf.move_right(2); // over "你好"
        assert_eq!(buf.selection_range(), Some((5, 7)));
        assert_eq!(buf.selected_text(), Some("你好".to_string()));

        buf.toggle_mark(); // cancel
        assert_eq!(buf.mark(), None);
        assert_eq!(buf.selected_text(), None);
    }

    #[test]
    fn selection_range_is_sorted_regardless_of_direction() {
        let mut buf = Buffer::new();
        buf.insert("abcdef");
        buf.move_left(2); // cursor at 4
        buf.toggle_mark(); // mark at 4
        buf.move_left(3); // cursor at 1, before the mark
        assert_eq!(buf.selection_range(), Some((1, 4)));
        assert_eq!(buf.selected_text(), Some("bcd".to_string()));
    }

    #[test]
    fn copy_word_on_or_before_a_word() {
        let mut buf = Buffer::new();
        buf.insert("foo 你好吗 bar");

        buf.goto_line(0);
        buf.move_right(1); // inside "foo"
        assert_eq!(buf.copy_word(), Some("foo".to_string()));

        buf.move_right(2); // on the space after "foo"
        assert_eq!(buf.copy_word(), Some("你好吗".to_string()));
        assert_eq!(buf.cursor(), 3); // copy_word never moves the cursor
    }

    #[test]
    fn copy_word_at_end_of_document_is_none() {
        let mut buf = Buffer::new();
        buf.insert("foo   ");
        assert_eq!(buf.copy_word(), None); // trailing whitespace, nothing after it
    }

    #[test]
    fn copy_line_current_previous_and_next() {
        let mut buf = Buffer::new();
        buf.insert("a\n你好\nz");
        buf.goto_line(1);

        assert_eq!(buf.copy_line(0), Some("你好\n".to_string()));
        assert_eq!(buf.copy_line(-1), Some("a\n".to_string()));
        assert_eq!(buf.copy_line(1), Some("z\n".to_string()));
        assert_eq!(buf.copy_line(-2), None);
        assert_eq!(buf.copy_line(2), None);

        assert_eq!(buf.cursor_line_col(), (1, 0)); // copy_line didn't move the cursor
    }

    #[test]
    fn find_all_is_case_and_accent_insensitive() {
        let mut buf = Buffer::new();
        buf.insert("Café CAFE café 你好 cafe");
        assert_eq!(buf.find_all("cafe").len(), 4);
        assert_eq!(buf.find_all("CAFÉ").len(), 4);
        assert_eq!(buf.find_all("你好"), vec![(15, 17)]);
        assert_eq!(buf.find_all("nope"), Vec::new());
        assert_eq!(buf.find_all(""), Vec::new());
    }

    #[test]
    fn find_all_returns_ranges_in_order() {
        let mut buf = Buffer::new();
        buf.insert("abXabXab");
        assert_eq!(buf.find_all("ab"), vec![(0, 2), (3, 5), (6, 8)]);
    }

    #[test]
    fn replace_range_is_a_single_undo_step() {
        let mut buf = Buffer::new();
        buf.insert("café con leche");
        let matches = buf.find_all("cafe");
        assert_eq!(matches.len(), 1);
        let (start, end) = matches[0];

        assert!(buf.replace_range(start, end, "té"));
        assert_eq!(buf.text(), "té con leche");
        assert_eq!(buf.cursor(), 2);

        assert!(buf.undo());
        assert_eq!(buf.text(), "café con leche"); // fully restored after one undo

        assert!(buf.redo());
        assert_eq!(buf.text(), "té con leche");
        assert!(!buf.redo());
    }

    #[test]
    fn replace_range_rejects_an_invalid_range() {
        let mut buf = Buffer::new();
        buf.insert("short");
        assert!(!buf.replace_range(2, 100, "x"));
        assert!(!buf.replace_range(3, 1, "x"));
        assert_eq!(buf.text(), "short");
    }

    #[test]
    fn new_with_path_saves_without_save_as() {
        let path = temp_path("new_with_path.txt");
        let mut buf = Buffer::new_with_path(&path);
        buf.insert("hello");
        buf.save().expect("save should succeed with a pre-set path");
        assert_eq!(fs::read_to_string(&path).unwrap(), "hello");

        let _ = fs::remove_file(&path);
    }

    #[test]
    fn untitled_buffer_needs_save_as() {
        let mut buf = Buffer::new();
        buf.insert("borrador ñ 你好");
        assert_eq!(buf.path(), None);

        let err = buf.save().expect_err("save without a path should fail");
        assert_eq!(err.kind(), io::ErrorKind::InvalidInput);
        assert!(buf.is_dirty(), "a failed save must keep the buffer dirty");

        let path = temp_path("untitled.txt");
        buf.save_as(&path).expect("save_as should succeed");
        assert!(!buf.is_dirty());
        assert_eq!(buf.path(), Some(path.as_path()));

        // Later saves reuse the adopted path.
        buf.insert("!");
        buf.save().expect("save should now succeed");
        assert_eq!(fs::read_to_string(&path).unwrap(), "borrador ñ 你好!");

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
