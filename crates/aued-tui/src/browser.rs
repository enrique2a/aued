//! The file browser shown by Ctrl+O and by "Save as": a folder listing you
//! move through with the arrows and filter by typing, so nobody has to type
//! full paths.

use std::path::{Path, PathBuf};

use aued_core::files::{self, Entry};
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::Paragraph;
use ratatui::Frame;
use unicode_width::UnicodeWidthStr;

use crate::tr::{t, tf};

/// What the browser is for.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Mode {
    /// Pick a file to open (Ctrl+O).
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

/// What the editor should do after a key press in the browser.
#[derive(Debug, PartialEq)]
pub enum Action {
    /// Nothing outside the browser changes.
    None,
    /// Close the browser without opening anything.
    Cancel,
    /// Open (or create, if missing) this file and close the browser.
    Open(PathBuf),
    /// Save the document to this path (the caller checks for an existing
    /// file or folder there).
    Save(PathBuf),
    /// Show this message in the status bar; the browser stays open.
    Message(String),
}

pub struct Browser {
    mode: Mode,
    dir: PathBuf,
    entries: Vec<Entry>,
    filter: String,
    selected: usize,
    scroll: usize,
    page: usize,
    /// Screen rows of the list as last drawn: (first row, row count).
    list_rows: (u16, usize),
    home: Option<PathBuf>,
}

impl Browser {
    /// Opens the browser on `dir`. Fails with a status message if the
    /// folder can't be read.
    pub fn new(mode: Mode, dir: &Path) -> Result<Self, String> {
        let mut browser = Self {
            mode,
            dir: PathBuf::new(),
            entries: Vec::new(),
            filter: String::new(),
            selected: 0,
            scroll: 0,
            page: 10,
            list_rows: (0, 0),
            home: files::home_dir(),
        };
        browser.go_to(dir, None)?;
        Ok(browser)
    }

    #[cfg(test)]
    pub fn dir(&self) -> &Path {
        &self.dir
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

    /// Shows `dir` with an empty filter, selecting `select` if given.
    fn go_to(&mut self, dir: &Path, select: Option<&str>) -> Result<(), String> {
        let dir = std::fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
        let entries = files::list_dir(&dir).map_err(|e| {
            tf(
                "folder-open-failed",
                &[
                    ("dir", &dir.display().to_string()),
                    ("error", &e.to_string()),
                ],
            )
        })?;
        self.dir = dir;
        self.entries = entries;
        self.filter.clear();
        self.scroll = 0;
        self.selected = select
            .and_then(|name| {
                self.rows()
                    .iter()
                    .position(|r| matches!(r, Row::Entry(e) if e.name == name))
            })
            .unwrap_or(0);
        Ok(())
    }

    fn go_up(&mut self) -> Action {
        let Some(parent) = self.dir.parent().map(Path::to_path_buf) else {
            return Action::None;
        };
        let came_from = self
            .dir
            .file_name()
            .map(|n| n.to_string_lossy().into_owned());
        let result = self.go_to(&parent, came_from.as_deref());
        result.err().map_or(Action::None, Action::Message)
    }

    fn enter_dir(&mut self, dir: &Path) -> Action {
        let result = self.go_to(dir, None);
        result.err().map_or(Action::None, Action::Message)
    }

    /// Adds pasted text to the filter, e.g. a full path.
    pub fn paste(&mut self, text: &str) {
        self.filter.extend(text.chars().filter(|c| !c.is_control()));
        self.selected = 0;
    }

    pub fn handle_key(&mut self, key: KeyEvent) -> Action {
        let row_count = self.rows().len();
        let last = row_count.saturating_sub(1);
        match key.code {
            KeyCode::Esc => return Action::Cancel,
            KeyCode::Up => self.selected = self.selected.saturating_sub(1),
            KeyCode::Down => self.selected = (self.selected + 1).min(last),
            KeyCode::PageUp => self.selected = self.selected.saturating_sub(self.page),
            KeyCode::PageDown => self.selected = (self.selected + self.page).min(last),
            KeyCode::Home => self.selected = 0,
            KeyCode::End => self.selected = last,
            KeyCode::Backspace if self.filter.is_empty() => return self.go_up(),
            KeyCode::Backspace => {
                self.filter.pop();
                self.selected = 0;
            }
            KeyCode::Enter => return self.activate(),
            KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => {}
            KeyCode::Char(c) => {
                self.filter.push(c);
                self.selected = 0;
            }
            _ => {}
        }
        Action::None
    }

    /// Click on a row selects it; a click on the row that's already
    /// selected (so also a double-click) acts on it like Enter. The wheel
    /// moves the selection, which scrolls the list.
    pub fn handle_mouse(&mut self, m: MouseEvent) -> Action {
        let last = self.rows().len().saturating_sub(1);
        match m.kind {
            MouseEventKind::ScrollUp => self.selected = self.selected.saturating_sub(3),
            MouseEventKind::ScrollDown => self.selected = (self.selected + 3).min(last),
            MouseEventKind::Down(MouseButton::Left) => {
                let (top, count) = self.list_rows;
                let Some(offset) = m.row.checked_sub(top).map(usize::from) else {
                    return Action::None;
                };
                let row = self.scroll + offset;
                if offset >= count || row > last {
                    return Action::None;
                }
                if row == self.selected {
                    return self.activate();
                }
                self.selected = row;
            }
            _ => {}
        }
        Action::None
    }

    /// Acts on the selected row (Enter).
    fn activate(&mut self) -> Action {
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
            Row::TypedPath(path) if self.filter.trim().ends_with('/') => Action::Message(tf(
                "no-such-folder",
                &[("path", &path.display().to_string())],
            )),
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

    /// The status-bar hint for this mode.
    pub fn hint(&self) -> String {
        match self.mode {
            Mode::Open => t("browser-hint-open"),
            Mode::Save => t("browser-hint-save"),
        }
    }

    /// Draws the browser over `area` and returns where the text cursor
    /// goes (at the end of the filter).
    pub fn render(&mut self, frame: &mut Frame, area: Rect) -> (u16, u16) {
        let rows = self.rows();
        self.selected = self.selected.min(rows.len().saturating_sub(1));
        // Title line on top, filter line at the bottom, the list between.
        let list_height = (area.height as usize).saturating_sub(2).max(1);
        self.list_rows = (area.y + 1, list_height);
        self.page = list_height.saturating_sub(1).max(1);
        if self.selected < self.scroll {
            self.scroll = self.selected;
        } else if self.selected >= self.scroll + list_height {
            self.scroll = self.selected + 1 - list_height;
        }

        let title_key = match self.mode {
            Mode::Open => "browser-title-open",
            Mode::Save => "browser-title-save",
        };
        let mut lines = vec![Line::styled(
            format!(
                " {}",
                tf(title_key, &[("dir", &self.dir.display().to_string())])
            ),
            Style::new().add_modifier(Modifier::BOLD),
        )];
        for (i, row) in rows.iter().enumerate().skip(self.scroll).take(list_height) {
            let text = match row {
                Row::Parent => " ../".to_string(),
                Row::Entry(e) if e.is_dir => format!(" {}/", e.name),
                Row::Entry(e) => format!(" {}", e.name),
                Row::NewFile(name) => format!(" {}", tf("browser-new-file", &[("name", name)])),
                Row::SaveHere(name) => format!(" {}", tf("browser-save-here", &[("name", name)])),
                Row::TypedPath(path) if path.is_dir() => format!(
                    " {}",
                    tf(
                        "browser-go-to",
                        &[("path", &format!("{}/", path.display()))]
                    )
                ),
                Row::TypedPath(path) if self.mode == Mode::Save => format!(
                    " {}",
                    tf("browser-save-as", &[("path", &path.display().to_string())])
                ),
                Row::TypedPath(path) => format!(
                    " {}",
                    tf(
                        "browser-open-path",
                        &[("path", &path.display().to_string())]
                    )
                ),
            };
            let style = if i == self.selected {
                Style::new().add_modifier(Modifier::REVERSED)
            } else {
                Style::new()
            };
            lines.push(Line::styled(text, style));
        }
        if rows.is_empty() {
            lines.push(Line::raw(format!(" {}", t("browser-empty"))));
        }
        while lines.len() < list_height + 1 {
            lines.push(Line::raw(""));
        }
        let prompt = format!(" > {}", self.filter);
        let cursor_x = area.x + UnicodeWidthStr::width(prompt.as_str()) as u16;
        lines.push(Line::raw(prompt));
        frame.render_widget(Paragraph::new(lines), area);
        let cursor_y = area.y + (list_height + 1) as u16;
        (
            cursor_x.min(area.right().saturating_sub(1)),
            cursor_y.min(area.bottom().saturating_sub(1)),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crossterm::event::KeyEvent;
    use std::fs;

    fn temp_dir(name: &str) -> PathBuf {
        // Nested in a folder of its own, so tests that go up land in a
        // small folder rather than /tmp, and cleanup can remove it all.
        let dir = std::env::temp_dir()
            .join(format!("aued_browser_test_{}_{name}", std::process::id()))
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

    fn press(b: &mut Browser, code: KeyCode) -> Action {
        b.handle_key(KeyEvent::new(code, KeyModifiers::NONE))
    }

    fn type_text(b: &mut Browser, text: &str) {
        for c in text.chars() {
            press(b, KeyCode::Char(c));
        }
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
        cleanup(&dir);
    }

    #[test]
    fn enter_on_a_folder_goes_in_and_backspace_comes_back_to_it() {
        let dir = sample("navigate");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        press(&mut b, KeyCode::Down); // docs/
        assert_eq!(press(&mut b, KeyCode::Enter), Action::None);
        assert_eq!(b.dir(), dir.join("docs"));
        assert_eq!(labels(&b), vec!["../", "carta.txt"]);

        assert_eq!(press(&mut b, KeyCode::Backspace), Action::None);
        assert_eq!(b.dir(), dir);
        assert_eq!(b.selected, 1, "the folder we came from is selected");

        press(&mut b, KeyCode::Up); // ../
        press(&mut b, KeyCode::Enter);
        assert_eq!(b.dir(), dir.parent().unwrap());
        cleanup(&dir);
    }

    #[test]
    fn enter_on_a_file_opens_it() {
        let dir = sample("open");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        press(&mut b, KeyCode::End);
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Open(dir.join("notas ñ 你好.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn typing_filters_and_offers_a_new_file_last() {
        let dir = sample("filter");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        type_text(&mut b, "NOTA");
        assert_eq!(
            labels(&b),
            vec!["nota2.txt", "notas ñ 你好.txt", "new:NOTA"]
        );
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Open(dir.join("nota2.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn no_match_offers_only_the_new_file() {
        let dir = sample("new_file");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        type_text(&mut b, "receta.txt");
        assert_eq!(labels(&b), vec!["new:receta.txt"]);
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Open(dir.join("receta.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn an_exact_name_needs_no_new_file_row() {
        let dir = sample("exact");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        type_text(&mut b, "nota2.txt");
        assert_eq!(labels(&b), vec!["nota2.txt"]);
        cleanup(&dir);
    }

    #[test]
    fn a_dot_shows_hidden_files_and_backspace_edits_the_filter() {
        let dir = sample("hidden");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        type_text(&mut b, ".");
        assert!(labels(&b).contains(&".oculto".to_string()));
        press(&mut b, KeyCode::Backspace);
        assert_eq!(b.dir(), dir, "backspace removed the dot, didn't go up");
        assert_eq!(labels(&b)[0], "../");
        cleanup(&dir);
    }

    #[test]
    fn typed_paths_go_to_folders_or_open_files() {
        let dir = sample("typed");
        let mut b = Browser::new(Mode::Open, dir.parent().unwrap()).unwrap();
        b.paste(&dir.join("docs").display().to_string());
        assert_eq!(press(&mut b, KeyCode::Enter), Action::None);
        assert_eq!(b.dir(), dir.join("docs"));

        b.paste(&dir.join("nota2.txt").display().to_string());
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Open(dir.join("nota2.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn home_shortcut_expands() {
        let dir = sample("home");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.home = Some(dir.clone());
        type_text(&mut b, "~/docs");
        assert_eq!(
            labels(&b),
            vec![format!("path:{}", dir.join("docs").display())]
        );
        cleanup(&dir);
    }

    #[test]
    fn an_unreadable_folder_reports_and_stays() {
        let dir = sample("missing");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        type_text(&mut b, "/no/such/aued/folder/");
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Message("No such folder: /no/such/aued/folder/".to_string())
        );
        assert_eq!(b.dir(), dir, "stays where it was");
        assert!(Browser::new(Mode::Open, Path::new("/no/such/aued/folder")).is_err());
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
        type_text(&mut b, "nota");
        assert_eq!(
            labels(&b),
            vec!["save:nota", "nota2.txt", "notas ñ 你好.txt"]
        );
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Save(dir.join("nota"))
        );
        cleanup(&dir);
    }

    #[test]
    fn save_mode_enter_on_an_existing_file_saves_over_it() {
        let dir = sample("save_existing");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        press(&mut b, KeyCode::End);
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Save(dir.join("notas ñ 你好.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn save_mode_goes_into_folders_and_saves_there() {
        let dir = sample("save_folder");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        press(&mut b, KeyCode::Down); // docs/
        assert_eq!(press(&mut b, KeyCode::Enter), Action::None);
        type_text(&mut b, "receta ñ.txt");
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Save(dir.join("docs").join("receta ñ.txt"))
        );
        cleanup(&dir);
    }

    #[test]
    fn save_mode_typed_paths_save_there() {
        let dir = sample("save_typed");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        b.paste(&dir.join("docs").join("x.txt").display().to_string());
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Save(dir.join("docs").join("x.txt"))
        );
        cleanup(&dir);
    }

    fn click(b: &mut Browser, row: u16) -> Action {
        b.handle_mouse(MouseEvent {
            kind: MouseEventKind::Down(MouseButton::Left),
            column: 3,
            row,
            modifiers: KeyModifiers::NONE,
        })
    }

    fn wheel(b: &mut Browser, kind: MouseEventKind) {
        b.handle_mouse(MouseEvent {
            kind,
            column: 3,
            row: 2,
            modifiers: KeyModifiers::NONE,
        });
    }

    #[test]
    fn click_selects_and_a_second_click_acts() {
        let dir = sample("mouse_click");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.list_rows = (1, 5); // the list starts on screen row 1
                              // Rows: ../ docs/ nota2.txt notas ñ 你好.txt
        assert_eq!(click(&mut b, 4), Action::None);
        assert_eq!(b.selected, 3);
        assert_eq!(click(&mut b, 4), Action::Open(dir.join("notas ñ 你好.txt")));

        assert_eq!(click(&mut b, 2), Action::None);
        assert_eq!(click(&mut b, 2), Action::None, "entered docs/");
        assert_eq!(b.dir(), dir.join("docs"));
        cleanup(&dir);
    }

    #[test]
    fn clicks_outside_the_list_do_nothing() {
        let dir = sample("mouse_outside");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.list_rows = (1, 5);
        assert_eq!(click(&mut b, 0), Action::None, "title row");
        assert_eq!(click(&mut b, 5), Action::None, "below the last entry");
        assert_eq!(click(&mut b, 6), Action::None, "filter row");
        assert_eq!(b.selected, 0);
        cleanup(&dir);
    }

    #[test]
    fn wheel_moves_the_selection_within_bounds() {
        let dir = sample("mouse_wheel");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        wheel(&mut b, MouseEventKind::ScrollDown);
        assert_eq!(b.selected, 3);
        wheel(&mut b, MouseEventKind::ScrollDown);
        assert_eq!(b.selected, 3);
        wheel(&mut b, MouseEventKind::ScrollUp);
        assert_eq!(b.selected, 0);
        cleanup(&dir);
    }

    #[test]
    fn selection_stays_within_the_rows() {
        let dir = sample("bounds");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        for _ in 0..10 {
            press(&mut b, KeyCode::Down);
        }
        assert_eq!(b.selected, 3);
        press(&mut b, KeyCode::PageUp);
        assert_eq!(b.selected, 0);
        assert_eq!(press(&mut b, KeyCode::Esc), Action::Cancel);
        cleanup(&dir);
    }
}
