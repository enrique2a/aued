use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::buffer::Buffer;

/// A collection of open documents (tabs), with one active at a time.
///
/// Always holds at least one buffer; closing the last one replaces it with
/// a fresh empty buffer instead of leaving the workspace empty.
pub struct Workspace {
    buffers: Vec<Buffer>,
    active: usize,
}

impl Workspace {
    pub fn new() -> Self {
        Self {
            buffers: vec![Buffer::new()],
            active: 0,
        }
    }

    /// Opens `path`. If it is already open, even under another spelling
    /// such as `./a.txt` or through a symlink, switches to it instead of
    /// opening a second copy.
    pub fn open(&mut self, path: impl AsRef<Path>) -> io::Result<usize> {
        let path = path.as_ref();
        if let Some(index) = self.find(path) {
            self.active = index;
            return Ok(index);
        }
        let buffer = Buffer::open(path)?;
        self.buffers.push(buffer);
        let index = self.buffers.len() - 1;
        self.active = index;
        Ok(index)
    }

    /// The tab already showing `path`, if any.
    pub fn find(&self, path: &Path) -> Option<usize> {
        let wanted = same_file_key(path);
        self.buffers
            .iter()
            .position(|b| b.path().is_some_and(|p| same_file_key(p) == wanted))
    }

    /// Adds an empty, untitled tab after the others and makes it active.
    pub fn new_tab(&mut self) -> usize {
        self.buffers.push(Buffer::new());
        self.active = self.buffers.len() - 1;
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
        if self.buffers.is_empty() {
            self.buffers.push(Buffer::new());
        }
        // Tabs after the closed one shift left, so the active document
        // keeps its index only if it was before it.
        if index < self.active || self.active >= self.buffers.len() {
            self.active -= 1;
        }
    }

    pub fn switch_to(&mut self, index: usize) -> bool {
        if index < self.buffers.len() {
            self.active = index;
            true
        } else {
            false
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
        assert_eq!(ws.len(), 3); // initial empty buffer + a + b

        // A freshly opened buffer starts with the cursor at position 0.
        ws.active_mut().insert("!");
        assert_eq!(ws.active().text(), "!你好");

        ws.switch_to(1);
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
        ws.switch_to(0); // move away from the opened buffer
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
        ws.switch_to(0);
        assert_eq!(ws.open(&other).unwrap(), first);
        assert_eq!(ws.len(), 2);
        assert_eq!(ws.find(&other), Some(first));
        assert_eq!(ws.find(&temp_path("not_open.txt")), None);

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
    fn new_tab_adds_an_empty_active_tab_at_the_end() {
        let mut ws = Workspace::new();
        assert_eq!(ws.new_tab(), 1);
        assert_eq!(ws.active_index(), 1);
        assert_eq!(ws.active().text(), "");
        assert_eq!(ws.len(), 2);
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
    fn closing_last_buffer_leaves_an_empty_one() {
        let mut ws = Workspace::new();
        assert_eq!(ws.len(), 1);
        ws.close(0);
        assert_eq!(ws.len(), 1);
        assert_eq!(ws.active().text(), "");
    }
}
