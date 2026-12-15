//! Whole-line edits: duplicating and deleting the cursor's line, or the
//! lines a selection or column selection covers.

use super::{Block, Buffer, Edit};

impl Buffer {
    /// The first and last line the edit acts on: those of the column
    /// selection, else those the selection covers (one ending at the start
    /// of a line doesn't reach that line), else the cursor's line.
    fn edit_lines(&self) -> (usize, usize) {
        if let Some((top, bottom, _, _)) = self.block_bounds() {
            return (top, bottom);
        }
        let line_of = |pos: usize| self.rope.char_to_line(pos);
        match self.selection_range() {
            Some((start, end)) if start < end => (line_of(start), line_of(end - 1)),
            _ => {
                let line = line_of(self.cursor);
                (line, line)
            }
        }
    }

    /// Where `line`'s text ends, before its line break.
    fn line_content_end(&self, line: usize) -> usize {
        self.rope.line_to_char(line) + self.line_len_chars(line)
    }

    /// The line break `line` ends with: `\n`, `\r\n`, or `None` on the
    /// last line.
    fn line_break(&self, line: usize) -> Option<&'static str> {
        let after = self.line_content_end(line);
        let next = if line + 1 < self.rope.len_lines() {
            self.rope.line_to_char(line + 1)
        } else {
            self.rope.len_chars()
        };
        match next - after {
            0 => None,
            1 => Some("\n"),
            _ => Some("\r\n"),
        }
    }

    /// Duplicates the cursor's line, or the lines a selection or column
    /// selection covers, right below them, as one undo step. The cursor,
    /// and the selection or column selection, move to the copy, at the
    /// same places in it. The copy is joined with the document's own
    /// line break (`\n` or `\r\n`).
    pub fn duplicate_lines(&mut self) {
        let (first, last) = self.edit_lines();
        let start = self.rope.line_to_char(first);
        let at = self.line_content_end(last);
        let content = self.rope.slice(start..at).to_string();
        let eol = self
            .line_break(last)
            .or_else(|| last.checked_sub(1).and_then(|l| self.line_break(l)))
            .unwrap_or("\n");
        let text = format!("{eol}{content}");
        // In the copy, everything is this far after where it was.
        let shift = at + eol.chars().count() - start;
        let cursor = self.cursor + shift;
        let mark = self.mark.map(|m| m + shift);
        let block = self.block;

        self.rope_insert(at, &text);
        self.push_edit(Edit::Insert { at, text });
        self.cursor = cursor;
        self.mark = mark;
        let lines = last - first + 1;
        self.block = block.map(|b| Block {
            anchor: (b.anchor.0 + lines, b.anchor.1),
            head: (b.head.0 + lines, b.head.1),
        });
        self.group_open = false;
    }

    /// Deletes the cursor's line with its line break, or the lines a
    /// selection or column selection covers, as one undo step; the last
    /// line takes the break before it instead. The cursor keeps its
    /// column, as far as the line that takes their place reaches, and
    /// the selection ends. False, changing nothing, if the document is
    /// empty.
    pub fn delete_lines(&mut self) -> bool {
        let (first, last) = self.edit_lines();
        let mut start = self.rope.line_to_char(first);
        let end = if last + 1 < self.rope.len_lines() {
            self.rope.line_to_char(last + 1)
        } else {
            self.rope.len_chars()
        };
        // The last lines: the break before them goes with them.
        if end == self.rope.len_chars() && first > 0 {
            start = self.line_content_end(first - 1);
        }
        if start == end {
            return false;
        }
        let cursor_before = self.cursor;
        let (_, col) = self.cursor_line_col();
        let text = self.remove_range(start, end);
        self.push_edit(Edit::Delete {
            at: start,
            text,
            cursor_before,
        });
        self.mark = None;
        let line = first.min(self.rope.len_lines() - 1);
        self.cursor = self.rope.line_to_char(line) + col.min(self.line_len_chars(line));
        self.group_open = false;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::super::Buffer;

    fn buf(text: &str, cursor: usize) -> Buffer {
        let mut buf = Buffer::new();
        buf.insert(text);
        buf.set_cursor(cursor);
        buf
    }

    #[test]
    fn duplicate_puts_the_copy_below_with_the_cursor_on_it() {
        let mut b = buf("uno\ndos\ntres", 5);
        b.duplicate_lines();
        assert_eq!(b.text(), "uno\ndos\ndos\ntres");
        assert_eq!(b.cursor_line_col(), (2, 1), "same column, on the copy");
        assert!(b.undo());
        assert_eq!(b.text(), "uno\ndos\ntres");
        assert!(b.redo());
        assert_eq!(b.text(), "uno\ndos\ndos\ntres");
    }

    #[test]
    fn duplicate_the_first_and_last_lines_and_an_empty_document() {
        let mut b = buf("uno\ndos", 0);
        b.duplicate_lines();
        assert_eq!(b.text(), "uno\nuno\ndos");
        assert_eq!(b.cursor_line_col(), (1, 0));
        b.move_document_end();
        b.duplicate_lines();
        assert_eq!(b.text(), "uno\nuno\ndos\ndos");
        assert_eq!(b.cursor_line_col(), (3, 3));

        let mut b = Buffer::new();
        b.duplicate_lines();
        assert_eq!(b.text(), "\n", "an empty line, doubled");
        assert_eq!(b.cursor_line_col(), (1, 0));
    }

    #[test]
    fn duplicate_keeps_the_documents_line_breaks() {
        let mut b = buf("a\r\nb\r\nc", 3);
        b.duplicate_lines();
        assert_eq!(b.text(), "a\r\nb\r\nb\r\nc");
        b.move_document_end();
        b.duplicate_lines();
        assert_eq!(b.text(), "a\r\nb\r\nb\r\nc\r\nc", "the last line has none");
    }

    #[test]
    fn duplicate_the_selected_lines_and_select_the_copy() {
        // From "no" in line 1 to "do" in line 2.
        let mut b = buf("uno\ndos\ntres", 1);
        b.set_mark(1);
        b.set_cursor(6);
        b.duplicate_lines();
        assert_eq!(b.text(), "uno\ndos\nuno\ndos\ntres");
        assert_eq!(b.selected_text().as_deref(), Some("no\ndo"));
        assert_eq!(b.selection_range(), Some((9, 14)), "in the copy");

        // A whole line selected with its break: only that line.
        let mut b = buf("uno\ndos", 0);
        assert!(b.select_line());
        b.duplicate_lines();
        assert_eq!(b.text(), "uno\nuno\ndos");
        assert_eq!(b.selected_text().as_deref(), Some("uno\n"));
        assert_eq!(b.selection_range(), Some((4, 8)));
    }

    #[test]
    fn duplicate_the_lines_of_a_column_selection() {
        let mut b = buf("ab\ncd\nef", 0);
        b.start_block_at(0, 0);
        b.set_block_head(1, 1);
        let (top, bottom, left, right) = b.block_bounds().unwrap();
        assert_eq!((top, bottom), (0, 1));
        b.duplicate_lines();
        assert_eq!(b.text(), "ab\ncd\nab\ncd\nef");
        assert_eq!(b.block_bounds(), Some((2, 3, left, right)), "on the copy");
    }

    #[test]
    fn delete_takes_the_line_and_keeps_the_column() {
        let mut b = buf("uno\ndos\ntres", 6);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "uno\ntres");
        assert_eq!(b.cursor_line_col(), (1, 2), "on the line that came up");
        assert!(b.undo());
        assert_eq!(b.text(), "uno\ndos\ntres");
        assert_eq!(b.cursor(), 6, "back where it was");
        assert!(b.redo());
        assert_eq!(b.text(), "uno\ntres");
    }

    #[test]
    fn delete_the_column_as_far_as_the_next_line_reaches() {
        let mut b = buf("cuatro\nab", 5);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "ab");
        assert_eq!(b.cursor(), 2, "the end of the shorter line");
    }

    #[test]
    fn delete_the_last_line_takes_the_break_before_it() {
        let mut b = buf("uno\ndos", 6);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "uno");
        assert_eq!(b.cursor_line_col(), (0, 2));

        let mut b = buf("a\r\nb", 4);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "a", "both chars of \\r\\n");

        // The empty line after a final break.
        let mut b = buf("uno\n", 4);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "uno");
    }

    #[test]
    fn delete_the_only_line_and_an_empty_document() {
        let mut b = buf("solo", 2);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "");
        assert_eq!(b.cursor(), 0);
        assert!(!b.delete_lines(), "nothing left");
        assert!(b.undo());
        assert_eq!(b.text(), "solo");
    }

    #[test]
    fn delete_the_selected_lines_and_end_the_selection() {
        let mut b = buf("uno\ndos\ntres\ncuatro", 1);
        b.set_mark(1);
        b.set_cursor(10);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "cuatro");
        assert_eq!(b.mark(), None);
        assert_eq!(b.cursor(), 2, "the cursor's column, on the line now there");

        // A selection ending at a line's start leaves that line.
        let mut b = buf("uno\ndos", 0);
        assert!(b.select_line());
        assert!(b.delete_lines());
        assert_eq!(b.text(), "dos");
    }

    #[test]
    fn delete_the_lines_of_a_column_selection() {
        let mut b = buf("ab\ncd\nef", 3);
        b.start_block_at(1, 0);
        b.set_block_head(2, 1);
        assert!(b.delete_lines());
        assert_eq!(b.text(), "ab");
        assert_eq!(b.block(), None);
    }

    #[test]
    fn edits_keep_another_views_cursor_on_its_text() {
        let mut b = buf("uno\ndos\ntres", 0);
        b.set_cursor(9);
        b.park(7);
        b.unpark(1);
        b.set_cursor(0);
        b.duplicate_lines();
        assert_eq!(b.parked(7).unwrap().cursor, 13, "still on \"res\"");
        assert!(b.delete_lines());
        assert_eq!(b.parked(7).unwrap().cursor, 9);
    }
}
