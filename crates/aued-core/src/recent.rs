//! The recently used files: a plain `recent` file next to `settings`, one
//! path per line, newest first, with no library. Shared by every front
//! end, so a file opened in one shows up in the others. A document the
//! system handed out (Android's picker) is its address and its name, a
//! tab apart (see [`document_entry`]).

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// How many files the list keeps.
pub const MAX: usize = 10;

/// The list's file: `recent` in the settings file's folder.
pub fn recent_path(settings: &Path) -> PathBuf {
    settings.with_file_name("recent")
}

/// The paths in `text`, newest first: blank lines and repeats are
/// skipped, and only the first [`MAX`] are kept.
pub fn parse(text: &str) -> Vec<String> {
    let mut list: Vec<String> = Vec::new();
    for line in text.lines() {
        let line = line.trim_end_matches('\r');
        if !line.trim().is_empty() && !list.iter().any(|p| p == line) {
            list.push(line.to_string());
        }
    }
    list.truncate(MAX);
    list
}

/// Reads the list at `path`; a missing or unreadable file is an empty
/// list.
pub fn load(path: &Path) -> Vec<String> {
    fs::read_to_string(path)
        .map(|text| parse(&text))
        .unwrap_or_default()
}

/// The entry for the document at `address`, named `name`.
pub fn document_entry(address: &str, name: &str) -> String {
    format!("{address}\t{name}")
}

/// An entry's path or address, and a document's name.
pub fn split_entry(entry: &str) -> (&str, Option<&str>) {
    match entry.split_once('\t') {
        Some((address, name)) => (address, Some(name)),
        None => (entry, None),
    }
}

/// Whether `a` and `b` are entries for the same file or document (a
/// document's name may have changed).
fn same(a: &str, b: &str) -> bool {
    split_entry(a).0 == split_entry(b).0
}

/// `list` with `file` moved, or added, to the front. A path that can't be
/// one line of the file is left out.
pub fn with_added(list: &[String], file: &str) -> Vec<String> {
    if file.trim().is_empty() || file.contains(['\n', '\r']) {
        return list.to_vec();
    }
    let mut out = vec![file.to_string()];
    out.extend(list.iter().filter(|p| !same(p, file)).cloned());
    out.truncate(MAX);
    out
}

/// `list` without `file` (a document by its address alone, too).
pub fn without(list: &[String], file: &str) -> Vec<String> {
    list.iter().filter(|p| !same(p, file)).cloned().collect()
}

/// Writes `list` to `path`, creating its folder if needed.
pub fn save(path: &Path, list: &[String]) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let mut text = list.join("\n");
    text.push('\n');
    fs::write(path, text)
}

/// Puts `file` first in the list at `path`, read again first so files
/// another aued added meanwhile are kept.
pub fn add(path: &Path, file: &str) -> io::Result<()> {
    save(path, &with_added(&load(path), file))
}

/// Takes `file` out of the list at `path`.
pub fn remove(path: &Path, file: &str) -> io::Result<()> {
    let list = load(path);
    if !list.iter().any(|p| same(p, file)) {
        return Ok(());
    }
    save(path, &without(&list, file))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn documents_are_kept_by_address_with_their_name() {
        let doc = document_entry("content://d/1", "a.txt");
        assert_eq!(split_entry(&doc), ("content://d/1", Some("a.txt")));
        assert_eq!(split_entry("/x/b.txt"), ("/x/b.txt", None));
        let list = with_added(&["/x/b.txt".to_string()], &doc);
        // Renamed: the same document, moved up, under its new name.
        let renamed = document_entry("content://d/1", "c.txt");
        let list = with_added(&with_added(&list, "/x/b.txt"), &renamed);
        assert_eq!(list, [renamed.clone(), "/x/b.txt".to_string()]);
        assert_eq!(without(&list, "content://d/1"), ["/x/b.txt"]);
        assert_eq!(parse(&list.join("\n")), list);
    }

    fn strings(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn the_list_sits_next_to_the_settings() {
        assert_eq!(
            recent_path(Path::new("/cfg/aued/settings")),
            PathBuf::from("/cfg/aued/recent")
        );
    }

    #[test]
    fn parsing_skips_blanks_and_repeats_and_keeps_ten() {
        assert_eq!(parse("/a\n\n  \n/b\r\n/a\n"), strings(&["/a", "/b"]));
        let many: String = (0..15).map(|i| format!("/f{i}\n")).collect();
        let list = parse(&many);
        assert_eq!(list.len(), MAX);
        assert_eq!(list[0], "/f0");
        assert_eq!(list[9], "/f9");
    }

    #[test]
    fn adding_moves_a_file_to_the_front() {
        let list = strings(&["/a", "/b", "/c"]);
        assert_eq!(with_added(&list, "/c"), strings(&["/c", "/a", "/b"]));
        assert_eq!(with_added(&list, "/d"), strings(&["/d", "/a", "/b", "/c"]));
        assert_eq!(with_added(&list, "/x\ny"), list, "not one line");
        assert_eq!(with_added(&list, " "), list, "blank");
        let full: Vec<String> = (0..MAX).map(|i| format!("/f{i}")).collect();
        let added = with_added(&full, "/new");
        assert_eq!(added.len(), MAX);
        assert_eq!(added[0], "/new");
        assert!(!added.contains(&"/f9".to_string()), "the oldest goes");
    }

    #[test]
    fn removing_takes_a_file_out() {
        let list = strings(&["/a", "/b"]);
        assert_eq!(without(&list, "/a"), strings(&["/b"]));
        assert_eq!(without(&list, "/z"), list);
    }

    #[test]
    fn added_and_removed_in_the_file() {
        let dir = std::env::temp_dir().join(format!("aued_recent_{}", std::process::id()));
        let path = dir.join("aued").join("recent");
        assert!(load(&path).is_empty(), "no file yet");
        add(&path, "/home/ana/a.txt").unwrap();
        add(&path, "/home/ana/b.txt").unwrap();
        add(&path, "/home/ana/a.txt").unwrap();
        assert_eq!(
            fs::read_to_string(&path).unwrap(),
            "/home/ana/a.txt\n/home/ana/b.txt\n"
        );
        remove(&path, "/home/ana/a.txt").unwrap();
        remove(&path, "/home/ana/none.txt").unwrap();
        assert_eq!(load(&path), strings(&["/home/ana/b.txt"]));
        let _ = fs::remove_dir_all(&dir);
    }
}
