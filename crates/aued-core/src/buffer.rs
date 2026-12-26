use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use ropey::Rope;
use unicode_normalization::char::{decompose_canonical, is_combining_mark};

use crate::crypt::{self, Encryption, Keys, Password};
use crate::encoding::{self, Encoding};

mod block;
mod document;
mod lines;
pub use block::{Block, BlockMove};
pub(crate) use document::digest;
pub use document::{PreparedSave, SaveHow};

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
    /// Several edits made as one step (e.g. replace all), in the order
    /// they were applied. Undone in reverse order.
    Batch(Vec<Edit>),
}

/// Lowercases `c` and strips any accent, via canonical decomposition, so
/// search can be case- and accent-insensitive (e.g. "é" folds to "e").
/// One input char always folds to exactly one output char, which keeps
/// match positions simple to map back — text that arrives already
/// decomposed (a base letter followed by a separate combining-mark char,
/// rather than the usual precomposed form) won't fold as cleanly, but that
/// is not how typed or pasted text normally looks.
pub(crate) fn fold_char(c: char) -> char {
    // Fast path: ASCII has no accents to strip, and is most of real text.
    if c.is_ascii() {
        return c.to_ascii_lowercase();
    }
    let mut base = c;
    decompose_canonical(c, |decomposed| {
        if base == c && !is_combining_mark(decomposed) {
            base = decomposed;
        }
    });
    base.to_lowercase().next().unwrap_or(base)
}

/// Whether a single typed or deleted `next` char may join an undo group
/// whose text so far ends with `last`. A group runs until a word ends:
/// "hola mundo" undoes as "mundo", then "hola ". Line breaks are always a
/// step of their own.
fn continues_group(last: char, next: char) -> bool {
    next != '\n' && last != '\n' && !(last.is_whitespace() && !next.is_whitespace())
}

/// Whether `c` belongs to a word, for word copy and word movement:
/// Unicode letters and digits in any script, plus `_`. Chinese text
/// without spaces is therefore one word until segmentation is added.
fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// A single open document: its text, cursor and undo/redo history.
pub struct Buffer {
    rope: Rope,
    path: Option<PathBuf>,
    cursor: usize,
    mark: Option<usize>,
    undo_stack: Vec<Edit>,
    redo_stack: Vec<Edit>,
    /// `undo_stack.len()` when the text last matched the file on disk, or
    /// `None` if that state can no longer be reached by undo/redo.
    saved_at: Option<usize>,
    /// Whether the next single-char edit may merge into the top undo step.
    /// Closed by cursor movement, undo/redo, saving and larger edits.
    group_open: bool,
    /// How the file is saved encrypted; `None` for a plain file. Once
    /// encrypted, a buffer is always saved encrypted.
    encryption: Option<Encryption>,
    /// The column selection, if one is active: see [`Block`]. Any other
    /// edit, undo or redo ends it, and so does setting the mark.
    block: Option<Block>,
    /// The cursor, mark and column selection of each view of this
    /// document that isn't the one being edited (see
    /// [`crate::Workspace::split`]), by view id. Edits keep them on the
    /// same text, as they do the mark.
    parked: Vec<(u32, Caret)>,
    /// Grows with every change to the text, undo and redo included, so
    /// whoever keeps a copy can tell it is out of date.
    revision: u64,
    /// For a document handed out by the system (see
    /// [`Buffer::open_document`]), its name; `path` then holds its
    /// address, which is no path on disk.
    document: Option<String>,
    /// The document's fingerprint when it was opened or last saved.
    document_digest: Option<u64>,
    /// How a plain file's text is saved (see [`crate::encoding`]); always
    /// UTF-8 once encrypted.
    encoding: Encoding,
    /// `encoding` when the file was last opened or saved: a change to it
    /// is unsaved, as one to the text.
    saved_encoding: Encoding,
}

/// Where a view of a document has its cursor, mark and column selection.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Caret {
    pub cursor: usize,
    pub mark: Option<usize>,
    pub block: Option<Block>,
}

impl Buffer {
    /// Creates a new, empty, unsaved buffer.
    pub fn new() -> Self {
        Self {
            rope: Rope::new(),
            path: None,
            cursor: 0,
            mark: None,
            undo_stack: Vec::new(),
            redo_stack: Vec::new(),
            saved_at: Some(0),
            group_open: false,
            encryption: None,
            block: None,
            parked: Vec::new(),
            revision: 0,
            document: None,
            document_digest: None,
            encoding: Encoding::Utf8,
            saved_encoding: Encoding::Utf8,
        }
    }

    /// Reads a text file from disk into a new buffer, in whatever
    /// encoding it is (see [`crate::encoding`]). An encrypted
    /// (age) file fails with [`crypt::CryptError::NoKey`]: use
    /// [`Buffer::open_with`] to open those.
    pub fn open(path: impl AsRef<Path>) -> io::Result<Self> {
        Self::open_with(path, &mut Keys::new(None))
    }

    /// Reads a UTF-8 file, or an age file decrypted with `keys`, into a
    /// new buffer. A decrypted file is saved encrypted again, to the same
    /// key. Binary data fails with `InvalidData`; problems with
    /// the encryption carry a [`crypt::CryptError`]. A file encrypted
    /// with a password fails with [`crypt::CryptError::NeedsPassword`]:
    /// ask for it and use [`Buffer::open_with_password`].
    pub fn open_with(path: impl AsRef<Path>, keys: &mut Keys) -> io::Result<Self> {
        Self::read(path.as_ref(), |bytes| {
            let (text, public) = decrypt_file(bytes, keys)?;
            Ok((text, Encryption::Keys(vec![public])))
        })
    }

    /// Like [`Buffer::open_with`], for a file encrypted with `password`,
    /// which later saves use again. A wrong one fails with
    /// [`crypt::CryptError::WrongPassword`]. A plain file opens as usual.
    pub fn open_with_password(path: impl AsRef<Path>, password: &str) -> io::Result<Self> {
        let password = Password::new(password);
        Self::read(path.as_ref(), |bytes| {
            let text = decrypt_password_file(bytes, &password)?;
            Ok((text, Encryption::Password(password.clone())))
        })
    }

    /// Reads `path`; an age file is opened with `decrypt`.
    fn read(
        path: &Path,
        decrypt: impl FnOnce(&[u8]) -> io::Result<(String, Encryption)>,
    ) -> io::Result<Self> {
        let mut buffer = Self::decode(fs::read(path)?, decrypt)?;
        buffer.path = Some(path.to_path_buf());
        Ok(buffer)
    }

    /// A buffer of `bytes`, text (see [`crate::encoding`]) or an age file
    /// opened with `decrypt`; it has no path yet.
    fn decode(
        bytes: Vec<u8>,
        decrypt: impl FnOnce(&[u8]) -> io::Result<(String, Encryption)>,
    ) -> io::Result<Self> {
        let mut buffer = Self::new();
        let text = if crypt::is_age(&bytes) {
            let (text, encryption) = decrypt(&bytes)?;
            buffer.encryption = Some(encryption);
            text
        } else {
            let (text, encoding) = encoding::decode(bytes)?;
            buffer.encoding = encoding;
            buffer.saved_encoding = encoding;
            text
        };
        buffer.rope = Rope::from_str(&text);
        Ok(buffer)
    }

    /// A number that grows with every change to the text (undo and redo
    /// included): the same number means the same text.
    pub fn revision(&self) -> u64 {
        self.revision
    }

    /// How the buffer is saved encrypted, if it is.
    pub(crate) fn encryption(&self) -> Option<&Encryption> {
        self.encryption.as_ref()
    }

    /// Whether the buffer is saved encrypted.
    pub fn is_encrypted(&self) -> bool {
        self.encryption.is_some()
    }

    /// Whether saving to `path` should first ask how to encrypt the
    /// buffer (the key or a password): a `.age` name for a buffer not yet
    /// encrypted with a password. `already` is true for its own path
    /// (Ctrl+S), where a buffer encrypted to the key just saves.
    pub fn asks_how_to_encrypt(&self, path: &Path, already: bool) -> bool {
        crypt::is_age_name(path) && !self.has_password() && !(already && self.is_encrypted())
    }

    /// Whether the buffer is saved encrypted with a password.
    pub fn has_password(&self) -> bool {
        matches!(self.encryption, Some(Encryption::Password(_)))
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
        if self.document.is_some() {
            return Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "a document is saved through the system",
            ));
        }
        let path = self.path.clone().ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                "buffer has no associated path; use save_as",
            )
        })?;
        self.save_as(path)
    }

    /// Like [`Buffer::save_as`], but a name ending in `.age` saves the
    /// buffer encrypted to the key in `keys`, which is made first if there
    /// is none yet. Returns whether the key was just made, so the user
    /// can be told to keep a copy of it.
    pub fn save_as_with(&mut self, path: impl AsRef<Path>, keys: &mut Keys) -> io::Result<bool> {
        let path = path.as_ref();
        if !crypt::is_age_name(path) || self.is_encrypted() {
            self.save_as(path)?;
            return Ok(false);
        }
        let (public, created) = own_public_key(keys)?;
        self.save_encrypted_as(path, Encryption::Keys(vec![public]))?;
        Ok(created)
    }

    /// Saves the buffer to `path` encrypted to the key in `keys` (made
    /// first if there is none yet), whatever the name, and keeps doing so
    /// on later saves: a buffer with a password switches to the key.
    /// Returns whether the key was just made. If saving fails, nothing
    /// changes.
    pub fn save_as_with_key(
        &mut self,
        path: impl AsRef<Path>,
        keys: &mut Keys,
    ) -> io::Result<bool> {
        let (public, created) = own_public_key(keys)?;
        self.save_encrypted_as(path.as_ref(), Encryption::Keys(vec![public]))?;
        Ok(created)
    }

    /// Saves the buffer to `path` encrypted with `password`, whatever the
    /// name, and keeps doing so on later saves (a buffer encrypted to a
    /// key switches to the password). If saving fails, nothing changes.
    pub fn save_as_with_password(
        &mut self,
        path: impl AsRef<Path>,
        password: &str,
    ) -> io::Result<()> {
        self.save_encrypted_as(path.as_ref(), Encryption::Password(Password::new(password)))
    }

    /// Saves to `path` encrypted as `encryption`, which the buffer keeps
    /// only if the save works.
    fn save_encrypted_as(&mut self, path: &Path, encryption: Encryption) -> io::Result<()> {
        let before = self.encryption.replace(encryption);
        let saved = self.save_as(path);
        if saved.is_err() {
            self.encryption = before;
        }
        saved
    }

    /// Writes the buffer to `path` and adopts it as the buffer's path. An
    /// encrypted buffer is written to a temporary file next to `path` and
    /// then moved over it, so a failure never leaves half a file. A plain
    /// one is saved in its encoding: text it can't hold fails with
    /// [`encoding::Unencodable`], and nothing is written.
    pub fn save_as(&mut self, path: impl AsRef<Path>) -> io::Result<()> {
        let path = path.as_ref();
        match &self.encryption {
            None => {
                let bytes = encoding::encode(&self.rope.to_string(), self.encoding)?;
                fs::write(path, bytes)?;
            }
            Some(encryption) => {
                let bytes = encrypt_text(&self.rope.to_string(), encryption)?;
                write_replacing(path, &bytes)?;
                self.encoding = Encoding::Utf8;
            }
        }
        self.saved_encoding = self.encoding;
        self.path = Some(path.to_path_buf());
        self.document = None;
        self.document_digest = None;
        self.saved_at = Some(self.undo_stack.len());
        self.group_open = false;
        Ok(())
    }

    /// Points the buffer at `path`, as after its file was renamed; the
    /// text and whether it is saved stay as they are.
    pub(crate) fn set_path(&mut self, path: PathBuf) {
        self.path = Some(path);
    }

    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    /// Whether the text differs from the last save (or from the file as
    /// opened). Undoing back to that point makes the buffer clean again.
    pub fn is_dirty(&self) -> bool {
        self.saved_at != Some(self.undo_stack.len()) || self.encoding != self.saved_encoding
    }

    /// How the text is saved (see [`crate::encoding`]).
    pub fn encoding(&self) -> Encoding {
        self.encoding
    }

    /// The first character of the text that its encoding can't hold, so
    /// a plain save would fail (see [`encoding::Unencodable`]): ask to
    /// save as UTF-8 before. `None` for an encrypted buffer.
    pub fn unencodable(&self) -> Option<char> {
        if self.encryption.is_some() || self.encoding == Encoding::Utf8 {
            return None;
        }
        encoding::encode(&self.rope.to_string(), self.encoding)
            .err()
            .map(|u| u.ch)
    }

    /// Saves the text as `encoding` from now on, as File ▸ Save as UTF-8
    /// does before saving; until then the buffer is unsaved. An encrypted
    /// buffer stays UTF-8.
    pub fn set_encoding(&mut self, encoding: Encoding) {
        if self.encryption.is_none() {
            self.encoding = encoding;
        }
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
        self.rope_insert(at, text);
        self.cursor = at + text.chars().count();
        let single = single_char(text);
        if let (Some(c), true) = (single, self.group_open) {
            if let Some(Edit::Insert { at: g_at, text: g }) = self.undo_stack.last_mut() {
                let g_end = *g_at + g.chars().count();
                if g_end == at
                    && g.chars()
                        .last()
                        .is_some_and(|last| continues_group(last, c))
                {
                    g.push(c);
                    self.redo_stack.clear();
                    return;
                }
            }
        }
        self.push_edit(Edit::Insert {
            at,
            text: text.to_string(),
        });
        self.group_open = single.is_some();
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
        let single = single_char(&removed);
        if let (Some(c), true) = (single, self.group_open) {
            if let Some(Edit::Delete {
                at: g_at,
                text: g,
                cursor_before: g_before,
            }) = self.undo_stack.last_mut()
            {
                let backward_group = *g_before == *g_at + g.chars().count();
                if backward_group
                    && *g_at == cursor_before
                    && g.chars()
                        .next()
                        .is_some_and(|first| continues_group(c, first))
                {
                    g.insert(0, c);
                    *g_at = at;
                    self.redo_stack.clear();
                    return;
                }
            }
        }
        self.push_edit(Edit::Delete {
            at,
            text: removed,
            cursor_before,
        });
        self.group_open = single.is_some();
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
        let single = single_char(&removed);
        if let (Some(c), true) = (single, self.group_open) {
            if let Some(Edit::Delete {
                at: g_at,
                text: g,
                cursor_before: g_before,
            }) = self.undo_stack.last_mut()
            {
                let forward_group = *g_before == *g_at;
                if forward_group
                    && *g_at == at
                    && g.chars()
                        .last()
                        .is_some_and(|last| continues_group(last, c))
                {
                    g.push(c);
                    self.redo_stack.clear();
                    return;
                }
            }
        }
        self.push_edit(Edit::Delete {
            at,
            text: removed,
            cursor_before,
        });
        self.group_open = single.is_some();
    }

    /// Inserts into the text, keeping the mark on the same character: an
    /// insert before the mark pushes it forward, one at or after it
    /// doesn't move it. All text insertions go through here.
    fn rope_insert(&mut self, at: usize, text: &str) {
        self.rope.insert(at, text);
        self.revision += 1;
        let len = text.chars().count();
        let shift = |pos: &mut usize| {
            if at < *pos {
                *pos += len;
            }
        };
        if let Some(mark) = self.mark.as_mut() {
            shift(mark);
        }
        for (_, caret) in &mut self.parked {
            shift(&mut caret.cursor);
            if let Some(mark) = caret.mark.as_mut() {
                shift(mark);
            }
            // Its lines and columns may no longer be the same text.
            caret.block = None;
        }
    }

    /// Removes `start..end` from the text and returns it, keeping the mark
    /// on the same character: a removal before the mark pulls it back, and
    /// one that contains the mark moves it to `start`. All text removals
    /// go through here.
    fn remove_range(&mut self, start: usize, end: usize) -> String {
        let removed = self.rope.slice(start..end).to_string();
        self.rope.remove(start..end);
        self.revision += 1;
        let pull = |pos: &mut usize| {
            if *pos >= end {
                *pos -= end - start;
            } else if *pos > start {
                *pos = start;
            }
        };
        if let Some(mark) = self.mark.as_mut() {
            pull(mark);
        }
        for (_, caret) in &mut self.parked {
            pull(&mut caret.cursor);
            if let Some(mark) = caret.mark.as_mut() {
                pull(mark);
            }
            caret.block = None;
        }
        removed
    }

    /// Records a new undo step. If the saved state was only reachable by
    /// redo, it is lost now, so the buffer stays dirty until the next save.
    fn push_edit(&mut self, edit: Edit) {
        if self
            .saved_at
            .is_some_and(|saved| saved > self.undo_stack.len())
        {
            self.saved_at = None;
        }
        self.undo_stack.push(edit);
        self.redo_stack.clear();
        self.block = None;
    }

    /// Moves the cursor without editing, which ends the current undo group.
    fn move_to(&mut self, pos: usize) {
        self.cursor = pos;
        self.group_open = false;
    }

    pub fn move_left(&mut self, count: usize) {
        self.move_to(self.cursor.saturating_sub(count));
    }

    pub fn move_right(&mut self, count: usize) {
        self.move_to((self.cursor + count).min(self.rope.len_chars()));
    }

    /// Moves the cursor to an arbitrary char position, clamped to the
    /// document's length. Used to jump to a search match.
    pub fn set_cursor(&mut self, pos: usize) {
        self.move_to(pos.min(self.rope.len_chars()));
    }

    /// Moves up one line, clamping the column to the target line's length.
    pub fn move_up(&mut self) {
        let (line, col) = self.cursor_line_col();
        let Some(target_line) = line.checked_sub(1) else {
            return;
        };
        let target_start = self.rope.line_to_char(target_line);
        self.move_to(target_start + col.min(self.line_len_chars(target_line)));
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
        self.move_to(target_start + col.min(self.line_len_chars(target_line)));
    }

    /// Moves the cursor to the start of the current line.
    pub fn move_line_start(&mut self) {
        let (line, _) = self.cursor_line_col();
        self.move_to(self.rope.line_to_char(line));
    }

    /// Moves the cursor to the end of the current line (before its line
    /// terminator, if any).
    pub fn move_line_end(&mut self) {
        let (line, _) = self.cursor_line_col();
        self.move_to(self.rope.line_to_char(line) + self.line_len_chars(line));
    }

    /// Moves the cursor to the middle of the current line.
    pub fn move_line_middle(&mut self) {
        let (line, _) = self.cursor_line_col();
        let mid = self.line_len_chars(line) / 2;
        self.move_to(self.rope.line_to_char(line) + mid);
    }

    /// Moves the cursor to the very start of the document.
    pub fn move_document_start(&mut self) {
        self.move_to(0);
    }

    /// Moves the cursor to the very end of the document.
    pub fn move_document_end(&mut self) {
        self.move_to(self.rope.len_chars());
    }

    /// Moves the cursor to the start of `line` (0-based), clamped to the
    /// last line if `line` is out of range.
    pub fn goto_line(&mut self, line: usize) {
        let line = line.min(self.rope.len_lines().saturating_sub(1));
        self.move_to(self.rope.line_to_char(line));
    }

    /// The cursor, mark and column selection being edited.
    pub fn caret(&self) -> Caret {
        Caret {
            cursor: self.cursor,
            mark: self.mark,
            block: self.block,
        }
    }

    /// Keeps the caret being edited aside for view `view`, which another
    /// view of this document (or none) is about to take over.
    pub(crate) fn park(&mut self, view: u32) {
        let caret = self.caret();
        match self.parked.iter_mut().find(|(v, _)| *v == view) {
            Some((_, kept)) => *kept = caret,
            None => self.parked.push((view, caret)),
        }
    }

    /// Takes back view `view`'s caret, kept aside by [`Buffer::park`], to
    /// edit with. A view never parked here goes on from the caret as it
    /// is.
    pub(crate) fn unpark(&mut self, view: u32) {
        if let Some(i) = self.parked.iter().position(|(v, _)| *v == view) {
            let (_, caret) = self.parked.remove(i);
            self.cursor = caret.cursor.min(self.rope.len_chars());
            self.mark = caret.mark;
            self.block = caret.block;
            self.group_open = false;
        }
    }

    /// Drops what was kept for view `view`, which is gone.
    pub(crate) fn forget(&mut self, view: u32) {
        self.parked.retain(|(v, _)| *v != view);
    }

    /// The caret kept aside for view `view`, if any.
    pub fn parked(&self, view: u32) -> Option<Caret> {
        self.parked
            .iter()
            .find(|(v, _)| *v == view)
            .map(|(_, c)| *c)
    }

    /// The mark position set by [`Buffer::toggle_mark`], if any.
    pub fn mark(&self) -> Option<usize> {
        self.mark
    }

    /// Sets the mark at the cursor, or clears it if already set.
    pub fn toggle_mark(&mut self) {
        self.block = None;
        self.mark = if self.mark.is_some() {
            None
        } else {
            Some(self.cursor)
        };
    }

    pub fn clear_mark(&mut self) {
        self.mark = None;
    }

    /// Sets the mark at `pos` (clamped to the text), e.g. where a mouse
    /// drag started.
    pub fn set_mark(&mut self, pos: usize) {
        self.block = None;
        self.mark = Some(pos.min(self.rope.len_chars()));
    }

    /// The char range of the word at `pos`, with the same word definition
    /// as [`Buffer::copy_word`]. A position just after a word (e.g. at the
    /// end of a line) counts as on it. `None` on spaces or punctuation.
    pub fn word_range_at(&self, pos: usize) -> Option<(usize, usize)> {
        let len = self.rope.len_chars();
        let pos = pos.min(len);
        let on_word = |i: usize| i < len && is_word_char(self.rope.char(i));
        let anchor = if on_word(pos) {
            pos
        } else if pos > 0 && on_word(pos - 1) {
            pos - 1
        } else {
            return None;
        };
        let mut start = anchor;
        while start > 0 && on_word(start - 1) {
            start -= 1;
        }
        let mut end = anchor;
        while on_word(end) {
            end += 1;
        }
        Some((start, end))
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

    /// Selects the whole document: the mark at its start and the cursor
    /// at its end.
    pub fn select_all(&mut self) {
        self.mark = Some(0);
        self.move_to(self.rope.len_chars());
    }

    /// Selects from the cursor to the start of the document: the mark at
    /// the start, the cursor where it is, so the view stays. False,
    /// changing nothing, with the cursor already at the start.
    pub fn select_to_start(&mut self) -> bool {
        if self.cursor == 0 {
            return false;
        }
        self.block = None;
        self.mark = Some(0);
        self.group_open = false;
        true
    }

    /// Selects from the cursor to the end of the document: the mark at
    /// the end, the cursor where it is. False, changing nothing, with the
    /// cursor already at the end.
    pub fn select_to_end(&mut self) -> bool {
        let end = self.rope.len_chars();
        if self.cursor == end {
            return false;
        }
        self.block = None;
        self.mark = Some(end);
        self.group_open = false;
        true
    }

    /// Selects the word at the cursor (as [`Buffer::word_range_at`]): the
    /// mark at its start and the cursor at its end. False, changing
    /// nothing, on spaces or punctuation.
    pub fn select_word(&mut self) -> bool {
        let Some((start, end)) = self.word_range_at(self.cursor) else {
            return false;
        };
        self.mark = Some(start);
        self.move_to(end);
        true
    }

    /// Selects the cursor's line with its line break, so cutting it takes
    /// the whole line out (the last line has none). False, changing
    /// nothing, if the line is empty and has no break.
    pub fn select_line(&mut self) -> bool {
        let (line, _) = self.cursor_line_col();
        let start = self.rope.line_to_char(line);
        let end = if line + 1 < self.rope.len_lines() {
            self.rope.line_to_char(line + 1)
        } else {
            self.rope.len_chars()
        };
        if start == end {
            return false;
        }
        self.mark = Some(start);
        self.move_to(end);
        true
    }

    /// Deletes the text between the mark and the cursor as one undo step,
    /// clears the mark and returns the text. `None`, changing nothing, if
    /// no mark is set or nothing is between them.
    pub fn cut(&mut self) -> Option<String> {
        let text = self.selected_text().filter(|t| !t.is_empty())?;
        self.replace_selection("");
        Some(text)
    }

    /// Replaces the text between the mark and the cursor with `text` (empty
    /// deletes it) as one undo step, clears the mark and leaves the cursor
    /// after `text`. False, changing nothing, if no mark is set or nothing
    /// is between them.
    pub fn replace_selection(&mut self, text: &str) -> bool {
        let Some((start, end)) = self.selection_range().filter(|(s, e)| s < e) else {
            return false;
        };
        self.replace_range(start, end, text);
        self.mark = None;
        true
    }

    /// Moves to the start of the next word (Ctrl+Right), skipping the rest
    /// of the current word and any spaces, punctuation and line breaks
    /// after it. Goes to the end of the document if no word follows.
    pub fn move_word_right(&mut self) {
        let len = self.rope.len_chars();
        let mut pos = self.cursor;
        while pos < len && is_word_char(self.rope.char(pos)) {
            pos += 1;
        }
        while pos < len && !is_word_char(self.rope.char(pos)) {
            pos += 1;
        }
        self.move_to(pos);
    }

    /// Moves to the start of the current word, or of the previous one if
    /// the cursor is already at a word start (Ctrl+Left). Spaces,
    /// punctuation and line breaks in between are skipped. Goes to the
    /// start of the document if no word precedes.
    pub fn move_word_left(&mut self) {
        let mut pos = self.cursor;
        while pos > 0 && !is_word_char(self.rope.char(pos - 1)) {
            pos -= 1;
        }
        while pos > 0 && is_word_char(self.rope.char(pos - 1)) {
            pos -= 1;
        }
        self.move_to(pos);
    }

    /// The word at (or, if the cursor sits on whitespace/punctuation, the
    /// next word after) the cursor. Word chars are Unicode alphanumerics
    /// plus `_`, so this works for Chinese text too. Doesn't move the
    /// cursor. `None` if there's no word to find.
    pub fn copy_word(&self) -> Option<String> {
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
    /// line (0 = current, -1 = previous, 1 = next), without its line
    /// break: pasted into a password or form field elsewhere, a trailing
    /// `\n` would count as a second line. Doesn't move the cursor. `None`
    /// if `offset` goes out of range.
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
        Some(self.line_text(target))
    }

    /// All char ranges matching `query`, case- and accent-insensitive.
    /// Empty if `query` is empty or has no matches.
    pub fn find_all(&self, query: &str) -> Vec<(usize, usize)> {
        let needle: Vec<char> = query.chars().map(fold_char).collect();
        let len = needle.len();
        if len == 0 || len > self.rope.len_chars() {
            return Vec::new();
        }
        // Knuth-Morris-Pratt over the rope's chunks: one pass, no copy of
        // the document. `back[i]` is the length of the longest proper
        // prefix of `needle[..=i]` that is also a suffix of it.
        let mut back = vec![0; len];
        let mut k = 0;
        for i in 1..len {
            while k > 0 && needle[i] != needle[k] {
                k = back[k - 1];
            }
            if needle[i] == needle[k] {
                k += 1;
            }
            back[i] = k;
        }
        let mut matches = Vec::new();
        let mut matched = 0;
        let mut pos = 0;
        let mut step = |c: char, pos: &mut usize, matched: &mut usize| {
            while *matched > 0 && needle[*matched] != c {
                *matched = back[*matched - 1];
            }
            if needle[*matched] == c {
                *matched += 1;
            }
            *pos += 1;
            if *matched == len {
                matches.push((*pos - len, *pos));
                // Go on from the overlap, so "aa" is found twice in "aaa".
                *matched = back[len - 1];
            }
        };
        // Bytes that fold to the needle's first char, for skipping ahead
        // in plain ASCII text; none if that char isn't ASCII.
        let first = needle[0];
        let starts: &[u8] = if first.is_ascii() {
            &[first as u8, first.to_ascii_uppercase() as u8]
        } else {
            &[]
        };
        for chunk in self.rope.chunks() {
            if !chunk.is_ascii() {
                for c in chunk.chars() {
                    step(fold_char(c), &mut pos, &mut matched);
                }
                continue;
            }
            // Most text: one byte is one char, folded by lowercasing.
            let bytes = chunk.as_bytes();
            let mut i = 0;
            while i < bytes.len() {
                if matched == 0 {
                    // Nothing under way: jump to where a match could start.
                    let Some(skip) = bytes[i..].iter().position(|b| starts.contains(b)) else {
                        pos += bytes.len() - i;
                        break;
                    };
                    pos += skip;
                    i += skip;
                }
                step(
                    bytes[i].to_ascii_lowercase() as char,
                    &mut pos,
                    &mut matched,
                );
                i += 1;
            }
        }
        matches
    }

    /// The match `start..end` in its line, to list it: the line's number,
    /// its text on one line without the indent (of a long line, `shown`
    /// chars from up to `before` ahead of the match, with `…` where it was
    /// cut) and the chars of the match in that text.
    pub(crate) fn around(
        &self,
        start: usize,
        end: usize,
        before: usize,
        shown: usize,
    ) -> (usize, String, usize, usize) {
        let line = self.rope.char_to_line(start);
        let line_start = self.rope.line_to_char(line);
        let line_end = line_start + self.line_len_chars(line);
        let near = line_start.max(start.saturating_sub(before));
        // Only a line shown from its start has its indent left out.
        let indent = if near == line_start {
            let lead = self.rope.slice(near..start.min(line_end).max(near));
            lead.chars().take_while(|c| c.is_whitespace()).count()
        } else {
            0
        };
        let first = near + indent;
        let last = line_end.min(first + shown).max(first);
        let mut text = String::new();
        let cut = usize::from(near > line_start);
        if cut > 0 {
            text.push('…');
        }
        let part = self.rope.slice(first..last);
        text.extend(part.chars().map(|c| if c.is_control() { ' ' } else { c }));
        if last < line_end {
            text.push('…');
        }
        let within = |pos: usize| pos.clamp(first, last) - first + cut;
        (line, text, within(start), within(end))
    }

    /// Replaces the chars in `start..end` with `replacement`, as a single
    /// undo step. Moves the cursor to just after the replacement. Returns
    /// `false` (doing nothing) if the range is invalid.
    pub fn replace_range(&mut self, start: usize, end: usize, replacement: &str) -> bool {
        if start > end || end > self.rope.len_chars() {
            return false;
        }
        let old_text = self.remove_range(start, end);
        self.rope_insert(start, replacement);
        self.cursor = start + replacement.chars().count();
        self.push_edit(Edit::Replace {
            at: start,
            old_text,
            new_text: replacement.to_string(),
        });
        self.group_open = false;
        true
    }

    /// Replaces every match of `query` (case- and accent-insensitive, as
    /// in [`Buffer::find_all`]) with `replacement`, as a single undo step.
    /// Overlapping matches are skipped left to right, so "aa" in "aaa"
    /// replaces once. Returns how many matches were replaced.
    pub fn replace_all(&mut self, query: &str, replacement: &str) -> usize {
        let mut ranges = Vec::new();
        for (start, end) in self.find_all(query) {
            if ranges.last().is_none_or(|&(_, prev_end)| start >= prev_end) {
                ranges.push((start, end));
            }
        }
        let Some(&(first_start, _)) = ranges.first() else {
            return 0;
        };
        // Apply from the last match back, so earlier positions stay valid.
        let mut edits = Vec::with_capacity(ranges.len());
        for &(start, end) in ranges.iter().rev() {
            let old_text = self.remove_range(start, end);
            self.rope_insert(start, replacement);
            edits.push(Edit::Replace {
                at: start,
                old_text,
                new_text: replacement.to_string(),
            });
        }
        self.cursor = first_start + replacement.chars().count();
        self.push_edit(Edit::Batch(edits));
        self.group_open = false;
        ranges.len()
    }

    /// Whether there is an edit to undo.
    pub fn can_undo(&self) -> bool {
        !self.undo_stack.is_empty()
    }

    /// Whether there is an undone edit to redo.
    pub fn can_redo(&self) -> bool {
        !self.redo_stack.is_empty()
    }

    /// Reverts the last edit. Returns `false` if there was nothing to undo.
    pub fn undo(&mut self) -> bool {
        let Some(edit) = self.undo_stack.pop() else {
            return false;
        };
        self.revert(&edit);
        self.redo_stack.push(edit);
        self.group_open = false;
        self.block = None;
        true
    }

    /// Reapplies the last undone edit. Returns `false` if there was nothing
    /// to redo.
    pub fn redo(&mut self) -> bool {
        let Some(edit) = self.redo_stack.pop() else {
            return false;
        };
        self.reapply(&edit);
        self.undo_stack.push(edit);
        self.group_open = false;
        self.block = None;
        true
    }

    fn revert(&mut self, edit: &Edit) {
        match edit {
            Edit::Insert { at, text } => {
                let len = text.chars().count();
                self.remove_range(*at, *at + len);
                self.cursor = *at;
            }
            Edit::Delete {
                at,
                text,
                cursor_before,
            } => {
                self.rope_insert(*at, text);
                self.cursor = *cursor_before;
            }
            Edit::Replace {
                at,
                old_text,
                new_text,
            } => {
                let new_len = new_text.chars().count();
                self.remove_range(*at, *at + new_len);
                self.rope_insert(*at, old_text);
                self.cursor = *at + old_text.chars().count();
            }
            Edit::Batch(edits) => {
                for edit in edits.iter().rev() {
                    self.revert(edit);
                }
            }
        }
    }

    fn reapply(&mut self, edit: &Edit) {
        match edit {
            Edit::Insert { at, text } => {
                self.rope_insert(*at, text);
                self.cursor = *at + text.chars().count();
            }
            Edit::Delete { at, text, .. } => {
                let len = text.chars().count();
                self.remove_range(*at, *at + len);
                self.cursor = *at;
            }
            Edit::Replace {
                at,
                old_text,
                new_text,
            } => {
                let old_len = old_text.chars().count();
                self.remove_range(*at, *at + old_len);
                self.rope_insert(*at, new_text);
                self.cursor = *at + new_text.chars().count();
            }
            Edit::Batch(edits) => {
                for edit in edits {
                    self.reapply(edit);
                }
            }
        }
    }
}

/// The only char of `text`, or `None` if it has zero or several.
fn single_char(text: &str) -> Option<char> {
    let mut chars = text.chars();
    let c = chars.next()?;
    chars.next().is_none().then_some(c)
}

impl Default for Buffer {
    fn default() -> Self {
        Self::new()
    }
}

/// The text in an age file, and the public key of the key that opened it.
#[cfg(feature = "encryption")]
fn decrypt_file(bytes: &[u8], keys: &mut Keys) -> io::Result<(String, String)> {
    // Before the key: a password file needs no key file to exist.
    if crypt::is_password_file(bytes) {
        return Err(crypt::CryptError::NeedsPassword.into());
    }
    let key = keys.key()?;
    Ok((crypt::decrypt(bytes, key)?, key.public()))
}

#[cfg(not(feature = "encryption"))]
fn decrypt_file(_bytes: &[u8], _keys: &mut Keys) -> io::Result<(String, String)> {
    Err(crypt::CryptError::Unsupported.into())
}

#[cfg(feature = "encryption")]
fn decrypt_password_file(bytes: &[u8], password: &Password) -> io::Result<String> {
    crypt::decrypt_with_password(bytes, password)
}

#[cfg(not(feature = "encryption"))]
fn decrypt_password_file(_bytes: &[u8], _password: &Password) -> io::Result<String> {
    Err(crypt::CryptError::Unsupported.into())
}

#[cfg(feature = "encryption")]
fn encrypt_text(text: &str, encryption: &Encryption) -> io::Result<Vec<u8>> {
    crypt::encrypt_as(text, encryption)
}

#[cfg(not(feature = "encryption"))]
fn encrypt_text(_text: &str, _encryption: &Encryption) -> io::Result<Vec<u8>> {
    Err(crypt::CryptError::Unsupported.into())
}

/// The public key to encrypt a new file to, the key made first if needed.
#[cfg(feature = "encryption")]
fn own_public_key(keys: &mut Keys) -> io::Result<(String, bool)> {
    let (key, created) = keys.key_or_create()?;
    Ok((key.public(), created))
}

#[cfg(not(feature = "encryption"))]
fn own_public_key(_keys: &mut Keys) -> io::Result<(String, bool)> {
    Err(crypt::CryptError::Unsupported.into())
}

/// Writes `bytes` to a temporary file beside `path`, then moves it over
/// `path`, keeping an existing file's permissions.
pub(crate) fn write_replacing(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let name = path.file_name().ok_or(io::ErrorKind::InvalidInput)?;
    let mut temp_name = std::ffi::OsString::from(".");
    temp_name.push(name);
    temp_name.push(".aued-tmp");
    let temp = path.with_file_name(temp_name);
    let result = (|| {
        let mut file = fs::File::create(&temp)?;
        io::Write::write_all(&mut file, bytes)?;
        file.sync_all()?;
        if let Ok(meta) = fs::metadata(path) {
            fs::set_permissions(&temp, meta.permissions())?;
        }
        fs::rename(&temp, path)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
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
    fn a_windows_1252_file_saves_back_in_it_or_asks_to_change() {
        use crate::encoding::Unencodable;
        let path = temp_path("log.txt");
        let banner = b"\xa6 \x95 MobaXterm Personal Edition v25.3 \x95 \xa6\r\n";
        fs::write(&path, banner).unwrap();
        let mut buf = Buffer::open(&path).unwrap();
        assert_eq!(buf.encoding(), Encoding::Windows1252);
        assert_eq!(buf.text(), "¦ • MobaXterm Personal Edition v25.3 • ¦\r\n");
        assert!(!buf.is_dirty());
        buf.move_document_end();
        buf.insert("año €");
        buf.save().unwrap();
        let mut expected = banner.to_vec();
        expected.extend_from_slice(b"a\xf1o \x80");
        assert_eq!(fs::read(&path).unwrap(), expected, "still Windows-1252");

        // What it can't hold: refused, and the file is as it was.
        assert_eq!(buf.unencodable(), None);
        buf.insert(" 中文");
        assert_eq!(buf.unencodable(), Some('中'));
        let e = buf.save().unwrap_err();
        assert_eq!(Unencodable::of(&e).map(|u| u.ch), Some('中'));
        assert!(buf.is_dirty());
        assert_eq!(fs::read(&path).unwrap(), expected);

        // Changing to UTF-8 is unsaved until saved, then it is UTF-8.
        buf.undo();
        assert!(!buf.is_dirty());
        buf.set_encoding(Encoding::Utf8);
        assert!(buf.is_dirty(), "the file would change");
        buf.redo();
        buf.save().unwrap();
        assert!(!buf.is_dirty());
        let text = "¦ • MobaXterm Personal Edition v25.3 • ¦\r\naño € 中文";
        assert_eq!(fs::read_to_string(&path).unwrap(), text);
        assert_eq!(Buffer::open(&path).unwrap().encoding(), Encoding::Utf8);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_utf_16_file_saves_back_in_it() {
        let path = temp_path("notepad.txt");
        let bytes = crate::encoding::encode("año\r\n", Encoding::Utf16Le).unwrap();
        fs::write(&path, &bytes).unwrap();
        let mut buf = Buffer::open(&path).unwrap();
        assert_eq!(buf.encoding(), Encoding::Utf16Le);
        assert_eq!(buf.text(), "año\r\n");
        buf.move_document_end();
        buf.insert("中文");
        buf.save().unwrap();
        assert_eq!(
            fs::read(&path).unwrap(),
            crate::encoding::encode("año\r\n中文", Encoding::Utf16Le).unwrap()
        );
        let _ = fs::remove_file(&path);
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
        buf.insert("a\r\n你好\nz");
        buf.goto_line(1);

        // Without the line break, \n or \r\n.
        assert_eq!(buf.copy_line(0), Some("你好".to_string()));
        assert_eq!(buf.copy_line(-1), Some("a".to_string()));
        assert_eq!(buf.copy_line(1), Some("z".to_string()));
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
    fn find_all_agrees_with_a_plain_search() {
        // The old way: fold everything, then compare at every position.
        fn plain(text: &str, query: &str) -> Vec<(usize, usize)> {
            let hay: Vec<char> = text.chars().map(fold_char).collect();
            let needle: Vec<char> = query.chars().map(fold_char).collect();
            if needle.is_empty() || needle.len() > hay.len() {
                return Vec::new();
            }
            (0..=hay.len() - needle.len())
                .filter(|&s| hay[s..s + needle.len()] == needle[..])
                .map(|s| (s, s + needle.len()))
                .collect()
        }
        // Long enough for the rope to hold it in many chunks.
        let mut text = String::new();
        for i in 0..3000 {
            text.push_str(["aab", "aaab", "Ába ", "你好你", "abab\n"][i % 5]);
        }
        let mut buf = Buffer::new();
        buf.insert(&text);
        for query in [
            "a",
            "aa",
            "aab",
            "abab",
            "aba",
            "ABA",
            "你好",
            "好你好",
            "b\na",
            "zz",
        ] {
            assert_eq!(buf.find_all(query), plain(&text, query), "{query}");
        }
        assert_eq!(buf.find_all(&text), vec![(0, text.chars().count())]);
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
    fn select_all_and_cut() {
        let mut buf = Buffer::new();
        assert!(!buf.can_undo() && !buf.can_redo());
        assert_eq!(buf.cut(), None, "no mark");
        buf.insert("uno dos 你好");
        assert!(buf.can_undo());
        buf.set_mark(4);
        buf.set_cursor(4);
        assert_eq!(buf.cut(), None, "nothing between mark and cursor");
        buf.set_cursor(8);
        assert_eq!(buf.cut().as_deref(), Some("dos "));
        assert_eq!(buf.text(), "uno 你好");
        assert_eq!((buf.cursor(), buf.mark()), (4, None));
        assert!(buf.undo());
        assert_eq!(buf.text(), "uno dos 你好", "one undo step");
        assert!(buf.can_redo());
        buf.select_all();
        assert_eq!(buf.selection_range(), Some((0, 10)));
        assert_eq!(buf.cut().as_deref(), Some("uno dos 你好"));
        assert_eq!(buf.text(), "");
    }

    #[test]
    fn select_to_start_and_end() {
        let mut buf = Buffer::new();
        assert!(!buf.select_to_start() && !buf.select_to_end(), "empty");
        buf.insert(
            "uno
dos 你好",
        );
        assert!(!buf.select_to_end(), "already at the end");
        assert_eq!(buf.mark(), None);
        buf.set_cursor(5);
        assert!(buf.select_to_start());
        assert_eq!((buf.mark(), buf.cursor()), (Some(0), 5), "cursor stays");
        assert_eq!(
            buf.selected_text().as_deref(),
            Some(
                "uno
d"
            )
        );
        assert!(buf.select_to_end());
        assert_eq!((buf.mark(), buf.cursor()), (Some(10), 5));
        assert_eq!(buf.cut().as_deref(), Some("os 你好"));
        assert_eq!(
            buf.text(),
            "uno
d"
        );
        buf.set_cursor(0);
        assert!(!buf.select_to_start(), "already at the start");
        buf.toggle_block();
        assert!(buf.select_to_end());
        assert!(buf.block().is_none(), "a column selection ends");
    }

    #[test]
    fn replacing_the_selection() {
        let mut buf = Buffer::new();
        buf.insert("uno dos tres");
        assert!(!buf.replace_selection("x"), "no mark");
        buf.set_mark(4);
        buf.set_cursor(4);
        assert!(!buf.replace_selection("x"), "nothing between");
        assert_eq!(buf.mark(), Some(4), "left as it was");
        buf.set_cursor(8);
        assert!(buf.replace_selection("2 "));
        assert_eq!(buf.text(), "uno 2 tres");
        assert_eq!((buf.cursor(), buf.mark()), (6, None));
        assert!(buf.undo());
        assert_eq!(buf.text(), "uno dos tres", "one undo step");
        buf.select_all();
        assert!(buf.replace_selection(""));
        assert_eq!(buf.text(), "");
    }

    #[test]
    fn select_word_and_line() {
        let mut buf = Buffer::new();
        assert!(!buf.select_word() && !buf.select_line(), "empty");
        buf.insert("uno dos\ntres, 你好\n");
        buf.set_cursor(5);
        assert!(buf.select_word());
        assert_eq!(buf.selected_text().as_deref(), Some("dos"));
        assert_eq!(buf.cursor(), 7);
        assert!(buf.select_line());
        assert_eq!(buf.selected_text().as_deref(), Some("uno dos\n"));
        assert_eq!(buf.cursor(), 8, "at the start of the next line");
        buf.clear_mark();
        buf.set_cursor(13);
        assert!(!buf.select_word(), "on the space after the comma");
        assert_eq!(buf.mark(), None);
        buf.set_cursor(14);
        assert!(buf.select_word());
        assert_eq!(buf.selected_text().as_deref(), Some("你好"));
        assert!(buf.select_line());
        assert_eq!(buf.cut().as_deref(), Some("tres, 你好\n"));
        assert_eq!(buf.text(), "uno dos\n");
        assert!(!buf.select_line(), "the empty last line");
        buf.insert("fin");
        assert!(buf.select_line());
        assert_eq!(buf.selected_text().as_deref(), Some("fin"), "no break");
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

    /// Types `text` one char at a time, the way the console sends keys.
    fn type_str(buf: &mut Buffer, text: &str) {
        for c in text.chars() {
            buf.insert(&c.to_string());
        }
    }

    #[test]
    fn typing_undoes_one_word_at_a_time() {
        let mut buf = Buffer::new();
        type_str(&mut buf, "café niño 🙂🙂");
        assert!(buf.undo());
        assert_eq!(buf.text(), "café niño ");
        assert!(buf.undo());
        assert_eq!(buf.text(), "café ");
        assert!(buf.undo());
        assert_eq!(buf.text(), "");
        assert!(!buf.undo());

        assert!(buf.redo());
        assert_eq!(buf.text(), "café ");
        assert_eq!(buf.cursor(), 5);
        assert!(buf.redo());
        assert!(buf.redo());
        assert_eq!(buf.text(), "café niño 🙂🙂");
        assert!(!buf.redo());
    }

    #[test]
    fn chinese_without_spaces_and_line_breaks_group_correctly() {
        let mut buf = Buffer::new();
        type_str(&mut buf, "你好\n世界");
        assert!(buf.undo());
        assert_eq!(buf.text(), "你好\n");
        assert!(buf.undo(), "the line break is its own step");
        assert_eq!(buf.text(), "你好");
        assert!(buf.undo());
        assert_eq!(buf.text(), "");
    }

    #[test]
    fn moving_the_cursor_ends_the_typing_group() {
        let mut buf = Buffer::new();
        type_str(&mut buf, "ab");
        buf.move_left(1);
        buf.move_right(1);
        type_str(&mut buf, "cd");
        assert!(buf.undo());
        assert_eq!(buf.text(), "ab");
        assert!(buf.undo());
        assert_eq!(buf.text(), "");
    }

    #[test]
    fn pastes_are_never_merged_with_typing() {
        let mut buf = Buffer::new();
        type_str(&mut buf, "ab");
        buf.insert("pegado");
        type_str(&mut buf, "cd");
        assert!(buf.undo());
        assert_eq!(buf.text(), "abpegado");
        assert!(buf.undo());
        assert_eq!(buf.text(), "ab");
    }

    #[test]
    fn backspaces_undo_one_word_at_a_time() {
        let mut buf = Buffer::new();
        buf.insert("hola mundo ñ");
        for _ in 0..9 {
            buf.delete_backward(1);
        }
        assert_eq!(buf.text(), "hol");
        assert!(buf.undo());
        assert_eq!(buf.text(), "hola ");
        assert_eq!(buf.cursor(), 5);
        assert!(buf.undo());
        assert_eq!(buf.text(), "hola mundo ");
        assert!(buf.undo());
        assert_eq!(buf.text(), "hola mundo ñ");
        assert_eq!(
            buf.cursor(),
            12,
            "cursor returns to where Backspace started"
        );
    }

    #[test]
    fn delete_key_presses_undo_one_word_at_a_time() {
        let mut buf = Buffer::new();
        buf.insert("año nuevo");
        buf.move_document_start();
        for _ in 0..6 {
            buf.delete_forward(1);
        }
        assert_eq!(buf.text(), "evo");
        assert!(buf.undo());
        assert_eq!(buf.text(), "nuevo");
        assert!(buf.undo());
        assert_eq!(buf.text(), "año nuevo");
        assert_eq!(buf.cursor(), 0);
    }

    #[test]
    fn undo_back_to_the_saved_state_is_clean() {
        let path = temp_path("saved_state.txt");
        let mut buf = Buffer::new();
        type_str(&mut buf, "hola");
        buf.save_as(&path).unwrap();
        assert!(!buf.is_dirty());

        type_str(&mut buf, "!");
        assert!(buf.is_dirty());
        assert!(buf.undo());
        assert_eq!(buf.text(), "hola", "typing after a save is a new step");
        assert!(!buf.is_dirty());

        assert!(buf.undo());
        assert!(buf.is_dirty(), "earlier than the save is dirty too");
        assert!(buf.redo());
        assert!(!buf.is_dirty());

        let _ = fs::remove_file(&path);
    }

    #[test]
    fn saved_state_lost_to_a_new_edit_stays_dirty() {
        let path = temp_path("lost_state.txt");
        let mut buf = Buffer::new();
        type_str(&mut buf, "uno");
        buf.save_as(&path).unwrap();
        assert!(buf.undo());
        type_str(&mut buf, "dos");
        assert!(buf.undo());
        assert_eq!(buf.text(), "");
        assert!(buf.is_dirty(), "the saved text can't be reached any more");

        let _ = fs::remove_file(&path);
    }

    #[test]
    fn opened_and_new_buffers_start_clean() {
        assert!(!Buffer::new().is_dirty());
        let path = temp_path("opened_clean.txt");
        fs::write(&path, "texto").unwrap();
        let mut buf = Buffer::open(&path).unwrap();
        assert!(!buf.is_dirty());
        type_str(&mut buf, "x");
        assert!(buf.undo());
        assert!(!buf.is_dirty());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn undo_keeps_the_mark_inside_the_text() {
        let mut buf = Buffer::new();
        buf.insert("你好世界");
        buf.toggle_mark();
        assert_eq!(buf.mark(), Some(4));
        assert!(buf.undo());
        assert_eq!(buf.mark(), Some(0));
        assert_eq!(buf.selected_text(), Some(String::new()));
    }

    #[test]
    fn deleting_text_keeps_the_mark_inside_the_text() {
        let mut buf = Buffer::new();
        buf.insert("abc");
        buf.toggle_mark();
        buf.move_document_start();
        buf.delete_forward(3);
        assert_eq!(buf.mark(), Some(0));
        assert_eq!(buf.selected_text(), Some(String::new()));
    }

    /// Puts the mark at `mark` and the cursor at `cursor`.
    fn mark_at(buf: &mut Buffer, mark: usize, cursor: usize) {
        buf.set_cursor(mark);
        buf.toggle_mark();
        buf.set_cursor(cursor);
    }

    #[test]
    fn typing_before_the_mark_keeps_the_same_selection() {
        let mut buf = Buffer::new();
        buf.insert("uno dos 你好");
        mark_at(&mut buf, 4, 12);
        assert_eq!(buf.selected_text().as_deref(), Some("dos 你好"));

        buf.set_cursor(0);
        type_str(&mut buf, "¡ñ🙂");
        assert_eq!(buf.mark(), Some(7));
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("dos 你好"));
    }

    #[test]
    fn pasting_before_the_mark_keeps_the_same_selection() {
        let mut buf = Buffer::new();
        buf.insert("abc def");
        mark_at(&mut buf, 4, 7);
        buf.set_cursor(0);
        buf.insert("pegado ");
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("def"));
    }

    #[test]
    fn typing_at_or_after_the_mark_does_not_move_it() {
        let mut buf = Buffer::new();
        buf.insert("abc");
        mark_at(&mut buf, 1, 1);
        type_str(&mut buf, "xy");
        assert_eq!(buf.mark(), Some(1));
        assert_eq!(buf.selected_text().as_deref(), Some("xy"));
    }

    #[test]
    fn deleting_before_the_mark_pulls_it_back() {
        let mut buf = Buffer::new();
        buf.insert("añadir texto");
        mark_at(&mut buf, 7, 12);
        buf.set_cursor(3);
        buf.delete_backward(3);
        assert_eq!(buf.mark(), Some(4));
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("texto"));
    }

    #[test]
    fn deleting_a_range_containing_the_mark_moves_it_to_the_start() {
        let mut buf = Buffer::new();
        buf.insert("0123456789");
        mark_at(&mut buf, 5, 5);
        buf.set_cursor(3);
        buf.delete_forward(4);
        assert_eq!(buf.text(), "012789");
        assert_eq!(buf.mark(), Some(3));
    }

    #[test]
    fn replacing_before_the_mark_shifts_it_by_the_length_change() {
        let mut buf = Buffer::new();
        buf.insert("ab cd ef");
        mark_at(&mut buf, 6, 8);
        assert!(buf.replace_range(0, 2, "你好世界"));
        assert_eq!(buf.mark(), Some(8));
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("ef"));
    }

    #[test]
    fn undo_and_redo_before_the_mark_keep_the_same_selection() {
        let mut buf = Buffer::new();
        buf.insert("uno dos");
        mark_at(&mut buf, 4, 7);
        buf.set_cursor(0);
        buf.insert("cero ");
        assert_eq!(buf.mark(), Some(9));

        assert!(buf.undo(), "undo the paste before the mark");
        assert_eq!(buf.mark(), Some(4));
        assert!(buf.redo());
        assert_eq!(buf.mark(), Some(9));
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("dos"));
    }

    #[test]
    fn undo_that_removes_the_text_up_to_the_mark_leaves_it_there() {
        // Once the text before the mark is gone, nothing records which side
        // of a later insert the mark was on, so redo inserting exactly at
        // the mark follows the usual rule and leaves the mark in place.
        let mut buf = Buffer::new();
        buf.insert("fin");
        buf.set_cursor(0);
        buf.insert("inicio ");
        mark_at(&mut buf, 7, 10);
        assert!(buf.undo());
        assert_eq!(buf.mark(), Some(0));
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("fin"));
        assert!(buf.redo());
        assert_eq!(buf.mark(), Some(0));
    }

    #[test]
    fn replace_all_ignores_case_and_accents_and_is_one_undo_step() {
        let mut buf = Buffer::new();
        buf.insert("Café, cafe y CAFÉ con 你好");
        assert_eq!(buf.replace_all("cafe", "té"), 3);
        assert_eq!(buf.text(), "té, té y té con 你好");
        assert!(buf.is_dirty());

        assert!(buf.undo());
        assert_eq!(buf.text(), "Café, cafe y CAFÉ con 你好");
        assert!(buf.undo(), "the earlier insert is the only other step");
        assert_eq!(buf.text(), "");
        assert!(!buf.undo());
        assert!(buf.redo());
        assert!(buf.redo());
        assert_eq!(buf.text(), "té, té y té con 你好");
    }

    #[test]
    fn replace_all_with_no_matches_changes_nothing() {
        let mut buf = Buffer::new();
        buf.insert("hola");
        assert_eq!(buf.replace_all("adiós", "x"), 0);
        assert_eq!(buf.replace_all("", "x"), 0);
        assert_eq!(buf.text(), "hola");
        assert!(buf.undo());
        assert_eq!(buf.text(), "", "no empty step was recorded");
    }

    #[test]
    fn replace_all_with_text_containing_the_query_does_not_loop() {
        let mut buf = Buffer::new();
        buf.insert("a-a-a");
        assert_eq!(buf.replace_all("a", "aa"), 3);
        assert_eq!(buf.text(), "aa-aa-aa");
    }

    #[test]
    fn replace_all_skips_overlapping_matches() {
        let mut buf = Buffer::new();
        buf.insert("aaa");
        assert_eq!(buf.replace_all("aa", "b"), 1);
        assert_eq!(buf.text(), "ba");
    }

    #[test]
    fn replace_all_handles_emoji_and_moves_the_mark_along() {
        let mut buf = Buffer::new();
        buf.insert("🙂 x 🙂 fin");
        mark_at(&mut buf, 6, 9);
        assert_eq!(buf.replace_all("🙂", "ñañ"), 2);
        assert_eq!(buf.text(), "ñañ x ñañ fin");
        assert_eq!(buf.mark(), Some(10));
        buf.move_document_end();
        assert_eq!(buf.selected_text().as_deref(), Some("fin"));
    }

    /// Cursor positions visited by pressing a word move until it stops.
    fn word_stops(buf: &mut Buffer, right: bool) -> Vec<usize> {
        let mut stops = Vec::new();
        loop {
            let before = buf.cursor();
            if right {
                buf.move_word_right();
            } else {
                buf.move_word_left();
            }
            if buf.cursor() == before {
                return stops;
            }
            stops.push(buf.cursor());
        }
    }

    #[test]
    fn word_right_stops_at_each_word_start_then_the_end() {
        let mut buf = Buffer::new();
        // "¡Hola, niño!" = 12 chars, then "\n", then "año_2026 🙂 fin" from 13.
        buf.insert("¡Hola, niño!\naño_2026 🙂 fin");
        buf.move_document_start();
        assert_eq!(word_stops(&mut buf, true), vec![1, 7, 13, 24, 27]);
        assert_eq!(buf.cursor(), buf.len_chars());
    }

    #[test]
    fn word_left_stops_at_each_word_start_then_the_start() {
        let mut buf = Buffer::new();
        buf.insert("¡Hola, niño!\naño_2026 🙂 fin");
        assert_eq!(word_stops(&mut buf, false), vec![24, 13, 7, 1, 0]);
    }

    #[test]
    fn word_moves_from_the_middle_of_a_word() {
        let mut buf = Buffer::new();
        buf.insert("uno dos tres");
        buf.set_cursor(5); // inside "dos"
        buf.move_word_right();
        assert_eq!(buf.cursor(), 8);
        buf.set_cursor(5);
        buf.move_word_left();
        assert_eq!(buf.cursor(), 4, "start of the current word first");
        buf.move_word_left();
        assert_eq!(buf.cursor(), 0);
    }

    #[test]
    fn word_moves_cross_blank_lines() {
        let mut buf = Buffer::new();
        buf.insert("fin\n\n\n  inicio");
        buf.move_document_start();
        buf.move_word_right();
        assert_eq!(buf.cursor(), 8);
        buf.move_word_left();
        assert_eq!(buf.cursor(), 0);
    }

    #[test]
    fn chinese_without_spaces_moves_as_one_word_for_now() {
        let mut buf = Buffer::new();
        buf.insert("你好世界。再见");
        buf.move_document_start();
        assert_eq!(word_stops(&mut buf, true), vec![5, 7]);
    }

    #[test]
    fn word_moves_on_empty_text_stay_put() {
        let mut buf = Buffer::new();
        buf.move_word_right();
        buf.move_word_left();
        assert_eq!(buf.cursor(), 0);
        buf.insert("  ...  ");
        buf.move_word_left();
        assert_eq!(buf.cursor(), 0, "no word: goes to the start");
        buf.move_word_right();
        assert_eq!(buf.cursor(), 7, "no word: goes to the end");
    }

    #[test]
    fn word_moves_extend_the_selection_and_end_typing_groups() {
        let mut buf = Buffer::new();
        type_str(&mut buf, "copiar esto");
        buf.move_document_start();
        buf.toggle_mark();
        buf.move_word_right();
        assert_eq!(buf.selected_text().as_deref(), Some("copiar "));
        buf.clear_mark();
        buf.move_document_end();
        type_str(&mut buf, "x");
        buf.move_word_left();
        buf.move_document_end();
        type_str(&mut buf, "y");
        assert!(buf.undo());
        assert_eq!(buf.text(), "copiar estox");
    }

    #[test]
    fn set_mark_clamps_and_selects_up_to_the_cursor() {
        let mut buf = Buffer::new();
        buf.insert("año 你好");
        buf.set_mark(100);
        assert_eq!(buf.mark(), Some(6));
        buf.set_mark(4);
        assert_eq!(buf.selected_text().as_deref(), Some("你好"));
    }

    #[test]
    fn word_range_at_finds_the_word_under_a_position() {
        let mut buf = Buffer::new();
        buf.insert("¡Hola, niño_2! 🙂 你好");
        assert_eq!(buf.word_range_at(2), Some((1, 5)), "inside Hola");
        assert_eq!(buf.word_range_at(1), Some((1, 5)), "first char");
        assert_eq!(buf.word_range_at(5), Some((1, 5)), "just after Hola");
        assert_eq!(buf.word_range_at(9), Some((7, 13)), "niño_2");
        assert_eq!(buf.word_range_at(0), None, "on ¡");
        assert_eq!(buf.word_range_at(15), None, "on the emoji");
        assert_eq!(buf.word_range_at(19), Some((17, 19)), "end of text");
        assert_eq!(buf.word_range_at(500), Some((17, 19)), "clamped");
    }

    #[test]
    fn delete_backward_at_start_is_noop() {
        let mut buf = Buffer::new();
        buf.insert("a");
        buf.move_left(1);
        buf.delete_backward(1);
        assert_eq!(buf.text(), "a");
    }

    #[cfg(feature = "encryption")]
    mod encrypted {
        use super::*;
        use crate::crypt::CryptError;

        /// A folder with a settings-like place for the key.
        fn folder(name: &str) -> PathBuf {
            let dir = temp_path(name);
            fs::create_dir_all(&dir).unwrap();
            dir
        }

        fn reason(e: io::Error) -> Option<CryptError> {
            CryptError::of(&e)
        }

        #[test]
        fn a_windows_1252_file_saved_encrypted_is_utf_8_inside() {
            let dir = folder("enc_1252");
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            fs::write(dir.join("log.txt"), b"a\xf1o").unwrap();
            let mut buffer = Buffer::open(dir.join("log.txt")).unwrap();
            assert_eq!(buffer.encoding(), Encoding::Windows1252);
            buffer.insert("中 ");
            let path = dir.join("log.txt.age");
            buffer.save_as_with(&path, &mut keys).unwrap();
            assert_eq!(buffer.encoding(), Encoding::Utf8);
            assert!(!buffer.is_dirty());
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            assert_eq!(
                Buffer::open_with(&path, &mut keys).unwrap().text(),
                "中 año"
            );
            fs::remove_dir_all(&dir).unwrap();
        }

        #[test]
        fn a_name_ending_in_age_saves_encrypted_and_makes_the_key_once() {
            let dir = folder("enc_new");
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            let mut buffer = Buffer::new();
            buffer.insert("secreto 秘密");
            let path = dir.join("notes.txt.age");

            assert!(buffer.save_as_with(&path, &mut keys).unwrap(), "made");
            assert!(buffer.is_encrypted());
            assert!(!buffer.is_dirty());
            let bytes = fs::read(&path).unwrap();
            assert!(crypt::is_age(&bytes));
            assert!(!String::from_utf8_lossy(&bytes).contains("secreto"));
            assert!(dir.join("key.txt").exists());

            // Opened again with a fresh holder, as on the next start.
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            let mut opened = Buffer::open_with(&path, &mut keys).unwrap();
            assert_eq!(opened.text(), "secreto 秘密");
            assert!(opened.is_encrypted());
            assert!(!opened.is_dirty());

            // Ctrl+S keeps it encrypted, and leaves no temporary file.
            opened.move_document_end();
            opened.insert("!");
            opened.save().unwrap();
            assert!(crypt::is_age(&fs::read(&path).unwrap()));
            let names: Vec<_> = fs::read_dir(&dir)
                .unwrap()
                .map(|e| e.unwrap().file_name())
                .collect();
            assert_eq!(names.len(), 2, "the key and the file: {names:?}");
            let again = Buffer::open_with(&path, &mut keys).unwrap();
            assert_eq!(again.text(), "secreto 秘密!");

            // Another .age name: the same key, not a new one.
            let mut other = Buffer::new();
            let made = other
                .save_as_with(dir.join("other.age"), &mut keys)
                .unwrap();
            assert!(!made);
            fs::remove_dir_all(&dir).unwrap();
        }

        #[test]
        fn once_encrypted_it_stays_encrypted_under_any_name() {
            let dir = folder("enc_stays");
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            let mut buffer = Buffer::new();
            buffer.insert("x");
            buffer.save_as_with(dir.join("a.age"), &mut keys).unwrap();
            buffer.save_as_with(dir.join("b.txt"), &mut keys).unwrap();
            assert!(crypt::is_age(&fs::read(dir.join("b.txt")).unwrap()));

            // A plain buffer under a plain name stays plain.
            let mut plain = Buffer::new();
            plain.insert("y");
            assert!(!plain.save_as_with(dir.join("c.txt"), &mut keys).unwrap());
            assert_eq!(fs::read_to_string(dir.join("c.txt")).unwrap(), "y");
            assert!(!plain.is_encrypted());
            fs::remove_dir_all(&dir).unwrap();
        }

        #[test]
        fn opening_says_why_it_failed() {
            let dir = folder("enc_fail");
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            let mut buffer = Buffer::new();
            buffer.insert("x");
            let path = dir.join("a.age");
            buffer.save_as_with(&path, &mut keys).unwrap();

            let no_file = Keys::new(Some(dir.join("missing.txt")));
            assert_eq!(
                reason(Buffer::open_with(&path, &mut { no_file }).err().unwrap()),
                Some(CryptError::NoKey)
            );
            assert_eq!(
                reason(Buffer::open(&path).err().unwrap()),
                Some(CryptError::NoKey),
                "no keys at all"
            );
            let other = dir.join("other-key.txt");
            crypt::Key::generate().save_new(&other).unwrap();
            assert_eq!(
                reason(
                    Buffer::open_with(&path, &mut Keys::new(Some(other)))
                        .err()
                        .unwrap()
                ),
                Some(CryptError::WrongKey)
            );

            // Binary data is not an encryption problem.
            fs::write(dir.join("data.bin"), [0xe9, 0x00]).unwrap();
            let e = Buffer::open_with(dir.join("data.bin"), &mut keys)
                .err()
                .unwrap();
            assert_eq!(e.kind(), io::ErrorKind::InvalidData);
            assert_eq!(reason(e), None);
            fs::remove_dir_all(&dir).unwrap();
        }

        #[test]
        fn a_password_file_opens_and_saves_with_its_password() {
            let dir = folder("enc_password");
            let mut buffer = Buffer::new();
            buffer.insert("clave 密码");
            let path = dir.join("notes.txt");
            buffer
                .save_as_with_password(&path, "correct horse")
                .unwrap();
            assert!(buffer.is_encrypted());
            assert!(buffer.has_password());
            assert!(!buffer.is_dirty());
            let bytes = fs::read(&path).unwrap();
            assert!(crypt::is_age(&bytes), "encrypted whatever the name");
            assert!(crypt::is_password_file(&bytes));
            assert!(!String::from_utf8_lossy(&bytes).contains("clave"));
            assert_eq!(fs::read_dir(&dir).unwrap().count(), 1, "no key file");

            // Without the password it says so, even with no key at all.
            let mut keys = Keys::new(None);
            assert_eq!(
                reason(Buffer::open_with(&path, &mut keys).err().unwrap()),
                Some(CryptError::NeedsPassword)
            );
            assert_eq!(
                reason(Buffer::open_with_password(&path, "wrong").err().unwrap()),
                Some(CryptError::WrongPassword)
            );

            let mut opened = Buffer::open_with_password(&path, "correct horse").unwrap();
            assert_eq!(opened.text(), "clave 密码");
            assert!(opened.has_password());
            assert!(!opened.is_dirty());

            // Ctrl+S, and Save as to an .age name, keep the password.
            opened.move_document_end();
            opened.insert("!");
            opened.save().unwrap();
            let other = dir.join("other.age");
            assert!(!opened.save_as_with(&other, &mut keys).unwrap());
            for file in [&path, &other] {
                let again = Buffer::open_with_password(file, "correct horse").unwrap();
                assert_eq!(again.text(), "clave 密码!");
            }
            fs::remove_dir_all(&dir).unwrap();
        }

        #[test]
        fn keys_and_passwords_switch_only_when_asked() {
            let dir = folder("enc_switch");
            let mut keys = Keys::new(Some(dir.join("key.txt")));
            let mut buffer = Buffer::new();
            buffer.insert("x");
            let path = dir.join("a.age");
            buffer.save_as_with(&path, &mut keys).unwrap();
            assert!(!buffer.has_password());

            // A key file is not opened by a password.
            assert_eq!(
                reason(Buffer::open_with_password(&path, "pw").err().unwrap()),
                Some(CryptError::WrongPassword)
            );
            // A plain file opens as usual with or without one.
            fs::write(dir.join("plain.txt"), "p").unwrap();
            let plain = Buffer::open_with_password(dir.join("plain.txt"), "pw").unwrap();
            assert_eq!(plain.text(), "p");
            assert!(!plain.is_encrypted());

            // From the key to a password, on request.
            buffer.save_as_with_password(&path, "pw").unwrap();
            assert!(buffer.has_password());
            let opened = Buffer::open_with_password(&path, "pw").unwrap();
            assert_eq!(opened.text(), "x");

            // An .age name doesn't switch it back to the key.
            buffer.save_as_with(&path, &mut keys).unwrap();
            let e = Buffer::open_with(&path, &mut keys).err().unwrap();
            assert_eq!(reason(e), Some(CryptError::NeedsPassword));

            // A failed save keeps the encryption it had.
            let nowhere = dir.join("missing").join("b.age");
            let e = buffer.save_as_with_password(&nowhere, "other").unwrap_err();
            assert_eq!(e.kind(), io::ErrorKind::NotFound);
            assert!(buffer.has_password());
            buffer.save().unwrap();
            assert_eq!(Buffer::open_with_password(&path, "pw").unwrap().text(), "x");
            fs::remove_dir_all(&dir).unwrap();
        }

        #[test]
        fn without_a_place_for_the_key_a_new_age_file_fails_unencrypted() {
            let dir = folder("enc_nowhere");
            let mut keys = Keys::new(None);
            let mut buffer = Buffer::new();
            buffer.insert("x");
            let e = buffer
                .save_as_with(dir.join("a.age"), &mut keys)
                .unwrap_err();
            assert_eq!(reason(e), Some(CryptError::NoKey));
            assert!(!buffer.is_encrypted());
            assert!(!dir.join("a.age").exists(), "nothing written in plain");
            fs::remove_dir_all(&dir).unwrap();
        }
    }
}
