//! The status-bar prompt for a password: to open a file encrypted with
//! one, or to save a file with a new one (typed twice, so a typo can't
//! lock the file away). What is typed shows as `*`.

use std::path::{Path, PathBuf};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use crate::short_name;
use crate::tr::{t, tf};

/// What the password is for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Purpose {
    /// Opening this file.
    Open(PathBuf),
    /// Saving to this file with a new password.
    Save(PathBuf),
}

/// What a key did to the prompt.
#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    /// Still typing.
    Typing,
    /// Esc: no password.
    Cancel,
    /// The password, given (and, to save, the same twice).
    Done(String),
    /// Enter on nothing; the prompt stays.
    Empty,
    /// The second entry didn't match the first; it starts over.
    Mismatch,
}

pub struct PasswordPrompt {
    purpose: Purpose,
    /// To save: the first entry, while the second is typed.
    first: Option<String>,
    input: String,
}

impl PasswordPrompt {
    pub fn new(purpose: Purpose) -> Self {
        Self {
            purpose,
            first: None,
            input: String::new(),
        }
    }

    pub fn purpose(&self) -> &Purpose {
        &self.purpose
    }

    pub fn path(&self) -> &Path {
        match &self.purpose {
            Purpose::Open(path) | Purpose::Save(path) => path,
        }
    }

    pub fn handle_key(&mut self, key: KeyEvent) -> Outcome {
        match key.code {
            KeyCode::Esc => Outcome::Cancel,
            KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => Outcome::Typing,
            KeyCode::Char(c) => {
                self.input.push(c);
                Outcome::Typing
            }
            KeyCode::Backspace => {
                self.input.pop();
                Outcome::Typing
            }
            KeyCode::Enter => self.enter(),
            _ => Outcome::Typing,
        }
    }

    /// Pasted text, as if typed; line breaks are dropped.
    pub fn paste(&mut self, text: &str) {
        self.input
            .extend(text.chars().filter(|c| !matches!(c, '\n' | '\r')));
    }

    /// After a wrong password: empty, to type it again.
    pub fn clear(&mut self) {
        self.input.clear();
    }

    fn enter(&mut self) -> Outcome {
        if self.input.is_empty() {
            return Outcome::Empty;
        }
        let input = std::mem::take(&mut self.input);
        match (&self.purpose, self.first.take()) {
            (Purpose::Open(_), _) => Outcome::Done(input),
            (Purpose::Save(_), None) => {
                self.first = Some(input);
                Outcome::Typing
            }
            (Purpose::Save(_), Some(first)) if first == input => Outcome::Done(input),
            (Purpose::Save(_), Some(_)) => Outcome::Mismatch,
        }
    }

    /// The status-bar line: what is asked, and a `*` per character.
    pub fn line(&self) -> String {
        let file = short_name(self.path());
        let question = match (&self.purpose, &self.first) {
            (Purpose::Open(_), _) => tf("password-open", &[("file", &file)]),
            (Purpose::Save(_), None) => tf("password-new", &[("file", &file)]),
            (Purpose::Save(_), Some(_)) => t("password-again"),
        };
        let stars = "*".repeat(self.input.chars().count());
        format!("{question} {stars}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(code: KeyCode) -> KeyEvent {
        KeyEvent::new(code, KeyModifiers::NONE)
    }

    fn type_text(prompt: &mut PasswordPrompt, text: &str) {
        for c in text.chars() {
            assert_eq!(prompt.handle_key(key(KeyCode::Char(c))), Outcome::Typing);
        }
    }

    #[test]
    fn opening_takes_one_entry_and_hides_it() {
        let mut prompt = PasswordPrompt::new(Purpose::Open("/tmp/notes.age".into()));
        assert_eq!(prompt.handle_key(key(KeyCode::Enter)), Outcome::Empty);
        type_text(&mut prompt, "pá55");
        prompt.handle_key(key(KeyCode::Backspace));
        prompt.paste("5\n");
        let line = prompt.line();
        assert!(line.starts_with("Password for notes.age"), "{line}");
        assert!(line.ends_with(" ****"), "a star per character: {line}");
        assert!(!line.contains("pá"), "never shown");
        // Ctrl+ keys are not typed.
        let ctrl_s = KeyEvent::new(KeyCode::Char('s'), KeyModifiers::CONTROL);
        assert_eq!(prompt.handle_key(ctrl_s), Outcome::Typing);
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("pá55".into())
        );

        prompt.clear();
        assert!(prompt.line().ends_with(' '), "{}", prompt.line());
        assert_eq!(prompt.handle_key(key(KeyCode::Esc)), Outcome::Cancel);
    }

    #[test]
    fn saving_asks_twice_and_starts_over_on_a_mismatch() {
        let path = PathBuf::from("/tmp/notes.age");
        let mut prompt = PasswordPrompt::new(Purpose::Save(path.clone()));
        assert_eq!(prompt.path(), path.as_path());
        assert!(prompt.line().starts_with("New password for notes.age"));
        type_text(&mut prompt, "one");
        assert_eq!(prompt.handle_key(key(KeyCode::Enter)), Outcome::Typing);
        assert!(prompt.line().starts_with("Type the same password again"));
        type_text(&mut prompt, "two");
        assert_eq!(prompt.handle_key(key(KeyCode::Enter)), Outcome::Mismatch);
        assert!(prompt.line().starts_with("New password"), "from the start");

        type_text(&mut prompt, "same");
        prompt.handle_key(key(KeyCode::Enter));
        type_text(&mut prompt, "same");
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("same".into())
        );
        assert_eq!(prompt.purpose(), &Purpose::Save(path));
    }
}
