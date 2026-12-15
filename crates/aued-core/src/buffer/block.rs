//! Column selection: a rectangle of text from one screen column to
//! another over several lines, which can be copied, cut or deleted, and
//! typed or pasted into on every line at once.
//!
//! Columns are screen columns, as the console and the app draw them: a
//! Chinese character takes 2, a combining accent 0. Control characters,
//! Tab among them, take 0 as in the console. A corner of the block can be
//! past the end of a short line ("virtual" space): typing there pads the
//! line with spaces first.

use unicode_width::UnicodeWidthChar;

use super::{Buffer, Edit};

/// The two corners of a column selection, each a (line, screen column):
/// `anchor` stays where the selection started, `head` moves with the
/// keys or the mouse. Either may be the top or the bottom, the left or
/// the right; see [`Buffer::block_bounds`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Block {
    pub anchor: (usize, usize),
    pub head: (usize, usize),
}

/// Screen columns `c` takes.
fn width(c: char) -> usize {
    c.width().unwrap_or(0)
}

fn text_width(text: &str) -> usize {
    text.chars().map(width).sum()
}

/// A direction to grow or shrink the block by, with Alt+Shift+arrows.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BlockMove {
    Up,
    Down,
    Left,
    Right,
}

impl Buffer {
    /// The column selection, if one is active.
    pub fn block(&self) -> Option<Block> {
        self.block
    }

    /// Its lines and columns: (top line, bottom line, left column, right
    /// column), the right one not included. Left and right are equal for
    /// a block with no width, which types on every line.
    pub fn block_bounds(&self) -> Option<(usize, usize, usize, usize)> {
        let b = self.block?;
        Some((
            b.anchor.0.min(b.head.0),
            b.anchor.0.max(b.head.0),
            b.anchor.1.min(b.head.1),
            b.anchor.1.max(b.head.1),
        ))
    }

    /// Starts a column selection at the cursor (Ctrl+B, or Alt+Shift with
    /// an arrow), or ends the one there is. Starting one clears the mark.
    pub fn toggle_block(&mut self) {
        if self.block.take().is_none() {
            let here = self.cursor_line_screen_col();
            self.mark = None;
            self.block = Some(Block {
                anchor: here,
                head: here,
            });
        }
    }

    pub fn clear_block(&mut self) {
        self.block = None;
    }

    /// Starts a column selection at (line, column), as a mouse drag with
    /// Alt does. The line is clamped to the text; the column may be past
    /// the line's end.
    pub fn start_block_at(&mut self, line: usize, col: usize) {
        let at = (line.min(self.last_line()), col);
        self.mark = None;
        self.block = Some(Block {
            anchor: at,
            head: at,
        });
        self.follow_head();
    }

    /// Moves the moving corner to (line, column), starting a block at the
    /// cursor first if there is none.
    pub fn set_block_head(&mut self, line: usize, col: usize) {
        if self.block.is_none() {
            self.toggle_block();
        }
        let line = line.min(self.last_line());
        if let Some(b) = self.block.as_mut() {
            b.head = (line, col);
        }
        self.follow_head();
    }

    /// Moves the moving corner to the cursor, after a move such as Home,
    /// End or a page down while a block is active. No block: nothing.
    pub fn block_follow_cursor(&mut self) {
        let here = self.cursor_line_screen_col();
        if let Some(b) = self.block.as_mut() {
            b.head = here;
        }
    }

    /// Grows or shrinks the block by one line, or by one character
    /// sideways (one column in the space past a line's end), starting it
    /// at the cursor first if there is none.
    pub fn move_block_head(&mut self, dir: BlockMove) {
        if self.block.is_none() {
            self.toggle_block();
        }
        let Some(Block {
            head: (line, col), ..
        }) = self.block
        else {
            return;
        };
        let head = match dir {
            BlockMove::Up => (line.saturating_sub(1), col),
            BlockMove::Down => ((line + 1).min(self.last_line()), col),
            BlockMove::Left => (line, self.col_before(line, col)),
            BlockMove::Right => (line, self.col_after(line, col)),
        };
        if let Some(b) = self.block.as_mut() {
            b.head = head;
        }
        self.follow_head();
    }

    /// The char range of the block on each of its lines, top first: what
    /// is highlighted, copied or cut. A character is in the block if it
    /// starts inside it, so a wide one may stick out on the right. A line
    /// that doesn't reach the block has an empty range at its end.
    pub fn block_ranges(&self) -> Vec<(usize, usize)> {
        let Some((top, bottom, left, right)) = self.block_bounds() else {
            return Vec::new();
        };
        (top..=bottom)
            .map(|line| (self.char_at_col(line, left), self.char_at_col(line, right)))
            .collect()
    }

    /// The block's char range on `line`, as in [`Buffer::block_ranges`];
    /// `None` if there is no block or it doesn't cover that line.
    pub fn block_range(&self, line: usize) -> Option<(usize, usize)> {
        self.range_in_block(self.block?, line)
    }

    /// `block`'s char range on `line` of this text, as
    /// [`Buffer::block_range`] gives it for the block being edited: for
    /// drawing another view's block (see [`crate::Caret`]).
    pub fn range_in_block(&self, block: Block, line: usize) -> Option<(usize, usize)> {
        let top = block.anchor.0.min(block.head.0);
        let bottom = block.anchor.0.max(block.head.0);
        let left = block.anchor.1.min(block.head.1);
        let right = block.anchor.1.max(block.head.1);
        (top..=bottom.min(self.len_lines().saturating_sub(1)))
            .contains(&line)
            .then(|| (self.char_at_col(line, left), self.char_at_col(line, right)))
    }

    /// The (line, screen column) of char index `pos` (clamped to the
    /// text), as column selection counts columns: for a mouse that starts
    /// or draws a block.
    pub fn screen_line_col(&self, pos: usize) -> (usize, usize) {
        let pos = pos.min(self.rope.len_chars());
        let line = self.rope.char_to_line(pos);
        (line, self.col_of(line, pos))
    }

    /// The block's text: its piece of each line, one per line.
    pub fn block_text(&self) -> Option<String> {
        self.block?;
        let pieces: Vec<String> = self
            .block_ranges()
            .into_iter()
            .map(|(start, end)| self.rope.slice(start..end).to_string())
            .collect();
        Some(pieces.join("\n"))
    }

    /// Removes the block's text from every line, as one undo step, and
    /// leaves a block with no width at its left edge, to type on every
    /// line. False if there is no block or it has no width.
    pub fn block_delete(&mut self) -> bool {
        let Some((top, bottom, left, right)) = self.block_bounds() else {
            return false;
        };
        if left == right {
            return false;
        }
        let edits = self.remove_block_pieces();
        self.finish(edits, top, bottom, left);
        true
    }

    /// The block's text, removed (Ctrl+X).
    pub fn block_cut(&mut self) -> Option<String> {
        let text = self.block_text()?;
        self.block_delete();
        Some(text)
    }

    /// Puts `text` on every line of the block, replacing what it covers,
    /// as one undo step: typing, or a paste. Text of one line goes on
    /// every line, and the block stays (with no width) after it, to go on
    /// typing. Text of as many lines as the block has goes one line on
    /// each, and the block ends. Any other text is refused (false), to be
    /// pasted as usual.
    pub fn block_insert(&mut self, text: &str) -> bool {
        let Some((top, bottom, left, right)) = self.block_bounds() else {
            return false;
        };
        let text = text.replace("\r\n", "\n");
        let lines: Vec<&str> = text.split('\n').collect();
        let height = bottom - top + 1;
        let one = lines.len() == 1;
        if (!one && lines.len() != height) || text.is_empty() {
            return false;
        }
        let mut edits = if left == right {
            Vec::new()
        } else {
            self.remove_block_pieces()
        };
        // From the bottom up, so the lines above keep their positions.
        for line in (top..=bottom).rev() {
            let piece = if one { lines[0] } else { lines[line - top] };
            edits.extend(self.insert_at_col(line, left, piece));
        }
        if one {
            self.finish(edits, top, bottom, left + text_width(&text));
        } else {
            self.finish(edits, top, bottom, left);
            self.block = None;
            let end = self.char_at_col(bottom, left) + lines[height - 1].chars().count();
            self.cursor = end;
        }
        true
    }

    /// Backspace on a block: one with width is deleted; one without
    /// removes the character before it on every line, as one undo step.
    /// False if there is nothing to remove.
    pub fn block_backspace(&mut self) -> bool {
        let Some((top, bottom, left, right)) = self.block_bounds() else {
            return false;
        };
        if left != right {
            return self.block_delete();
        }
        if left == 0 {
            return false;
        }
        let head_line = self.block.map_or(top, |b| b.head.0);
        let mut new_col = left - 1;
        let mut edits = Vec::new();
        for line in (top..=bottom).rev() {
            let end = self.char_at_col(line, left);
            if self.col_of(line, end) < left {
                // A short line: nothing there to remove.
                continue;
            }
            let start = self.char_at_col(line, left - 1);
            let start = if start == end {
                // A wide character ends at `left`: take it whole.
                self.char_at_col_before(line, left)
            } else {
                start
            };
            if line == head_line {
                new_col = self.col_of(line, start);
            }
            if start < end {
                edits.push(self.delete_edit(start, end));
            }
        }
        if edits.is_empty() {
            // Only space past the lines' ends: move left there.
            self.block = Some(Block {
                anchor: (self.block.map_or(top, |b| b.anchor.0), new_col),
                head: (head_line, new_col),
            });
            self.follow_head();
            return true;
        }
        self.finish_keeping(edits, new_col);
        true
    }

    /// Delete on a block: one with width is deleted; one without removes
    /// the character after it on every line, as one undo step. False if
    /// there is nothing to remove.
    pub fn block_delete_forward(&mut self) -> bool {
        let Some((top, bottom, left, right)) = self.block_bounds() else {
            return false;
        };
        if left != right {
            return self.block_delete();
        }
        let mut edits = Vec::new();
        for line in (top..=bottom).rev() {
            let start = self.char_at_col(line, left);
            if start >= self.line_end(line) || self.col_of(line, start) < left {
                continue;
            }
            let end = self.char_at_col(line, self.col_after(line, left));
            if start < end {
                edits.push(self.delete_edit(start, end));
            }
        }
        if edits.is_empty() {
            return false;
        }
        self.finish_keeping(edits, left);
        true
    }

    // ------------------------------------------------------------ helpers

    fn last_line(&self) -> usize {
        self.rope.len_lines().saturating_sub(1)
    }

    /// The char index where `line`'s text ends, before its line break.
    fn line_end(&self, line: usize) -> usize {
        self.rope.line_to_char(line) + self.line_len_chars(line)
    }

    /// The screen column of char index `pos`, on its `line`.
    fn col_of(&self, line: usize, pos: usize) -> usize {
        let start = self.rope.line_to_char(line);
        self.rope.slice(start..pos).chars().map(width).sum()
    }

    /// The cursor's (line, screen column).
    fn cursor_line_screen_col(&self) -> (usize, usize) {
        let line = self.rope.char_to_line(self.cursor);
        (line, self.col_of(line, self.cursor))
    }

    /// The char index on `line` where screen column `col` starts: the
    /// first character starting at or after it (a wide one that `col`
    /// falls inside is left out), the line's end if it is shorter.
    /// Characters of no width go with the one before them.
    fn char_at_col(&self, line: usize, col: usize) -> usize {
        let start = self.rope.line_to_char(line);
        let end = self.line_end(line);
        let mut at = 0;
        for (pos, c) in (start..).zip(self.rope.slice(start..end).chars()) {
            if at >= col && width(c) > 0 {
                return pos;
            }
            at += width(c);
        }
        end
    }

    /// The char index on `line` of the character covering column
    /// `col - 1`, for Backspace over a wide character.
    fn char_at_col_before(&self, line: usize, col: usize) -> usize {
        let start = self.rope.line_to_char(line);
        let end = self.line_end(line);
        let mut at = 0;
        for (pos, c) in (start..).zip(self.rope.slice(start..end).chars()) {
            let w = width(c);
            if w > 0 && at + w >= col {
                return pos;
            }
            at += w;
        }
        end
    }

    /// The column one character to the right of `col` on `line` (one
    /// column past its end).
    fn col_after(&self, line: usize, col: usize) -> usize {
        let pos = self.char_at_col(line, col);
        if pos >= self.line_end(line) {
            return col + 1;
        }
        let here = self.col_of(line, pos);
        let next = self.char_at_col(line, here + 1);
        let next = if next == pos {
            self.line_end(line)
        } else {
            next
        };
        self.col_of(line, next).max(col + 1)
    }

    /// The column one character to the left of `col` on `line`.
    fn col_before(&self, line: usize, col: usize) -> usize {
        if col == 0 {
            return 0;
        }
        let line_width = self.col_of(line, self.line_end(line));
        if col > line_width {
            return col - 1;
        }
        let pos = self.char_at_col_before(line, col);
        self.col_of(line, pos)
    }

    /// Puts the cursor at the moving corner, or at the end of its line if
    /// that is past it.
    fn follow_head(&mut self) {
        if let Some(Block {
            head: (line, col), ..
        }) = self.block
        {
            self.cursor = self.char_at_col(line, col);
            self.group_open = false;
        }
    }

    /// Removes the block's piece of every line, bottom first.
    fn remove_block_pieces(&mut self) -> Vec<Edit> {
        let mut edits = Vec::new();
        for (start, end) in self.block_ranges().into_iter().rev() {
            if start < end {
                edits.push(self.delete_edit(start, end));
            }
        }
        edits
    }

    fn delete_edit(&mut self, start: usize, end: usize) -> Edit {
        let text = self.remove_range(start, end);
        Edit::Delete {
            at: start,
            text,
            cursor_before: self.cursor.min(start),
        }
    }

    /// Inserts `text` on `line` at screen column `col`, padding a short
    /// line with spaces to reach it.
    fn insert_at_col(&mut self, line: usize, col: usize, text: &str) -> Option<Edit> {
        let line_width = self.col_of(line, self.line_end(line));
        let (at, text) = if line_width < col {
            (self.line_end(line), " ".repeat(col - line_width) + text)
        } else {
            (self.char_at_col(line, col), text.to_string())
        };
        if text.is_empty() {
            return None;
        }
        self.rope_insert(at, &text);
        Some(Edit::Insert { at, text })
    }

    /// Records `edits` as one step and leaves a block with no width at
    /// `col` over the same lines, the cursor at its moving corner.
    fn finish(&mut self, edits: Vec<Edit>, top: usize, bottom: usize, col: usize) {
        let (anchor_line, head_line) = match self.block {
            Some(b) if b.head.0 < b.anchor.0 => (bottom, top),
            _ => (top, bottom),
        };
        if !edits.is_empty() {
            self.push_edit(Edit::Batch(edits));
        }
        self.group_open = false;
        self.block = Some(Block {
            anchor: (anchor_line, col),
            head: (head_line, col),
        });
        self.follow_head();
    }

    /// Like [`Buffer::finish`], for the block's own lines.
    fn finish_keeping(&mut self, edits: Vec<Edit>, col: usize) {
        let Some(b) = self.block else {
            return;
        };
        self.push_edit(Edit::Batch(edits));
        self.group_open = false;
        self.block = Some(Block {
            anchor: (b.anchor.0, col),
            head: (b.head.0, col),
        });
        self.follow_head();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn buffer(text: &str) -> Buffer {
        let mut buf = Buffer::new();
        buf.insert(text);
        buf
    }

    /// A block from (line, col) to (line, col).
    fn select(buf: &mut Buffer, from: (usize, usize), to: (usize, usize)) {
        buf.start_block_at(from.0, from.1);
        buf.set_block_head(to.0, to.1);
    }

    #[test]
    fn a_block_copies_its_piece_of_each_line() {
        let mut buf = buffer("abcdef\nghijkl\nmnopqr");
        select(&mut buf, (0, 1), (2, 4));
        assert_eq!(buf.block_bounds(), Some((0, 2, 1, 4)));
        assert_eq!(buf.block_text().as_deref(), Some("bcd\nhij\nnop"));
        // Drawn the other way round: the same block.
        select(&mut buf, (2, 4), (0, 1));
        assert_eq!(buf.block_text().as_deref(), Some("bcd\nhij\nnop"));
    }

    #[test]
    fn short_lines_give_what_they_have() {
        let mut buf = buffer("abcdef\nab\n\nabcdef");
        select(&mut buf, (0, 1), (3, 4));
        assert_eq!(buf.block_text().as_deref(), Some("bcd\nb\n\nbcd"));
    }

    #[test]
    fn chinese_characters_take_two_columns() {
        let mut buf = buffer("你好世界\nabcdefgh");
        // Columns 2 to 6: 好世 over cdef.
        select(&mut buf, (0, 2), (1, 6));
        assert_eq!(buf.block_text().as_deref(), Some("好世\ncdef"));
        // A character is in if it starts inside: 你 (columns 0 and 1)
        // is not, 世 (4 and 5) is.
        select(&mut buf, (0, 1), (1, 5));
        assert_eq!(buf.block_text().as_deref(), Some("好世\nbcde"));
    }

    #[test]
    fn delete_and_cut_take_the_block_as_one_undo_step() {
        let mut buf = buffer("abcdef\nghijkl\nmnopqr");
        select(&mut buf, (0, 1), (2, 3));
        assert_eq!(buf.block_cut().as_deref(), Some("bc\nhi\nno"));
        assert_eq!(buf.text(), "adef\ngjkl\nmpqr");
        // A block of no width stays, to type on every line.
        assert_eq!(buf.block_bounds(), Some((0, 2, 1, 1)));
        assert!(!buf.block_delete(), "no width: nothing to delete");

        assert!(buf.undo());
        assert_eq!(buf.text(), "abcdef\nghijkl\nmnopqr");
        assert_eq!(buf.block(), None, "undo ends the block");
        assert!(buf.redo());
        assert_eq!(buf.text(), "adef\ngjkl\nmpqr");
    }

    #[test]
    fn typing_goes_on_every_line_and_short_ones_are_padded() {
        let mut buf = buffer("abc\na\nabc");
        select(&mut buf, (0, 2), (2, 2));
        assert!(buf.block_insert("-"));
        assert_eq!(buf.text(), "ab-c\na -\nab-c");
        assert!(buf.block_insert("你"));
        assert_eq!(buf.text(), "ab-你c\na -你\nab-你c");
        assert_eq!(buf.block_bounds(), Some((0, 2, 5, 5)));
        assert_eq!(buf.cursor(), buf.len_chars() - 1, "before the last c");
    }

    #[test]
    fn typing_over_a_block_replaces_it() {
        let mut buf = buffer("abcd\nefgh");
        select(&mut buf, (0, 1), (1, 3));
        assert!(buf.block_insert("X"));
        assert_eq!(buf.text(), "aXd\neXh");
        assert!(buf.undo());
        assert_eq!(buf.text(), "abcd\nefgh", "one step for both");
    }

    #[test]
    fn a_paste_of_as_many_lines_goes_one_on_each() {
        let mut buf = buffer("a1\nb2\nc3");
        select(&mut buf, (0, 1), (2, 1));
        assert!(buf.block_insert("x\r\ny\nz"));
        assert_eq!(buf.text(), "ax1\nby2\ncz3");
        assert_eq!(buf.block(), None);
        assert_eq!(buf.cursor(), buf.text().len() - 1);

        select(&mut buf, (0, 0), (1, 0));
        assert!(!buf.block_insert("one\ntwo\nthree"), "3 lines into 2");
        assert_eq!(buf.text(), "ax1\nby2\ncz3");
    }

    #[test]
    fn backspace_and_delete_work_on_every_line() {
        let mut buf = buffer("abc\nabc\na");
        select(&mut buf, (0, 2), (2, 2));
        assert!(buf.block_backspace());
        assert_eq!(buf.text(), "ac\nac\na", "the short line keeps its a");
        assert_eq!(buf.block_bounds(), Some((0, 2, 1, 1)));
        assert!(buf.block_delete_forward());
        assert_eq!(buf.text(), "a\na\na");
        assert!(!buf.block_delete_forward(), "nothing after it now");

        let mut buf = buffer("你好\nabcd");
        select(&mut buf, (0, 4), (1, 4));
        assert!(buf.block_backspace());
        assert_eq!(buf.text(), "你\nabc", "a wide character goes whole");
    }

    #[test]
    fn keys_grow_the_block_by_lines_and_characters() {
        let mut buf = buffer("你好\nabcd\nab");
        buf.goto_line(0);
        buf.move_block_head(BlockMove::Right);
        assert_eq!(buf.block_bounds(), Some((0, 0, 0, 2)), "one wide char");
        buf.move_block_head(BlockMove::Down);
        buf.move_block_head(BlockMove::Down);
        assert_eq!(buf.block_bounds(), Some((0, 2, 0, 2)));
        buf.move_block_head(BlockMove::Right);
        buf.move_block_head(BlockMove::Right);
        assert_eq!(
            buf.block().unwrap().head,
            (2, 4),
            "past the end of a short line, a column at a time"
        );
        assert_eq!(buf.cursor(), buf.len_chars(), "the cursor at its end");
        buf.move_block_head(BlockMove::Left);
        assert_eq!(buf.block().unwrap().head, (2, 3));
        buf.move_block_head(BlockMove::Up);
        buf.move_block_head(BlockMove::Up);
        buf.move_block_head(BlockMove::Left);
        assert_eq!(buf.block().unwrap().head, (0, 2), "back over 好");
    }

    #[test]
    fn the_corner_follows_the_cursor_when_asked() {
        let mut buf = buffer("abc\nabcdef");
        buf.goto_line(0);
        buf.block_follow_cursor();
        assert_eq!(buf.block(), None, "no block, nothing to follow");
        buf.toggle_block();
        buf.goto_line(1);
        buf.move_line_end();
        buf.block_follow_cursor();
        assert_eq!(buf.block_text().as_deref(), Some("abc\nabcdef"));
    }

    #[test]
    fn one_line_range_and_screen_columns() {
        let mut buf = buffer("你好x\nabcde");
        assert_eq!(buf.screen_line_col(2), (0, 4), "after 你好");
        assert_eq!(buf.screen_line_col(99), (1, 5), "clamped to the end");
        assert_eq!(buf.block_range(0), None);
        select(&mut buf, (0, 2), (1, 4));
        assert_eq!(buf.block_range(0), Some((1, 2)), "好");
        assert_eq!(buf.block_range(1), Some((6, 8)), "cd");
        assert_eq!(buf.block_range(2), None);
    }

    #[test]
    fn the_mark_and_a_block_exclude_each_other() {
        let mut buf = buffer("abc\nabc");
        buf.toggle_mark();
        buf.toggle_block();
        assert_eq!(buf.mark(), None);
        assert!(buf.block().is_some());
        buf.toggle_mark();
        assert_eq!(buf.block(), None);
        buf.toggle_block();
        buf.toggle_block();
        assert_eq!(buf.block(), None, "a second Ctrl+B ends it");
    }

    #[test]
    fn an_ordinary_edit_ends_the_block() {
        let mut buf = buffer("abc\nabc");
        select(&mut buf, (0, 0), (1, 2));
        buf.insert("x");
        assert_eq!(buf.block(), None);
    }
}
