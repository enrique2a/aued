//! The console's file browser for Ctrl+O and "Save as". The folder, filter,
//! rows and what Enter does live in `aued_core::browser`, shared with the
//! graphical app; this module maps keys and clicks to it, scrolls, draws,
//! and words its messages in the current language.

use std::path::{Path, PathBuf};

use aued_core::browser::{self, BrowserError, Row};
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::Paragraph;
use ratatui::Frame;
use unicode_width::UnicodeWidthStr;

use crate::tr::{t, tf};

pub use aued_core::browser::Mode;

/// What the editor should do after a key press or click in the browser.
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

/// The text for a browser error in the current language.
fn message(error: &BrowserError) -> String {
    match error {
        BrowserError::FolderOpenFailed { dir, error } => tf(
            "folder-open-failed",
            &[("dir", &dir.display().to_string()), ("error", error)],
        ),
        BrowserError::NoSuchFolder(path) => {
            tf("no-such-folder", &[("path", &path.display().to_string())])
        }
    }
}

impl From<browser::Action> for Action {
    fn from(action: browser::Action) -> Self {
        match action {
            browser::Action::None => Action::None,
            browser::Action::Open(path) => Action::Open(path),
            browser::Action::Save(path) => Action::Save(path),
            browser::Action::Error(e) => Action::Message(message(&e)),
        }
    }
}

/// What the browser is open for, when it is for the key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyUse {
    /// Where to write a backup of the key.
    BackUp,
    /// The backup (or key file) to restore.
    Restore,
}

pub struct Browser {
    inner: browser::Browser,
    scroll: usize,
    page: usize,
    /// Screen rows of the list as last drawn: (first row, row count).
    list_rows: (u16, usize),
    /// Save encrypted's browser: the name gets `.age`, and saving always
    /// asks the key or a password.
    encrypt: bool,
    /// For the key: a backup or a restore.
    key_use: Option<KeyUse>,
}

impl Browser {
    /// Opens the browser on `dir`. Fails with a status message if the
    /// folder can't be read.
    pub fn new(mode: Mode, dir: &Path) -> Result<Self, String> {
        let inner = browser::Browser::new(mode, dir).map_err(|e| message(&e))?;
        Ok(Self {
            inner,
            scroll: 0,
            page: 10,
            list_rows: (0, 0),
            encrypt: false,
            key_use: None,
        })
    }

    /// Makes this Save encrypted's browser, offering `name` (if any).
    pub fn encrypt(&mut self, name: Option<&str>) {
        self.encrypt = true;
        if let Some(name) = name {
            self.inner.set_filter(name);
        }
    }

    /// Makes this the key's browser, offering `name` (if any).
    pub fn for_key(&mut self, key_use: KeyUse, name: Option<&str>) {
        self.key_use = Some(key_use);
        if let Some(name) = name {
            self.inner.set_filter(name);
        }
    }

    /// What it is open for, if for the key.
    pub fn key_use(&self) -> Option<KeyUse> {
        self.key_use
    }

    /// Whether this is Save encrypted's browser.
    pub fn encrypts(&self) -> bool {
        self.encrypt
    }

    /// Adds pasted text to the filter, e.g. a full path.
    pub fn paste(&mut self, text: &str) {
        self.inner.insert(text);
    }

    pub fn handle_key(&mut self, key: KeyEvent) -> Action {
        let page = self.page as isize;
        match key.code {
            KeyCode::Esc => return Action::Cancel,
            KeyCode::Up => self.inner.move_selection(-1),
            KeyCode::Down => self.inner.move_selection(1),
            KeyCode::PageUp => self.inner.move_selection(-page),
            KeyCode::PageDown => self.inner.move_selection(page),
            KeyCode::Home => self.inner.select(0),
            KeyCode::End => self.inner.select(usize::MAX),
            KeyCode::Backspace => return self.inner.backspace().into(),
            KeyCode::Enter => return self.inner.activate().into(),
            KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => {}
            KeyCode::Char(c) => self.inner.insert(&c.to_string()),
            _ => {}
        }
        Action::None
    }

    /// Click on a row selects it; a click on the row that's already
    /// selected (so also a double-click) acts on it like Enter. The wheel
    /// moves the selection, which scrolls the list.
    pub fn handle_mouse(&mut self, m: MouseEvent) -> Action {
        let last = self.inner.rows().len().saturating_sub(1);
        match m.kind {
            MouseEventKind::ScrollUp => self.inner.move_selection(-3),
            MouseEventKind::ScrollDown => self.inner.move_selection(3),
            MouseEventKind::Down(MouseButton::Left) => {
                let (top, count) = self.list_rows;
                let Some(offset) = m.row.checked_sub(top).map(usize::from) else {
                    return Action::None;
                };
                let row = self.scroll + offset;
                if offset >= count || row > last {
                    return Action::None;
                }
                if row == self.inner.selected() {
                    return self.inner.activate().into();
                }
                self.inner.select(row);
            }
            _ => {}
        }
        Action::None
    }

    /// The status-bar hint for this mode.
    pub fn hint(&self) -> String {
        match self.inner.mode() {
            Mode::Open => t("browser-hint-open"),
            Mode::Save => t("browser-hint-save"),
        }
    }

    /// Draws the browser over `area` and returns where the text cursor
    /// goes (at the end of the filter).
    pub fn render(&mut self, frame: &mut Frame, area: Rect) -> (u16, u16) {
        let rows = self.inner.rows();
        let selected = self.inner.selected();
        // Title line on top, filter line at the bottom, the list between.
        let list_height = (area.height as usize).saturating_sub(2).max(1);
        self.list_rows = (area.y + 1, list_height);
        self.page = list_height.saturating_sub(1).max(1);
        if selected < self.scroll {
            self.scroll = selected;
        } else if selected >= self.scroll + list_height {
            self.scroll = selected + 1 - list_height;
        }

        let title_key = match (self.inner.mode(), self.key_use) {
            (_, Some(KeyUse::BackUp)) => "browser-title-key-backup",
            (_, Some(KeyUse::Restore)) => "browser-title-key-restore",
            (mode, None) => match mode {
                Mode::Open => "browser-title-open",
                Mode::Save if self.encrypt => "browser-title-save-encrypted",
                Mode::Save => "browser-title-save",
            },
        };
        let mut lines = vec![Line::styled(
            format!(
                " {}",
                tf(
                    title_key,
                    &[("dir", &self.inner.dir().display().to_string())]
                )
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
                Row::TypedPath(path) if self.inner.mode() == Mode::Save => format!(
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
            let style = if i == selected {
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
        let prompt = format!(" > {}", self.inner.filter());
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
    // The browser's behavior is tested in aued_core::browser; these test
    // the console's keys, clicks and messages on top of it.
    use super::*;
    use std::fs;

    /// A folder with `docs/`, `nota2.txt` and `notas ñ 你好.txt`, in a
    /// parent of its own that [`cleanup`] removes.
    fn sample(name: &str) -> PathBuf {
        let dir = std::env::temp_dir()
            .join(format!("aued_browser_test_{}_{name}", std::process::id()))
            .join("root");
        cleanup(&dir);
        fs::create_dir_all(dir.join("docs")).unwrap();
        fs::write(dir.join("notas ñ 你好.txt"), "x").unwrap();
        fs::write(dir.join("nota2.txt"), "x").unwrap();
        aued_core::files::canonical(&dir)
    }

    fn cleanup(dir: &Path) {
        if let Some(parent) = dir.parent() {
            let _ = fs::remove_dir_all(parent);
        }
    }

    fn press(b: &mut Browser, code: KeyCode) -> Action {
        b.handle_key(KeyEvent::new(code, KeyModifiers::NONE))
    }

    #[test]
    fn keys_move_type_and_act() {
        let dir = sample("keys");
        let mut b = Browser::new(Mode::Save, &dir).unwrap();
        press(&mut b, KeyCode::End);
        assert_eq!(b.inner.selected(), 3);
        press(&mut b, KeyCode::PageUp);
        assert_eq!(b.inner.selected(), 0);
        press(&mut b, KeyCode::Down); // docs/
        assert_eq!(press(&mut b, KeyCode::Enter), Action::None);
        assert_eq!(b.inner.dir(), dir.join("docs"));
        for c in "x ñ.txt".chars() {
            press(&mut b, KeyCode::Char(c));
        }
        b.handle_key(KeyEvent::new(KeyCode::Char('s'), KeyModifiers::CONTROL));
        assert_eq!(b.inner.filter(), "x ñ.txt", "Ctrl+letters don't type");
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Save(dir.join("docs").join("x ñ.txt"))
        );
        press(&mut b, KeyCode::Backspace);
        assert_eq!(b.inner.filter(), "x ñ.tx", "Backspace edits the name");
        assert_eq!(press(&mut b, KeyCode::Esc), Action::Cancel);
        cleanup(&dir);
    }

    #[test]
    fn errors_are_worded_in_the_current_language() {
        let dir = sample("errors");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        b.paste("/no/such/aued/folder/");
        assert_eq!(
            press(&mut b, KeyCode::Enter),
            Action::Message("No such folder: /no/such/aued/folder/".to_string())
        );
        crate::tr::set_lang(aued_core::i18n::Lang::Es);
        let err = Browser::new(Mode::Open, Path::new("/no/such/aued/folder")).err();
        crate::tr::set_lang(aued_core::i18n::Lang::En);
        assert!(
            err.as_deref()
                .is_some_and(|m| m.starts_with("No se puede abrir la carpeta /no/such/aued/folder")),
            "{err:?}"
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
        // The list starts on screen row 1.
        // Rows: ../ docs/ nota2.txt notas ñ 你好.txt
        b.list_rows = (1, 5);
        assert_eq!(click(&mut b, 4), Action::None);
        assert_eq!(b.inner.selected(), 3);
        assert_eq!(click(&mut b, 4), Action::Open(dir.join("notas ñ 你好.txt")));

        assert_eq!(click(&mut b, 2), Action::None);
        assert_eq!(click(&mut b, 2), Action::None, "entered docs/");
        assert_eq!(b.inner.dir(), dir.join("docs"));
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
        assert_eq!(b.inner.selected(), 0);
        cleanup(&dir);
    }

    #[test]
    fn wheel_moves_the_selection_within_bounds() {
        let dir = sample("mouse_wheel");
        let mut b = Browser::new(Mode::Open, &dir).unwrap();
        wheel(&mut b, MouseEventKind::ScrollDown);
        assert_eq!(b.inner.selected(), 3);
        wheel(&mut b, MouseEventKind::ScrollDown);
        assert_eq!(b.inner.selected(), 3);
        wheel(&mut b, MouseEventKind::ScrollUp);
        assert_eq!(b.inner.selected(), 0);
        cleanup(&dir);
    }
}
