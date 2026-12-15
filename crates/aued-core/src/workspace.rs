use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::buffer::{Buffer, Caret};
use crate::crypt::Keys;

/// A collection of open documents (tabs), with one active at a time.
///
/// Always holds at least one buffer; closing the last one replaces it with
/// a fresh empty buffer instead of leaving the workspace empty.
///
/// Each tab has an id that never changes and is never reused, so an
/// interface can keep its own state per tab (such as the scroll position)
/// while tabs move and close.
///
/// The window may be split into two views (see [`Workspace::split`]),
/// each showing a tab, the same one or not; each view has its own cursor
/// and selection in it. The focused view's tab is the active tab.
pub struct Workspace {
    buffers: Vec<Buffer>,
    /// Alongside `buffers`, one per tab.
    tabs: Vec<TabMeta>,
    next_id: u64,
    active: usize,
    /// One or two; `views[focused]` shows the active tab.
    views: Vec<View>,
    focused: usize,
    next_view: u32,
    /// The key for encrypted files; none until [`Workspace::use_key_file`].
    keys: Keys,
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

/// A view: the tab it shows, by tab id, and its own id, under which the
/// documents keep its caret while another view edits them.
#[derive(Clone, Copy, Debug)]
struct View {
    id: u32,
    tab: u64,
}

/// The most views the window is split into.
pub const MAX_VIEWS: usize = 2;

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
            views: vec![View { id: 0, tab: 0 }],
            focused: 0,
            next_view: 1,
            keys: Keys::new(None),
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

    /// Uses the key file at `path` for encrypted files, made by the first
    /// save to a `.age` name if it isn't there yet. Without one, encrypted
    /// files can't be opened or made.
    pub fn use_key_file(&mut self, path: PathBuf) {
        self.keys = Keys::new(Some(path));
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

    /// Like [`Workspace::open`], but if nothing is at `path` yet, opens an
    /// empty tab for it: the file is created by the first save.
    pub fn open_or_new(&mut self, path: impl AsRef<Path>) -> io::Result<usize> {
        let path = path.as_ref();
        if self.find(path).is_some() || fs::symlink_metadata(path).is_ok() {
            return self.open(path);
        }
        Ok(self.add(Buffer::new_with_path(path)))
    }

    /// Adds `buffer` as the active tab: in place of the active tab if that
    /// is empty, untitled and unchanged (and no other view shows it), else
    /// after the others.
    fn add(&mut self, buffer: Buffer) -> usize {
        let id = self.fresh_id();
        let current = &self.buffers[self.active];
        let active_id = self.tabs[self.active].id;
        let shown_elsewhere = self
            .views
            .iter()
            .enumerate()
            .any(|(i, v)| i != self.focused && v.tab == active_id);
        // A name given to it is a reason to keep it, as text would be.
        if current.path().is_none()
            && current.len_chars() == 0
            && !current.is_dirty()
            && self.tabs[self.active].name.is_none()
            && !shown_elsewhere
        {
            self.buffers[self.active] = buffer;
            self.tabs[self.active] = TabMeta::new(id);
        } else {
            self.buffers.push(buffer);
            self.tabs.push(TabMeta::new(id));
            self.active = self.buffers.len() - 1;
        }
        self.sync_views();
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
    /// does, and makes it active.
    pub fn new_tab(&mut self) -> usize {
        let id = self.fresh_id();
        let at = self.active + 1;
        self.buffers.insert(at, Buffer::new());
        self.tabs.insert(at, TabMeta::new(id));
        self.active = at;
        self.sync_views();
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

    /// Closes the buffer at `index`. If it was the only one, a fresh empty
    /// buffer takes its place.
    pub fn close(&mut self, index: usize) {
        if index >= self.buffers.len() {
            return;
        }
        self.buffers.remove(index);
        self.tabs.remove(index);
        if self.buffers.is_empty() {
            let id = self.fresh_id();
            self.buffers.push(Buffer::new());
            self.tabs.push(TabMeta::new(id));
        }
        // Tabs after the closed one shift left, so the active document
        // keeps its index only if it was before it.
        if index < self.active || self.active >= self.buffers.len() {
            self.active -= 1;
        }
        self.sync_views();
    }

    /// Shows the tab at `index` in the focused view, as the active tab.
    pub fn switch_to(&mut self, index: usize) -> bool {
        if index < self.buffers.len() {
            self.active = index;
            self.sync_views();
            true
        } else {
            false
        }
    }

    // ------------------------------------------------------------ views

    /// After the active tab changed: the focused view shows it, keeping
    /// its caret in the tab it left and taking back the one it had in
    /// this tab; a view whose tab was closed goes, unsplitting.
    fn sync_views(&mut self) {
        let now = self.tabs[self.active].id;
        let View { id, tab: before } = self.views[self.focused];
        if before != now {
            if let Some(i) = self.index_of(before) {
                self.buffers[i].park(id);
            }
            self.buffers[self.active].unpark(id);
            self.views[self.focused].tab = now;
        }
        let gone: Vec<u32> = self
            .views
            .iter()
            .enumerate()
            .filter(|&(i, v)| i != self.focused && self.index_of(v.tab).is_none())
            .map(|(_, v)| v.id)
            .collect();
        for id in gone {
            self.drop_view(id);
        }
    }

    /// Removes the view with `id` (never the focused one) and what the
    /// documents kept for it.
    fn drop_view(&mut self, id: u32) {
        let focused_id = self.views[self.focused].id;
        self.views.retain(|v| v.id != id);
        self.focused = self
            .views
            .iter()
            .position(|v| v.id == focused_id)
            .unwrap_or(0);
        for buffer in &mut self.buffers {
            buffer.forget(id);
        }
    }

    /// How many views the window is split into: 1 or 2.
    pub fn view_count(&self) -> usize {
        self.views.len()
    }

    /// The view being edited, whose tab is the active tab.
    pub fn focused_view(&self) -> usize {
        self.focused
    }

    /// The index of the tab `view` shows.
    pub fn view_tab(&self, view: usize) -> Option<usize> {
        self.index_of(self.views.get(view)?.tab)
    }

    /// Where `view` has its cursor, mark and column selection in its tab.
    pub fn view_caret(&self, view: usize) -> Option<Caret> {
        if view == self.focused {
            return Some(self.active().caret());
        }
        let v = self.views.get(view)?;
        let buffer = &self.buffers[self.index_of(v.tab)?];
        // Parked when it lost the focus; failing that, where the tab is.
        Some(buffer.parked(v.id).unwrap_or_else(|| buffer.caret()))
    }

    /// Splits the window: a second view shows the active tab, from the
    /// same place, and takes the focus. False if there are two already.
    pub fn split(&mut self) -> bool {
        if self.views.len() >= MAX_VIEWS {
            return false;
        }
        let old = self.views[self.focused].id;
        self.buffers[self.active].park(old);
        let id = self.next_view;
        self.next_view += 1;
        self.views.insert(
            self.focused + 1,
            View {
                id,
                tab: self.tabs[self.active].id,
            },
        );
        self.focused += 1;
        true
    }

    /// Back to one view: the focused one stays.
    pub fn unsplit(&mut self) {
        let others: Vec<u32> = self
            .views
            .iter()
            .enumerate()
            .filter(|&(i, _)| i != self.focused)
            .map(|(_, v)| v.id)
            .collect();
        for id in others {
            self.drop_view(id);
        }
    }

    /// Edits in `view` from now on: its tab becomes the active tab, with
    /// its caret. False if there is no such view.
    pub fn focus_view(&mut self, view: usize) -> bool {
        if view >= self.views.len() {
            return false;
        }
        if view == self.focused {
            return true;
        }
        let Some(index) = self.index_of(self.views[view].tab) else {
            return false;
        };
        let leaving = self.views[self.focused].id;
        self.buffers[self.active].park(leaving);
        self.focused = view;
        self.active = index;
        self.buffers[index].unpark(self.views[view].id);
        true
    }

    /// Shows the tab at `index` in the other view, splitting the window
    /// first if it isn't, and edits there (a tab's "Open in other view").
    pub fn show_in_other_view(&mut self, index: usize) -> bool {
        if index >= self.buffers.len() {
            return false;
        }
        if self.views.len() < MAX_VIEWS {
            self.split();
        } else {
            self.focus_view((self.focused + 1) % self.views.len());
        }
        self.switch_to(index)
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
