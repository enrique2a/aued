use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::buffer::{Buffer, Caret, PreparedSave, SaveHow};
use crate::crypt::Keys;

mod find;
mod groups;

pub use find::{TabMatch, TabMatches, MAX_TAB_MATCHES};
pub use groups::{GroupSide, MAX_COLUMNS, MAX_ROWS};

/// A collection of open documents (tabs), with one active at a time.
///
/// Always holds at least one buffer; closing the last one replaces it with
/// a fresh empty buffer instead of leaving the workspace empty.
///
/// Each tab has an id that never changes and is never reused, so an
/// interface can keep its own state per tab (such as the scroll position)
/// while tabs move and close.
///
/// The window may be split into groups (views), as VS Code does: up to
/// [`MAX_COLUMNS`] columns of up to [`MAX_ROWS`] groups each. Each group
/// holds tabs of its own and shows one of them; a document can be in
/// several groups at once (a clone), each with its own cursor and
/// selection in it. The focused group's tab is the active tab. See
/// [`Workspace::split_right`].
pub struct Workspace {
    buffers: Vec<Buffer>,
    /// Alongside `buffers`, one per tab.
    tabs: Vec<TabMeta>,
    next_id: u64,
    active: usize,
    /// The groups, column by column and top to bottom in each;
    /// `views[focused]` shows the active tab. Every tab is in one at
    /// least.
    views: Vec<View>,
    /// How many groups each column has, left to right.
    columns: Vec<usize>,
    focused: usize,
    next_view: u32,
    /// The key for encrypted files; none until [`Workspace::use_key_file`].
    keys: Keys,
    /// Saves of documents made but not yet written, by token, with the
    /// id of the tab each is for (see [`Workspace::prepare_save`]).
    pending: Vec<(u64, u64, PreparedSave)>,
}

/// What the workspace keeps about a tab besides its document.
#[derive(Clone)]
struct TabMeta {
    id: u64,
    /// Locked against edits, as `--read-only` or Ctrl+L do. The
    /// interface enforces it; the workspace only remembers it.
    read_only: bool,
    /// The name given to an untitled tab, shown instead of "untitled" and
    /// offered when it is first saved.
    name: Option<String>,
}

/// A group (a view): its own id, under which the documents keep its
/// caret while another group edits them, the tabs it holds and the one
/// it shows, by tab id.
#[derive(Clone, Debug)]
struct View {
    id: u32,
    tab: u64,
    /// Its tabs, among them `tab`; shown in the workspace's tab order.
    members: Vec<u64>,
}

impl TabMeta {
    fn new(id: u64) -> Self {
        Self {
            id,
            read_only: false,
            name: None,
        }
    }
}

impl Workspace {
    pub fn new() -> Self {
        Self {
            buffers: vec![Buffer::new()],
            tabs: vec![TabMeta::new(0)],
            next_id: 1,
            active: 0,
            views: vec![View {
                id: 0,
                tab: 0,
                members: vec![0],
            }],
            columns: vec![1],
            focused: 0,
            next_view: 1,
            keys: Keys::new(None),
            pending: Vec::new(),
        }
    }

    /// Opens `path`. If it is already open, even under another spelling
    /// such as `./a.txt` or through a symlink, switches to it instead of
    /// opening a second copy. An empty untitled active tab, such as the
    /// one a new workspace starts with, is replaced instead of kept.
    pub fn open(&mut self, path: impl AsRef<Path>) -> io::Result<usize> {
        let path = path.as_ref();
        if let Some(index) = self.find(path) {
            self.switch_to(index);
            return Ok(index);
        }
        let buffer = Buffer::open_with(path, &mut self.keys)?;
        Ok(self.add(buffer))
    }

    /// Like [`Workspace::open`], for a file encrypted with `password` (see
    /// [`Buffer::open_with_password`]); one already open just becomes the
    /// active tab.
    pub fn open_with_password(
        &mut self,
        path: impl AsRef<Path>,
        password: &str,
    ) -> io::Result<usize> {
        let path = path.as_ref();
        if let Some(index) = self.find(path) {
            self.switch_to(index);
            return Ok(index);
        }
        let buffer = Buffer::open_with_password(path, password)?;
        Ok(self.add(buffer))
    }

    /// Opens the document at `address`, named `name`, from its `bytes`
    /// (see [`Buffer::open_document`]); one already open just becomes the
    /// active tab.
    pub fn open_document(
        &mut self,
        address: &str,
        name: &str,
        bytes: Vec<u8>,
    ) -> io::Result<usize> {
        if let Some(index) = self.find(Path::new(address)) {
            self.switch_to(index);
            return Ok(index);
        }
        let buffer = Buffer::open_document(address, name, bytes, &mut self.keys)?;
        Ok(self.add(buffer))
    }

    /// Like [`Workspace::open_document`], for one encrypted with
    /// `password`.
    pub fn open_document_with_password(
        &mut self,
        address: &str,
        name: &str,
        bytes: Vec<u8>,
        password: &str,
    ) -> io::Result<usize> {
        if let Some(index) = self.find(Path::new(address)) {
            self.switch_to(index);
            return Ok(index);
        }
        let buffer = Buffer::open_document_with_password(address, name, bytes, password)?;
        Ok(self.add(buffer))
    }

    /// Makes the bytes to save the active tab as a document (see
    /// [`Buffer::prepare_document_save`]): a token for
    /// [`Workspace::finish_save`] once they are written, the bytes, and
    /// whether the key was just made.
    pub fn prepare_save(
        &mut self,
        to: Option<(&str, &str)>,
        how: SaveHow,
    ) -> io::Result<(u64, Vec<u8>, bool)> {
        let mut prepared =
            self.buffers[self.active].prepare_document_save(to, how, &mut self.keys)?;
        let bytes = std::mem::take(&mut prepared.bytes);
        let key_created = prepared.key_created;
        let token = self.fresh_id();
        self.pending
            .push((token, self.tabs[self.active].id, prepared));
        Ok((token, bytes, key_created))
    }

    /// The bytes of the save `token` were written: its tab, if still open,
    /// is saved there. False if there is no such save or tab.
    pub fn finish_save(&mut self, token: u64) -> bool {
        let Some(at) = self.pending.iter().position(|(t, _, _)| *t == token) else {
            return false;
        };
        let (_, id, prepared) = self.pending.remove(at);
        match self.index_of(id) {
            Some(index) => {
                self.buffers[index].finish_document_save(prepared);
                true
            }
            None => false,
        }
    }

    /// The save `token` was not written: it is forgotten.
    pub fn drop_save(&mut self, token: u64) {
        self.pending.retain(|(t, _, _)| *t != token);
    }

    /// The name to show for the tab at `index`: its document's, its
    /// file's, or the one given to it while untitled.
    pub fn display_name(&self, index: usize) -> Option<String> {
        let buffer = self.buffers.get(index)?;
        if let Some(name) = buffer.document_name() {
            return Some(name.to_string());
        }
        match buffer.path() {
            Some(path) => Some(path.file_name().map_or_else(
                || path.display().to_string(),
                |n| n.to_string_lossy().into_owned(),
            )),
            None => self.tab_name(index).map(str::to_string),
        }
    }

    /// Whether the tab at `index` is a document handed out by the system
    /// rather than a file (see [`Buffer::open_document`]).
    pub fn is_document(&self, index: usize) -> bool {
        self.buffers
            .get(index)
            .is_some_and(|b| b.document_name().is_some())
    }

    /// Uses the key file at `path` for encrypted files, made by the first
    /// save to a `.age` name if it isn't there yet. Without one, encrypted
    /// files can't be opened or made.
    pub fn use_key_file(&mut self, path: PathBuf) {
        self.keys = Keys::new(Some(path));
    }

    /// The keys, for other parts of the core that encrypt.
    #[cfg(feature = "encryption")]
    pub(crate) fn keys_mut(&mut self) -> &mut Keys {
        &mut self.keys
    }

    /// Where the key file is, if one is in use.
    pub fn key_path(&self) -> Option<&Path> {
        self.keys.path()
    }

    /// Saves the active tab to `path`, which becomes its file; a name
    /// ending in `.age` saves it encrypted (see
    /// [`Buffer::save_as_with`]). Returns whether the key was just made.
    pub fn save_active_as(&mut self, path: impl AsRef<Path>) -> io::Result<bool> {
        self.buffers[self.active].save_as_with(path, &mut self.keys)
    }

    /// Whether there is a key to encrypt and open files with.
    #[cfg(feature = "encryption")]
    pub fn has_key(&mut self) -> bool {
        self.keys.exists()
    }

    /// Backs the key up to `to`, encrypted with `password` (see
    /// [`Keys::back_up`]).
    #[cfg(feature = "encryption")]
    pub fn back_up_key(&mut self, to: &Path, password: &str) -> io::Result<()> {
        self.keys
            .back_up(to, &crate::crypt::Password::new(password))
    }

    /// Makes the key in `from` this workspace's (see [`Keys::restore`]).
    #[cfg(feature = "encryption")]
    pub fn restore_key(
        &mut self,
        from: &Path,
        password: Option<&str>,
        replace: bool,
    ) -> io::Result<crate::crypt::Restored> {
        let password = password.map(crate::crypt::Password::new);
        self.keys.restore(from, password.as_ref(), replace)
    }

    /// Saves the active tab to `path` encrypted to the workspace's key (see
    /// [`Buffer::save_as_with_key`]); whether the key was just made.
    pub fn save_active_with_key(&mut self, path: impl AsRef<Path>) -> io::Result<bool> {
        self.buffers[self.active].save_as_with_key(path, &mut self.keys)
    }

    /// Saves the active tab to `path` encrypted with `password` (see
    /// [`Buffer::save_as_with_password`]).
    pub fn save_active_with_password(
        &mut self,
        path: impl AsRef<Path>,
        password: &str,
    ) -> io::Result<()> {
        self.buffers[self.active].save_as_with_password(path, password)
    }

    /// Whether the tab at `index` is saved encrypted with a password.
    pub fn has_password(&self, index: usize) -> bool {
        self.buffers.get(index).is_some_and(Buffer::has_password)
    }

    /// Whether the tab at `index` is saved encrypted.
    pub fn is_encrypted(&self, index: usize) -> bool {
        self.buffers.get(index).is_some_and(Buffer::is_encrypted)
    }

    /// Where the image shown by `line` of the tab at `index` is (see
    /// [`crate::images`]); `None` if it isn't an image line, or the tab
    /// isn't a file on this device.
    pub fn image_path(&self, index: usize, line: &str) -> Option<PathBuf> {
        let buffer = self.buffers.get(index)?;
        if buffer.document_name().is_some() {
            return None;
        }
        crate::images::image_path(buffer.path()?, line)
    }

    /// What reads the image shown by `line` of the tab at `index` (see
    /// [`Workspace::image_path`]), on any thread: for an encrypted tab,
    /// with the key and the tab's password to decrypt it.
    pub fn image_reader(&mut self, index: usize, line: &str) -> Option<crate::images::ImageReader> {
        let path = self.image_path(index, line)?;
        let buffer = &self.buffers[index];
        if !buffer.is_encrypted() {
            return Some(crate::images::ImageReader::plain(path));
        }
        #[cfg(feature = "encryption")]
        {
            let encryption = buffer.encryption().cloned();
            let key = self.keys.key().ok().cloned();
            Some(crate::images::ImageReader::encrypted(
                path,
                key,
                encryption.as_ref(),
            ))
        }
        #[cfg(not(feature = "encryption"))]
        Some(crate::images::ImageReader::plain(path))
    }

    /// The tab at `index` as an HTML page titled `title`, with the images
    /// of its image lines inside (see [`crate::export`]); rendered later,
    /// on any thread. `None` for no such tab.
    pub fn html_export(&mut self, index: usize, title: &str) -> Option<crate::export::HtmlExport> {
        let text = self.buffers.get(index)?.text();
        let lines = text
            .split('\n')
            .map(|line| {
                let reader = self.image_reader(index, line);
                (line.to_string(), reader)
            })
            .collect();
        Some(crate::export::HtmlExport::new(title.to_string(), lines))
    }

    /// Why the tab at `index` can't take images, if it can't.
    pub fn images_refused(&self, index: usize) -> Option<crate::images::NoImages> {
        crate::images::refused(self.buffers.get(index)?)
    }

    /// Saves an image's `bytes` beside the active tab's file, as `name`
    /// (see [`crate::images::save_image`]), and inserts its line at the
    /// cursor. An encrypted tab's image is encrypted the same way first
    /// (see [`crate::images`]). Fails with a [`crate::images::NoImages`]
    /// (kind `Other`) for a tab that can't take images.
    pub fn add_image(&mut self, bytes: &[u8], name: &str) -> io::Result<()> {
        let buffer = &mut self.buffers[self.active];
        if let Some(no) = crate::images::refused(buffer) {
            return Err(io::Error::other(no));
        }
        let path = buffer.path().unwrap_or(Path::new("")).to_path_buf();
        let (bytes, name) = crate::images::sealed(bytes, name, buffer.encryption())?;
        let target = crate::images::save_image(&path, &bytes, &name)?;
        crate::images::insert_image_line(buffer, &target);
        Ok(())
    }

    /// Like [`Workspace::open`], but if nothing is at `path` yet, opens an
    /// empty tab for it: the file is created by the first save.
    pub fn open_or_new(&mut self, path: impl AsRef<Path>) -> io::Result<usize> {
        let path = path.as_ref();
        if self.find(path).is_some() || fs::symlink_metadata(path).is_ok() {
            return self.open(path);
        }
        Ok(self.add(Buffer::new_with_path(path)))
    }

    /// Adds `buffer` as the active tab, in the focused group: in place of
    /// the active tab if that is empty, untitled and unchanged (and in no
    /// other group), else after the others.
    fn add(&mut self, buffer: Buffer) -> usize {
        let id = self.fresh_id();
        let current = &self.buffers[self.active];
        let active_id = self.tabs[self.active].id;
        // A name given to it is a reason to keep it, as text would be.
        if current.path().is_none()
            && current.len_chars() == 0
            && !current.is_dirty()
            && self.tabs[self.active].name.is_none()
            && self.holders(active_id) == 1
        {
            self.buffers[self.active] = buffer;
            self.tabs[self.active] = TabMeta::new(id);
            let view = &mut self.views[self.focused];
            view.tab = id;
            for member in &mut view.members {
                if *member == active_id {
                    *member = id;
                }
            }
        } else {
            self.buffers.push(buffer);
            self.tabs.push(TabMeta::new(id));
            self.show(self.focused, id);
        }
        self.active
    }

    fn fresh_id(&mut self) -> u64 {
        let id = self.next_id;
        self.next_id += 1;
        id
    }

    /// The name given to the untitled tab at `index`, if any.
    pub fn tab_name(&self, index: usize) -> Option<&str> {
        self.tabs.get(index)?.name.as_deref()
    }

    /// Renames the tab at `index` to `name`, a file name with no folder.
    /// An untitled tab only takes the name; a tab with a file renames the
    /// file, in its folder, and goes on with the new path, its unsaved
    /// changes still unsaved. Fails with `InvalidInput` for an empty name,
    /// one with `/` or `\`, `.` or `..`, or no such tab; with
    /// `AlreadyExists` if another file has that name; or as the system's
    /// rename fails.
    pub fn rename(&mut self, index: usize, name: &str) -> io::Result<()> {
        let name = name.trim();
        if name.is_empty() || name == "." || name == ".." || name.contains(['/', '\\']) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "a name can't be empty or contain / or \\",
            ));
        }
        let Some(buffer) = self.buffers.get_mut(index) else {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "no such tab"));
        };
        if buffer.document_name().is_some() {
            return Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "a document can't be renamed here",
            ));
        }
        let Some(old) = buffer.path().map(Path::to_path_buf) else {
            self.tabs[index].name = Some(name.to_string());
            return Ok(());
        };
        let new = old.with_file_name(name);
        if new == old {
            return Ok(());
        }
        // A file there is another file, unless only the case differs on a
        // disk that ignores it.
        if fs::symlink_metadata(&new).is_ok() && !same_file(&old, &new) {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                format!("{name} already exists"),
            ));
        }
        // A tab for a file not created yet only changes where it will go.
        if fs::symlink_metadata(&old).is_ok() {
            fs::rename(&old, &new)?;
        }
        buffer.set_path(new);
        Ok(())
    }

    /// The permanent id of the tab at `index`.
    pub fn id(&self, index: usize) -> Option<u64> {
        self.tabs.get(index).map(|t| t.id)
    }

    /// Where the tab with `id` is now, if it is still open.
    pub fn index_of(&self, id: u64) -> Option<usize> {
        self.tabs.iter().position(|t| t.id == id)
    }

    /// Whether the tab at `index` is locked against edits.
    pub fn is_read_only(&self, index: usize) -> bool {
        self.tabs.get(index).is_some_and(|t| t.read_only)
    }

    /// Locks or unlocks the tab at `index`; false if there is none.
    pub fn set_read_only(&mut self, index: usize, read_only: bool) -> bool {
        match self.tabs.get_mut(index) {
            Some(tab) => {
                tab.read_only = read_only;
                true
            }
            None => false,
        }
    }

    /// The tab already showing `path`, if any.
    pub fn find(&self, path: &Path) -> Option<usize> {
        let wanted = same_file_key(path);
        self.buffers
            .iter()
            .position(|b| b.path().is_some_and(|p| same_file_key(p) == wanted))
    }

    /// Adds an empty, untitled tab right after the active one, as VS Code
    /// does, in the focused group, and makes it active.
    pub fn new_tab(&mut self) -> usize {
        let id = self.fresh_id();
        let at = self.active + 1;
        self.buffers.insert(at, Buffer::new());
        self.tabs.insert(at, TabMeta::new(id));
        self.show(self.focused, id);
        self.active
    }

    /// Moves the tab at `from` to position `to`, shifting the tabs in
    /// between; the active tab stays the same document. Returns false
    /// (changing nothing) if either position is out of range.
    pub fn move_tab(&mut self, from: usize, to: usize) -> bool {
        let len = self.buffers.len();
        if from >= len || to >= len {
            return false;
        }
        let buffer = self.buffers.remove(from);
        self.buffers.insert(to, buffer);
        let tab = self.tabs.remove(from);
        self.tabs.insert(to, tab);
        self.active = if self.active == from {
            to
        } else if from < self.active && self.active <= to {
            self.active - 1
        } else if to <= self.active && self.active < from {
            self.active + 1
        } else {
            self.active
        };
        true
    }

    /// Closes the document at `index`, in every group. A group showing it
    /// shows its next tab instead, except that a group other than the
    /// focused one goes, its other tabs joining the focused group (as the
    /// other view of a split did). If it was the only document, a fresh
    /// empty one takes its place. See [`Workspace::close_in_group`].
    pub fn close(&mut self, index: usize) {
        let Some(id) = self.id(index) else {
            return;
        };
        let going: Vec<u32> = self
            .views
            .iter()
            .enumerate()
            .filter(|&(g, v)| g != self.focused && v.tab == id)
            .map(|(_, v)| v.id)
            .collect();
        for view in going {
            self.drop_group(view);
        }
        self.remove_document(index);
    }

    /// Shows the tab at `index` in the focused group (taking it in if it
    /// wasn't there), as the active tab.
    pub fn switch_to(&mut self, index: usize) -> bool {
        match self.id(index) {
            Some(id) => {
                self.show(self.focused, id);
                true
            }
            None => false,
        }
    }

    pub fn active_index(&self) -> usize {
        self.active
    }

    pub fn len(&self) -> usize {
        self.buffers.len()
    }

    pub fn is_empty(&self) -> bool {
        self.buffers.is_empty()
    }

    pub fn active(&self) -> &Buffer {
        &self.buffers[self.active]
    }

    pub fn active_mut(&mut self) -> &mut Buffer {
        &mut self.buffers[self.active]
    }

    pub fn get(&self, index: usize) -> Option<&Buffer> {
        self.buffers.get(index)
    }

    pub fn get_mut(&mut self, index: usize) -> Option<&mut Buffer> {
        self.buffers.get_mut(index)
    }
}

/// A path in a form where two spellings of the same file compare equal:
/// canonical if the file exists, otherwise as given (a new file that
/// hasn't been saved yet).
fn same_file_key(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

impl Default for Workspace {
    fn default() -> Self {
        Self::new()
    }
}

/// Whether `a` and `b` are the same file on disk.
fn same_file(a: &Path, b: &Path) -> bool {
    matches!((fs::canonicalize(a), fs::canonicalize(b)), (Ok(x), Ok(y)) if x == y)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicU32, Ordering};

    static COUNTER: AtomicU32 = AtomicU32::new(0);

    fn temp_path(name: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        std::env::temp_dir().join(format!("aued_core_test_{}_{n}_{name}", std::process::id()))
    }

    #[test]
    fn images_are_saved_beside_a_file_and_shown_from_it() {
        use crate::images::NoImages;
        let dir = temp_path("images");
        fs::create_dir_all(&dir).unwrap();
        let doc = dir.join("notes.txt");
        fs::write(&doc, "uno").unwrap();
        let mut ws = Workspace::new();
        // Untitled: nowhere to put it yet.
        let refused = |e: io::Error| {
            e.get_ref()
                .and_then(|e| e.downcast_ref::<NoImages>())
                .copied()
        };
        let err = ws.add_image(b"png", "shot.png").unwrap_err();
        assert_eq!(refused(err), Some(NoImages::NotAFile));
        assert_eq!(ws.images_refused(0), Some(NoImages::NotAFile));
        assert_eq!(ws.active().text(), "");

        let index = ws.open(&doc).unwrap();
        assert_eq!(ws.images_refused(index), None);
        ws.active_mut().move_document_end();
        ws.add_image(b"png", "shot.png").unwrap();
        assert_eq!(ws.active().text(), "uno\n![](notes.images/shot.png)\n");
        assert_eq!(fs::read(dir.join("notes.images/shot.png")).unwrap(), b"png");
        assert_eq!(
            ws.image_path(index, "![](notes.images/shot.png)"),
            Some(dir.join("notes.images/shot.png"))
        );
        assert_eq!(ws.image_path(index, "uno"), None);

        // One to be encrypted, not yet saved: nothing to encrypt it with.
        ws.open_or_new(dir.join("secret.age")).unwrap();
        let err = ws.add_image(b"png", "shot.png").unwrap_err();
        assert_eq!(refused(err), Some(NoImages::NotSaved));
        assert!(!dir.join("secret.images").exists());

        // One the system handed out has no folder of its own.
        let doc_index = ws
            .open_document("content://x/1", "x.txt", b"![](a.png)".to_vec())
            .unwrap();
        assert_eq!(ws.image_path(doc_index, "![](a.png)"), None);
        let err = ws.add_image(b"png", "shot.png").unwrap_err();
        assert_eq!(refused(err), Some(NoImages::NotAFile));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn buffers_are_independent() {
        let path_a = temp_path("a.txt");
        let path_b = temp_path("b.txt");
        fs::write(&path_a, "café").unwrap();
        fs::write(&path_b, "你好").unwrap();

        let mut ws = Workspace::new();
        ws.open(&path_a).unwrap();
        ws.open(&path_b).unwrap();
        assert_eq!(ws.len(), 2); // a took the initial empty tab's place

        // A freshly opened buffer starts with the cursor at position 0.
        ws.active_mut().insert("!");
        assert_eq!(ws.active().text(), "!你好");

        ws.switch_to(0);
        assert_eq!(ws.active().text(), "café");
        assert!(!ws.active().is_dirty());

        let _ = fs::remove_file(&path_a);
        let _ = fs::remove_file(&path_b);
    }

    #[test]
    fn reopening_same_path_switches_instead_of_duplicating() {
        let path = temp_path("dedup.txt");
        fs::write(&path, "hello").unwrap();

        let mut ws = Workspace::new();
        let first = ws.open(&path).unwrap();
        ws.new_tab(); // move away from the opened buffer
        let second = ws.open(&path).unwrap();

        assert_eq!(first, second);
        assert_eq!(ws.active_index(), first); // switched back, not duplicated

        let _ = fs::remove_file(&path);
    }

    #[test]
    fn reopening_under_another_spelling_switches_too() {
        let path = temp_path("spelling.txt");
        fs::write(&path, "hola").unwrap();
        let other = path
            .parent()
            .unwrap()
            .join(".")
            .join(path.file_name().unwrap());

        let mut ws = Workspace::new();
        let first = ws.open(&path).unwrap();
        ws.new_tab();
        assert_eq!(ws.open(&other).unwrap(), first);
        assert_eq!(ws.len(), 2);
        assert_eq!(ws.find(&other), Some(first));
        assert_eq!(ws.find(&temp_path("not_open.txt")), None);

        let _ = fs::remove_file(&path);
    }

    #[test]
    fn an_empty_untitled_tab_is_replaced_but_not_one_with_text() {
        let path_a = temp_path("replace_a.txt");
        let path_b = temp_path("replace_b.txt");
        fs::write(&path_a, "a").unwrap();
        fs::write(&path_b, "b").unwrap();

        let mut ws = Workspace::new();
        assert_eq!(ws.open(&path_a).unwrap(), 0);
        assert_eq!(ws.len(), 1);

        // A new tab with something typed in it stays.
        ws.new_tab();
        ws.active_mut().insert("x");
        assert_eq!(ws.open(&path_b).unwrap(), 2);
        assert_eq!(ws.len(), 3);

        // One that had text and was emptied again is unchanged since it
        // was made: replaced too.
        let path_c = temp_path("replace_c.txt");
        fs::write(&path_c, "c").unwrap();
        ws.new_tab();
        ws.active_mut().insert("y");
        ws.active_mut().undo();
        assert_eq!(ws.open(&path_c).unwrap(), 3);
        assert_eq!(ws.len(), 4);
        assert_eq!(ws.active().text(), "c");
        for path in [path_a, path_b, path_c] {
            let _ = fs::remove_file(path);
        }
    }

    #[test]
    fn open_or_new_makes_a_tab_for_a_missing_file() {
        let path = temp_path("brand_new.txt");
        let mut ws = Workspace::new();
        let index = ws.open_or_new(&path).unwrap();
        assert_eq!((index, ws.len()), (0, 1));
        assert_eq!(ws.active().path(), Some(path.as_path()));
        assert_eq!(ws.active().text(), "");
        assert!(!path.exists(), "nothing is written until the first save");

        // Asking again switches to it, even before it exists.
        ws.new_tab();
        assert_eq!(ws.open_or_new(&path).unwrap(), 0);
        assert_eq!(ws.len(), 2);

        // A folder is still an error, and so is an unreadable file.
        let dir = std::env::temp_dir();
        assert!(ws.open_or_new(&dir).is_err());
        assert_eq!(ws.len(), 2);
    }

    #[test]
    fn tab_ids_follow_their_tabs_and_are_never_reused() {
        let mut ws = numbered(3);
        let ids: Vec<u64> = (0..3).map(|i| ws.id(i).unwrap()).collect();
        assert_eq!(ws.id(3), None);
        assert!(ids[0] != ids[1] && ids[1] != ids[2] && ids[0] != ids[2]);

        ws.move_tab(0, 2);
        assert_eq!(ws.index_of(ids[0]), Some(2));
        assert_eq!(ws.index_of(ids[1]), Some(0));

        ws.close(0);
        assert_eq!(ws.index_of(ids[1]), None);
        assert_eq!(ws.index_of(ids[0]), Some(1));

        let index = ws.new_tab();
        let new = ws.id(index).unwrap();
        assert!(!ids.contains(&new));
        ws.close(0);
        ws.close(0);
        ws.close(0); // the last: a fresh tab takes its place
        assert_eq!(ws.len(), 1);
        let fresh = ws.id(0).unwrap();
        assert!(!ids.contains(&fresh) && fresh != new);
    }

    #[test]
    fn read_only_belongs_to_its_tab() {
        let mut ws = numbered(3);
        assert!(!ws.is_read_only(0));
        assert!(ws.set_read_only(1, true));
        assert!(!ws.set_read_only(9, true));
        assert!(!ws.is_read_only(9));

        // It follows the tab when tabs move and close.
        ws.move_tab(1, 2);
        assert!(ws.is_read_only(2) && !ws.is_read_only(1));
        ws.close(0);
        assert!(ws.is_read_only(1));

        // A file opened in place of an empty tab starts unlocked.
        let path = temp_path("read_only.txt");
        fs::write(&path, "x").unwrap();
        let mut ws = Workspace::new();
        ws.set_read_only(0, true);
        assert_eq!(ws.open(&path).unwrap(), 0);
        assert!(!ws.is_read_only(0));
        let _ = fs::remove_file(&path);
    }

    /// A workspace of `n` untitled tabs, each holding its own number.
    fn numbered(n: usize) -> Workspace {
        let mut ws = Workspace::new();
        ws.active_mut().insert("0");
        for i in 1..n {
            ws.new_tab();
            ws.active_mut().insert(&i.to_string());
        }
        ws
    }

    fn order(ws: &Workspace) -> String {
        (0..ws.len()).map(|i| ws.get(i).unwrap().text()).collect()
    }

    #[test]
    fn new_tab_adds_an_empty_active_tab_after_the_active_one() {
        let mut ws = Workspace::new();
        ws.active_mut().insert("a");
        assert_eq!(ws.new_tab(), 1);
        assert_eq!(ws.active_index(), 1);
        assert_eq!(ws.active().text(), "");
        assert_eq!(ws.len(), 2);
        ws.active_mut().insert("c");

        // From the first tab: between it and the next, which keep their ids.
        let (first, last) = (ws.id(0), ws.id(1));
        ws.switch_to(0);
        assert_eq!(ws.new_tab(), 1);
        ws.active_mut().insert("b");
        assert_eq!(order(&ws), "abc");
        assert_eq!((ws.id(0), ws.id(2)), (first, last));
        assert!(ws.id(1) != first && ws.id(1) != last);
    }

    #[test]
    fn move_tab_reorders_and_the_active_document_stays_active() {
        // Active "2", moved itself.
        let mut ws = numbered(5);
        ws.switch_to(2);
        assert!(ws.move_tab(2, 4));
        assert_eq!(order(&ws), "01342");
        assert_eq!(ws.active().text(), "2");

        // Another tab moves from before the active one to after it.
        let mut ws = numbered(5);
        ws.switch_to(2);
        assert!(ws.move_tab(0, 3));
        assert_eq!(order(&ws), "12304");
        assert_eq!(ws.active().text(), "2");

        // From after the active one to before it.
        let mut ws = numbered(5);
        ws.switch_to(2);
        assert!(ws.move_tab(4, 0));
        assert_eq!(order(&ws), "40123");
        assert_eq!(ws.active().text(), "2");

        // Entirely on one side: the active index doesn't change.
        let mut ws = numbered(5);
        ws.switch_to(1);
        assert!(ws.move_tab(3, 4));
        assert_eq!(order(&ws), "01243");
        assert_eq!(ws.active().text(), "1");

        // Onto itself, and out of range.
        assert!(ws.move_tab(2, 2));
        assert_eq!(order(&ws), "01243");
        assert!(!ws.move_tab(5, 0) && !ws.move_tab(0, 5));
        assert_eq!(order(&ws), "01243");
    }

    #[test]
    fn closing_a_tab_keeps_the_active_document_active() {
        let mut ws = numbered(4);
        ws.switch_to(2);
        ws.close(0);
        assert_eq!(order(&ws), "123");
        assert_eq!(ws.active().text(), "2", "a tab before it closed");

        ws.close(2);
        assert_eq!(ws.active().text(), "2", "a tab after it closed");

        ws.close(1);
        assert_eq!(
            ws.active().text(),
            "1",
            "the active one closed: its left neighbour"
        );
        ws.close(0);
        assert_eq!(ws.len(), 1);
        assert_eq!(ws.active().text(), "");
    }

    #[test]
    fn a_split_shows_the_tab_twice_each_view_with_its_own_cursor() {
        let mut ws = Workspace::new();
        ws.active_mut().insert("hello world");
        ws.active_mut().set_cursor(5);
        assert_eq!(ws.view_count(), 1);
        assert!(ws.split());
        assert!(!ws.split(), "two at most");
        assert_eq!((ws.view_count(), ws.focused_view()), (2, 1));
        assert_eq!(ws.view_tab(0), ws.view_tab(1));
        assert_eq!(ws.active().cursor(), 5, "the new view starts there");

        ws.active_mut().move_line_end();
        assert_eq!(ws.view_caret(0).unwrap().cursor, 5, "the other stays");
        assert!(ws.focus_view(0));
        assert_eq!(ws.active().cursor(), 5);
        assert_eq!(ws.view_caret(1).unwrap().cursor, 11);
        assert!(!ws.focus_view(5));
    }

    #[test]
    fn typing_in_one_view_keeps_the_other_on_its_text() {
        let mut ws = Workspace::new();
        ws.active_mut().insert("abc def");
        ws.active_mut().set_cursor(4); // before "def"
        ws.active_mut().toggle_mark();
        ws.split();
        ws.active_mut().set_cursor(0);
        ws.active_mut().insert("12");
        let other = ws.view_caret(0).unwrap();
        assert_eq!((other.cursor, other.mark), (6, Some(6)));
        ws.active_mut().set_cursor(0);
        ws.active_mut().delete_forward(4); // "12ab"
        let other = ws.view_caret(0).unwrap();
        assert_eq!(other.cursor, 2, "still before def");
        ws.focus_view(0);
        assert_eq!(ws.active().text(), "c def");
        assert_eq!(ws.active().cursor(), 2);
    }

    #[test]
    fn each_view_shows_its_own_tab() {
        let mut ws = numbered(3); // tabs 0, 1, 2; 2 active
        ws.split();
        ws.switch_to(0);
        assert_eq!((ws.view_tab(0), ws.view_tab(1)), (Some(2), Some(0)));
        assert!(ws.focus_view(0));
        assert_eq!(ws.active_index(), 2);
        // Moving tabs: the views keep their documents.
        ws.move_tab(2, 0);
        assert_eq!((ws.view_tab(0), ws.view_tab(1)), (Some(0), Some(1)));
        assert_eq!(ws.active_index(), 0);
    }

    #[test]
    fn closing_a_views_tab_unsplits_and_unsplit_keeps_the_focused_view() {
        let mut ws = numbered(3);
        ws.split();
        ws.switch_to(0);
        ws.focus_view(0); // on tab 2; the other view on tab 0
        ws.close(0);
        assert_eq!(ws.view_count(), 1, "the other view's tab is gone");
        assert_eq!(ws.active_index(), 1, "tab 2, now at 1");

        ws.split();
        ws.switch_to(0);
        ws.close(0); // the focused view's own tab
        assert_eq!(ws.view_count(), 2, "it shows another tab instead");

        ws.unsplit();
        assert_eq!(ws.view_count(), 1);
        assert_eq!(ws.focused_view(), 0);
    }

    #[test]
    fn show_in_other_view_splits_or_uses_the_other_one() {
        let mut ws = numbered(3);
        assert!(ws.show_in_other_view(0));
        assert_eq!(ws.view_count(), 2);
        assert_eq!((ws.focused_view(), ws.active_index()), (1, 0));
        assert!(ws.show_in_other_view(1));
        assert_eq!((ws.focused_view(), ws.active_index()), (0, 1));
        assert_eq!(ws.view_tab(1), Some(0));
        assert!(!ws.show_in_other_view(9));
    }

    #[test]
    fn opening_from_an_empty_tab_shown_in_both_views_keeps_both() {
        let path = temp_path("views_open.txt");
        fs::write(&path, "x").unwrap();
        let mut ws = Workspace::new();
        ws.split();
        ws.open(&path).unwrap();
        assert_eq!(ws.len(), 2, "a new tab, not in place");
        assert_eq!(ws.view_count(), 2);
        assert_eq!(ws.view_tab(0), Some(0));
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn closing_last_buffer_leaves_an_empty_one() {
        let mut ws = Workspace::new();
        assert_eq!(ws.len(), 1);
        ws.close(0);
        assert_eq!(ws.len(), 1);
        assert_eq!(ws.active().text(), "");
    }

    #[test]
    fn an_untitled_tab_takes_a_name_and_keeps_it() {
        let mut ws = Workspace::new();
        assert_eq!(ws.tab_name(0), None);
        ws.rename(0, "  notas.txt ").unwrap();
        assert_eq!(ws.tab_name(0), Some("notas.txt"));
        assert_eq!(ws.active().path(), None, "nothing on disk");
        // Named, the empty tab is kept when a file opens.
        let path = temp_path("kept.txt");
        fs::write(&path, "x").unwrap();
        ws.open(&path).unwrap();
        assert_eq!(ws.len(), 2);
        fs::remove_file(&path).unwrap();
    }

    #[test]
    fn bad_names_are_refused() {
        let mut ws = Workspace::new();
        for name in ["", "  ", ".", "..", "a/b", "a\\b"] {
            let e = ws.rename(0, name).unwrap_err();
            assert_eq!(e.kind(), io::ErrorKind::InvalidInput, "{name:?}");
        }
        assert_eq!(
            ws.rename(5, "a").unwrap_err().kind(),
            io::ErrorKind::InvalidInput
        );
        assert_eq!(ws.tab_name(0), None);
    }

    #[test]
    fn a_saved_file_is_renamed_on_disk_keeping_unsaved_changes() {
        let dir = temp_path("rename");
        fs::create_dir_all(&dir).unwrap();
        let old = dir.join("a.txt");
        fs::write(&old, "uno").unwrap();
        let mut ws = Workspace::new();
        ws.open(&old).unwrap();
        ws.active_mut().insert("cero ");
        ws.rename(0, "b.txt").unwrap();
        let new = dir.join("b.txt");
        assert!(!old.exists());
        assert_eq!(
            fs::read_to_string(&new).unwrap(),
            "uno",
            "the file as saved"
        );
        assert_eq!(ws.active().path(), Some(new.as_path()));
        assert!(ws.active().is_dirty(), "the change is still unsaved");
        assert_eq!(ws.tab_name(0), None);

        // Another file's name is refused, and nothing moves.
        fs::write(dir.join("c.txt"), "c").unwrap();
        let e = ws.rename(0, "c.txt").unwrap_err();
        assert_eq!(e.kind(), io::ErrorKind::AlreadyExists);
        assert!(new.exists());
        // The same name is no change.
        ws.rename(0, "b.txt").unwrap();
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_file_not_created_yet_only_changes_where_it_will_go() {
        let dir = temp_path("later");
        fs::create_dir_all(&dir).unwrap();
        let mut ws = Workspace::new();
        ws.open_or_new(dir.join("new.txt")).unwrap();
        ws.rename(0, "other.txt").unwrap();
        assert_eq!(ws.active().path(), Some(dir.join("other.txt").as_path()));
        assert!(!dir.join("other.txt").exists());
        fs::remove_dir_all(&dir).unwrap();
    }

    #[cfg(feature = "encryption")]
    #[test]
    fn encrypted_files_open_and_save_with_the_workspace_key() {
        let dir = std::env::temp_dir().join(format!("aued-ws-age-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let mut ws = Workspace::new();
        ws.use_key_file(dir.join("key.txt"));
        assert_eq!(ws.key_path(), Some(dir.join("key.txt").as_path()));

        ws.active_mut().insert("secret");
        let path = dir.join("a.age");
        assert!(ws.save_active_as(&path).unwrap(), "the key was made");
        assert!(ws.is_encrypted(0));

        let mut other = Workspace::new();
        let e = other.open(&path).unwrap_err();
        assert_eq!(
            crate::crypt::CryptError::of(&e),
            Some(crate::crypt::CryptError::NoKey),
            "no key file in use"
        );
        other.use_key_file(dir.join("key.txt"));
        let index = other.open(&path).unwrap();
        assert_eq!(other.active().text(), "secret");
        assert!(other.is_encrypted(index));
        assert!(!other.is_encrypted(99));
        assert!(!other.has_password(index));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    #[cfg(feature = "encryption")]
    fn an_encrypted_tab_keeps_its_images_encrypted() {
        use crate::crypt::{is_age, CryptError};
        let dir = temp_path("images-age");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let mut ws = Workspace::new();
        ws.use_key_file(dir.join("key.txt"));
        let png = b"\x89PNG not really".as_slice();

        // To the key.
        ws.save_active_as(dir.join("notes.txt.age")).unwrap();
        assert_eq!(ws.images_refused(0), None);
        ws.add_image(png, "shot.png").unwrap();
        let line = "![](notes.txt.images/shot.png.age)";
        assert_eq!(ws.active().text(), format!("{line}\n"));
        let saved = fs::read(dir.join("notes.txt.images/shot.png.age")).unwrap();
        assert!(is_age(&saved), "never written plain");
        assert!(!dir.join("notes.txt.images/shot.png").exists());
        let reader = ws.image_reader(0, line).unwrap();
        assert_eq!(reader.path(), dir.join("notes.txt.images/shot.png.age"));
        // It reads on another thread, without the workspace.
        let read = std::thread::spawn(move || reader.read().unwrap());
        assert_eq!(read.join().unwrap(), png);
        // A second one with the same name doesn't replace it.
        ws.add_image(png, "shot.png").unwrap();
        assert!(dir.join("notes.txt.images/shot-2.png.age").exists());

        // With a password.
        let index = ws.new_tab();
        ws.save_active_with_password(dir.join("pw.age"), "caballo")
            .unwrap();
        ws.add_image(png, "shot.png").unwrap();
        let pw_line = "![](pw.images/shot.png.age)";
        assert_eq!(
            ws.image_reader(index, pw_line).unwrap().read().unwrap(),
            png
        );
        assert!(crate::crypt::is_password_file(
            &fs::read(dir.join("pw.images/shot.png.age")).unwrap()
        ));
        // The key's images open from the password tab too, as after a
        // switch from the key; the password's not from the key's tab.
        let path_line = "![](notes.txt.images/shot.png.age)";
        assert_eq!(
            ws.image_reader(index, path_line).unwrap().read().unwrap(),
            png
        );
        let e = ws
            .image_reader(0, "![](pw.images/shot.png.age)")
            .unwrap()
            .read()
            .unwrap_err();
        assert_eq!(CryptError::of(&e), Some(CryptError::NeedsPassword));

        // Another key doesn't open them.
        let mut other = Workspace::new();
        other.use_key_file(dir.join("other-key.txt"));
        other.save_active_as(dir.join("other.age")).unwrap();
        let e = other
            .image_reader(0, "![](notes.txt.images/shot.png.age)")
            .unwrap()
            .read()
            .unwrap_err();
        assert_eq!(CryptError::of(&e), Some(CryptError::WrongKey));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    #[cfg(feature = "encryption")]
    fn an_export_holds_the_text_and_its_images_decrypted() {
        let dir = temp_path("export");
        fs::create_dir_all(&dir).unwrap();
        let mut ws = Workspace::new();
        ws.use_key_file(dir.join("key.txt"));
        let png = b"\x89PNG\r\n\x1a\nfake".as_slice();
        ws.active_mut().insert("uno <b>\n");
        ws.save_active_as(dir.join("notes.age")).unwrap();
        ws.active_mut().move_document_end();
        ws.add_image(png, "shot.png").unwrap();
        ws.active_mut()
            .insert("![](missing.png)\n![](https://example.com/a.png)\ndos");
        let html = String::from_utf8(ws.html_export(0, "notes.age").unwrap().render()).unwrap();
        assert!(html.contains("<title>notes.age</title>"));
        assert!(html.contains("<pre>uno &lt;b&gt;\n</pre>"), "{html}");
        let embedded = format!(
            "src=\"data:image/png;base64,{}\"",
            crate::export::base64(png)
        );
        assert!(html.contains(&embedded), "decrypted, inside");
        assert!(!html.contains("shot.png.age"), "the image, not its line");
        assert!(html.contains("<pre>![](missing.png)\n![](https://example.com/a.png)\ndos\n</pre>"));
        assert!(ws.html_export(9, "x").is_none());
        // Made here, rendered on another thread.
        let export = ws.html_export(0, "notes.age").unwrap();
        let page = std::thread::spawn(move || export.render()).join().unwrap();
        assert_eq!(String::from_utf8(page).unwrap(), html);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_password_file_switches_to_the_key() {
        let dir = std::env::temp_dir().join(format!("aued-ws-switch-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let mut ws = Workspace::new();
        ws.use_key_file(dir.join("key.txt"));
        ws.active_mut().insert("secret");
        ws.save_active_with_password(dir.join("a.age"), "pw")
            .unwrap();
        assert!(ws.has_password(0));

        // Plain Save as keeps the password; this takes the key instead.
        assert!(ws.save_active_with_key(dir.join("b.age")).unwrap(), "made");
        assert!(ws.is_encrypted(0) && !ws.has_password(0));
        assert!(
            !ws.save_active_with_key(dir.join("c.txt")).unwrap(),
            "any name"
        );
        let mut other = Workspace::new();
        other.use_key_file(dir.join("key.txt"));
        other.open(dir.join("c.txt")).unwrap();
        assert_eq!(other.active().text(), "secret");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[cfg(feature = "encryption")]
    #[test]
    fn password_files_open_and_save_with_their_password() {
        use crate::crypt::CryptError;
        let path = temp_path("password.txt");
        let mut ws = Workspace::new();
        ws.active_mut().insert("secret");
        ws.save_active_with_password(&path, "pw").unwrap();
        assert!(ws.is_encrypted(0) && ws.has_password(0));

        let mut other = Workspace::new();
        let e = other.open(&path).unwrap_err();
        assert_eq!(CryptError::of(&e), Some(CryptError::NeedsPassword));
        let index = other.open_with_password(&path, "pw").unwrap();
        assert_eq!(other.active().text(), "secret");
        assert!(other.has_password(index));
        assert!(!other.has_password(99));
        // Already open: it just switches to it, without decrypting again.
        other.new_tab();
        assert_eq!(other.open_with_password(&path, "wrong").unwrap(), index);
        fs::remove_file(&path).unwrap();
    }
}
