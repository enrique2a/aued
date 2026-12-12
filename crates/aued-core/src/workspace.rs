use std::io;
use std::path::Path;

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

    /// Opens `path`. If it is already open, switches to it instead of
    /// opening a second copy.
    pub fn open(&mut self, path: impl AsRef<Path>) -> io::Result<usize> {
        let path = path.as_ref();
        if let Some(index) = self.buffers.iter().position(|b| b.path() == Some(path)) {
            self.active = index;
            return Ok(index);
        }
        let buffer = Buffer::open(path)?;
        self.buffers.push(buffer);
        let index = self.buffers.len() - 1;
        self.active = index;
        Ok(index)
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
        if self.active >= self.buffers.len() {
            self.active = self.buffers.len() - 1;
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
    fn closing_last_buffer_leaves_an_empty_one() {
        let mut ws = Workspace::new();
        assert_eq!(ws.len(), 1);
        ws.close(0);
        assert_eq!(ws.len(), 1);
        assert_eq!(ws.active().text(), "");
    }
}
