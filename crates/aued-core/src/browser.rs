//! The file browser behind Open and "Save as": a folder listing you move
//! through and filter by typing, so nobody has to type full paths. This is
//! the part both interfaces share (folder, filter, rows, selection, and what
//! Enter and Backspace do); each draws it and maps its own keys and clicks.

use std::path::{Path, PathBuf};

use crate::files::{self, Entry};

/// What the browser is for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// Pick a file to open.
    Open,
    /// Pick a folder and a name to save under ("Save as").
    Save,
}

/// One selectable line of the browser.
#[derive(Debug, Clone, PartialEq)]
pub enum Row {
    /// `../`: the folder above.
    Parent,
    /// A file or folder in the current folder.
    Entry(Entry),
    /// Open mode: the typed name doesn't exist yet; create a file with it.
    NewFile(String),
    /// Save mode: save in the current folder under the typed name.
    SaveHere(String),
    /// The filter is a path (starts with `/` or `~`): follow it.
    TypedPath(PathBuf),
}

/// Something that went wrong inside the browser. The interface shows it
/// in its own language; the browser stays where it was.
#[derive(Debug, Clone, PartialEq)]
pub enum BrowserError {
    /// The folder can't be listed; `error` is the system's message.
    FolderOpenFailed { dir: PathBuf, error: String },
    /// A typed path ending in `/` names no folder.
    NoSuchFolder(PathBuf),
}

/// What the interface should do after an action in the browser.
#[derive(Debug, Clone, PartialEq)]
pub enum Action {
    /// Nothing outside the browser changes.
    None,
    /// Open (or create, if missing) this file and close the browser.
    Open(PathBuf),
    /// Save the document to this path; the caller checks with
    /// [`files::path_kind`] for an existing file or folder there.
    Save(PathBuf),
    /// Report this; the browser stays open.
    Error(BrowserError),
}

#[derive(Debug)]
pub struct Browser {
    mode: Mode,
    dir: PathBuf,
    entries: Vec<Entry>,
    filter: String,
    selected: usize,
    home: Option<PathBuf>,
}

impl Browser {
    /// Opens the browser on `dir`.
    pub fn new(mode: Mode, dir: &Path) -> Result<Self, BrowserError> {
        let mut browser = Self {
            mode,
            dir: PathBuf::new(),
            entries: Vec::new(),
            filter: String::new(),
            selected: 0,
            home: files::home_dir(),
        };
        browser.go_to(dir, None)?;
        Ok(browser)
    }

    pub fn mode(&self) -> Mode {
        self.mode
    }

    /// The folder shown.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The typed text: a filter, a name to save under, or a path.
    pub fn filter(&self) -> &str {
        &self.filter
    }

    /// The index of the selected row.
    pub fn selected(&self) -> usize {
        self.selected
    }

    /// The lines to show, in order, for the current folder and filter.
    pub fn rows(&self) -> Vec<Row> {
        let filter = self.filter.trim();
        if filter.is_empty() {
            let mut rows = Vec::new();
            if self.dir.parent().is_some() {
                rows.push(Row::Parent);
            }
            rows.extend(
                files::filter_entries(&self.entries, "")
                    .into_iter()
                    .cloned()
                    .map(Row::Entry),
            );
            return rows;
        }
        if files::is_typed_path(filter) {
            return vec![Row::TypedPath(files::expand_path(
                filter,
                self.home.as_deref(),
                &self.dir,
            ))];
        }
        let matches = files::filter_entries(&self.entries, filter);
        if self.mode == Mode::Save {
            // The typed text is the file name, so saving under it comes
            // first; matching names below can be picked to reuse them.
            let mut rows = vec![Row::SaveHere(filter.to_string())];
            rows.extend(matches.into_iter().cloned().map(Row::Entry));
            return rows;
        }
        let exact = matches.iter().any(|e| e.name == filter);
        let mut rows: Vec<Row> = matches.into_iter().cloned().map(Row::Entry).collect();
        if !exact {
            // Last, so Enter picks the best match instead of creating a file
            // by accident; with nothing matching it's the only row.
            rows.push(Row::NewFile(filter.to_string()));
        }
        rows
    }

    /// Selects row `index`, kept within the rows.
    pub fn select(&mut self, index: usize) {
        self.selected = index.min(self.rows().len().saturating_sub(1));
    }

    /// Moves the selection by `delta` rows, stopping at the first and last.
    pub fn move_selection(&mut self, delta: isize) {
        self.select(self.selected.saturating_add_signed(delta));
    }

    /// Adds typed or pasted text to the filter (control characters, such
    /// as line breaks in a paste, are left out).
    pub fn insert(&mut self, text: &str) {
        self.filter.extend(text.chars().filter(|c| !c.is_control()));
        self.selected = 0;
    }

    /// Replaces the filter, for interfaces with a text field.
    pub fn set_filter(&mut self, text: &str) {
        self.filter.clear();
        self.insert(text);
    }

    /// Backspace: deletes the last typed character, or goes up a folder
    /// if nothing is typed.
    pub fn backspace(&mut self) -> Action {
        if self.filter.pop().is_none() {
            return self.go_up();
        }
        self.selected = 0;
        Action::None
    }

    /// Shows `dir` with an empty filter, selecting `select` if given.
    fn go_to(&mut self, dir: &Path, select: Option<&str>) -> Result<(), BrowserError> {
        let dir = std::fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
        let entries = files::list_dir(&dir).map_err(|e| BrowserError::FolderOpenFailed {
            dir: dir.clone(),
            error: e.to_string(),
        })?;
        self.dir = dir;
        self.entries = entries;
        self.filter.clear();
        self.selected = select
            .and_then(|name| {
                self.rows()
                    .iter()
                    .position(|r| matches!(r, Row::Entry(e) if e.name == name))
            })
            .unwrap_or(0);
        Ok(())
    }

    /// Goes to the folder above, selecting the one we came from.
    pub fn go_up(&mut self) -> Action {
        let Some(parent) = self.dir.parent().map(Path::to_path_buf) else {
            return Action::None;
        };
        let came_from = self
            .dir
            .file_name()
            .map(|n| n.to_string_lossy().into_owned());
        let result = self.go_to(&parent, came_from.as_deref());
        result.err().map_or(Action::None, Action::Error)
    }

    fn enter_dir(&mut self, dir: &Path) -> Action {
        let result = self.go_to(dir, None);
        result.err().map_or(Action::None, Action::Error)
    }

    /// Acts on the selected row (Enter, or a second click).
    pub fn activate(&mut self) -> Action {
        let Some(row) = self.rows().into_iter().nth(self.selected) else {
            return Action::None;
        };
        match row {
            Row::Parent => self.go_up(),
            Row::Entry(e) if e.is_dir => self.enter_dir(&self.dir.join(&e.name)),
            Row::Entry(e) => self.pick(self.dir.join(&e.name)),
            Row::NewFile(name) => Action::Open(self.dir.join(name)),
            Row::SaveHere(name) => Action::Save(self.dir.join(name)),
            Row::TypedPath(path) if path.is_dir() => self.enter_dir(&path),
            Row::TypedPath(path) if self.filter.trim().ends_with('/') => {
                Action::Error(BrowserError::NoSuchFolder(path))
            }
            Row::TypedPath(path) => self.pick(path),
        }
    }

    /// Opens or saves to a chosen file path, depending on the mode.
    fn pick(&self, path: PathBuf) -> Action {
        match self.mode {
            Mode::Open => Action::Open(path),
            Mode::Save => Action::Save(path),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn temp_dir(name: &str) -> PathBuf {
        // Nested in a folder of its own, so tests that go up land in a
        // small folder rather than /tmp, and cleanup can remove it all.
        let dir = std::env::temp_dir()
            .join(format!(
                "aued_core_browser_test_{}_{name}",
                std::process::id()
            ))
            .join("root");
        cleanup(&dir);
        fs::create_dir_all(&dir).unwrap();
        fs::canonicalize(dir).unwrap()
    }

    /// Removes a test folder together with its own parent folder.
    fn cleanup(dir: &Path) {
        if let Some(parent) = dir.parent() {
            let _ = fs::remove_dir_all(parent);
        }
    }

    /// A folder with `docs/` (holding `carta.txt`), `notas ñ 你好.txt`,
    /// `nota2.txt` and a hidden `.oculto`.
    fn sample(name: &str) -> PathBuf {
        let dir = temp_dir(name);
        fs::create_dir(dir.join("docs")).unwrap();
        fs::write(dir.join("docs").join("carta.txt"), "x").unwrap();
        fs::write(dir.join("notas ñ 你好.txt"), "x").unwrap();
        fs::write(dir.join("nota2.txt"), "x").unwrap();
        fs::write(dir.join(".oculto"), "x").unwrap();
        dir
    }

    fn labels(b: &Browser) -> Vec<String> {
        b.rows()
            .iter()
            .map(|r| match r {
                Row::Parent => "../".to_string(),
                Row::Entry(e) if e.is_dir => format!("{}/", e.name),
                Row::Entry(e) => e.name.clone(),
                Row::NewFile(n) => format!("new:{n}"),
                Row::SaveHere(n) => format!("save:{n}"),
                Row::TypedPath(p) => format!("path:{}", p.display()),
            })
            .collect()
    }

    #[test]
    fn lists_parent_then_folders_then_files_without_hidden_ones() {
        let dir = sample("list");
        let b = Browser::new(Mode::Open, &dir).unwrap();
        assert_eq!(
            labels(&b),
            vec!["../", "docs/", "nota2.txt", "notas ñ 你好.txt"]
        );
        assert_eq!(b.mode(), Mode::Open);
        cleanup(&dir);
    }

    #[test]
    fn entering_a_folder_and_going_back_up_to_it() {
        let dir = sample("navigate");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.move_selection(1); // docs/
        assert_eq!(b.activate(), Action::None);
        assert_eq!(b.dir(), dir.join("docs"));
        assert_eq!(labels(&b), vec!["../", "carta.txt"]);

        assert_eq!(b.backspace(), Action::None);
        assert_eq!(b.dir(), dir);
        assert_eq!(b.selected(), 1, "the folder we came from is selected");

        b.move_selection(-1); // ../
        b.activate();
        assert_eq!(b.dir(), dir.parent().unwrap());
        cleanup(&dir);
    }

    #[test]
    fn activating_a_file_opens_it() {
        let dir = sample("open");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.select(usize::MAX);
        assert_eq!(b.activate(), Action::Open(dir.join("notas ñ 你好.txt")));
        cleanup(&dir);
    }

    #[test]
    fn typing_filters_and_offers_a_new_file_last() {
        let dir = sample("filter");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.insert("NOTA");
        assert_eq!(
            labels(&b),
            vec!["nota2.txt", "notas ñ 你好.txt", "new:NOTA"]
        );
        assert_eq!(b.activate(), Action::Open(dir.join("nota2.txt")));
        cleanup(&dir);
    }

    #[test]
    fn no_match_offers_only_the_new_file() {
        let dir = sample("new_file");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.insert("receta.txt");
        assert_eq!(labels(&b), vec!["new:receta.txt"]);
        assert_eq!(b.activate(), Action::Open(dir.join("receta.txt")));
        cleanup(&dir);
    }

    #[test]
    fn an_exact_name_needs_no_new_file_row() {
        let dir = sample("exact");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.insert("nota2.txt");
        assert_eq!(labels(&b), vec!["nota2.txt"]);
        cleanup(&dir);
    }

    #[test]
    fn a_dot_shows_hidden_files_and_backspace_edits_the_filter() {
        let dir = sample("hidden");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.insert(".");
        assert!(labels(&b).contains(&".oculto".to_string()));
        b.backspace();
        assert_eq!(b.dir(), dir, "backspace removed the dot, didn't go up");
        assert_eq!(labels(&b)[0], "../");
        cleanup(&dir);
    }

    #[test]
    fn set_filter_replaces_and_drops_control_characters() {
        let dir = sample("set_filter");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        b.insert("abc");
        b.move_selection(1);
        b.set_filter("nota\n");
        assert_eq!(b.filter(), "nota");
        assert_eq!(b.selected(), 0);
        cleanup(&dir);
    }

    #[test]
    fn typed_paths_go_to_folders_or_open_files() {
        let dir = sample("typed");
        let mut b = Browser::new(Mode::Open, dir.parent().unwrap()).unwrap();
        b.insert(&dir.join("docs").display().to_string());
        assert_eq!(b.activate(), Action::None);
        assert_eq!(b.dir(), dir.join("docs"));

        b.insert(&dir.join("nota2.txt").display().to_string());
        assert_eq!(b.activate(), Action::Open(dir.join("nota2.txt")));
        cleanup(&dir);
    }

    #[test]
    fn home_shortcut_expands() {
        let dir = sample("home");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.home = Some(dir.clone());
        b.insert("~/docs");
        assert_eq!(
            labels(&b),
            vec![format!("path:{}", dir.join("docs").display())]
        );
        cleanup(&dir);
    }

    #[test]
    fn a_missing_folder_is_an_error_and_the_browser_stays() {
        let dir = sample("missing");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.insert("/no/such/aued/folder/");
        assert_eq!(
            b.activate(),
            Action::Error(BrowserError::NoSuchFolder(PathBuf::from(
                "/no/such/aued/folder/"
            )))
        );
        assert_eq!(b.dir(), dir, "stays where it was");
        assert!(matches!(
            Browser::new(Mode::Open, Path::new("/no/such/aued/folder")),
            Err(BrowserError::FolderOpenFailed { .. })
        ));
        cleanup(&dir);
    }

    #[test]
    fn save_mode_lists_like_open_until_a_name_is_typed() {
        let dir = sample("save_list");
        let b = Browser::new(Mode::Save, &dir).unwrap();
        assert_eq!(
            labels(&b),
            vec!["../", "docs/", "nota2.txt", "notas ñ 你好.txt"]
        );
        cleanup(&dir);
    }

    #[test]
    fn save_mode_offers_save_here_first_then_matching_names() {
        let dir = sample("save_here");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        b.insert("nota");
        assert_eq!(
            labels(&b),
            vec!["save:nota", "nota2.txt", "notas ñ 你好.txt"]
        );
        assert_eq!(b.activate(), Action::Save(dir.join("nota")));
        cleanup(&dir);
    }

    #[test]
    fn save_mode_on_an_existing_file_saves_over_it() {
        let dir = sample("save_existing");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        b.select(usize::MAX);
        assert_eq!(b.activate(), Action::Save(dir.join("notas ñ 你好.txt")));
        cleanup(&dir);
    }

    #[test]
    fn save_mode_goes_into_folders_and_saves_there() {
        let dir = sample("save_folder");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        b.move_selection(1); // docs/
        assert_eq!(b.activate(), Action::None);
        b.insert("receta ñ.txt");
        assert_eq!(
            b.activate(),
            Action::Save(dir.join("docs").join("receta ñ.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn save_mode_typed_paths_save_there() {
        let dir = sample("save_typed");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        b.insert(&dir.join("docs").join("x.txt").display().to_string());
        assert_eq!(b.activate(), Action::Save(dir.join("docs").join("x.txt")));
        cleanup(&dir);
    }

    #[test]
    fn selection_stays_within_the_rows() {
        let dir = sample("bounds");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.move_selection(10);
        assert_eq!(b.selected(), 3);
        b.move_selection(-10);
        assert_eq!(b.selected(), 0);
        b.select(2);
        assert_eq!(b.selected(), 2);
        cleanup(&dir);
    }
}
