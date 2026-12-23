//! The status-bar prompt for a password: to open a file encrypted with
//! one, or to save a file with a new one (typed twice, so a typo can't
//! lock the file away). What is typed shows as `*`. A new password's
//! strength shows as it is typed, and a weak one asks before it is used.

use std::path::{Path, PathBuf};

use aued_core::strength::{self, Rating, Strength, Weakness};
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};

use crate::short_name;
use crate::tr::{self, t, tf};

/// What the password is for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Purpose {
    /// Opening this file.
    Open(PathBuf),
    /// Saving to this file with a new password.
    Save(PathBuf),
    /// Backing the key up to this file, with a new password.
    BackUpKey(PathBuf),
    /// Restoring the key from this backup.
    RestoreKey(PathBuf),
}

impl Purpose {
    /// Whether the password is a new one: typed twice, its strength shown.
    fn is_new(&self) -> bool {
        matches!(self, Self::Save(_) | Self::BackUpKey(_))
    }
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
    /// To save: a weak first entry, while asking whether to use it.
    weak: Option<String>,
    input: String,
    /// After a wrong password, still in `input`: the next character
    /// typed or pasted replaces it; Backspace or an arrow edits it.
    replace_next: bool,
}

impl PasswordPrompt {
    pub fn new(purpose: Purpose) -> Self {
        Self {
            purpose,
            first: None,
            weak: None,
            input: String::new(),
            replace_next: false,
        }
    }

    pub fn purpose(&self) -> &Purpose {
        &self.purpose
    }

    pub fn path(&self) -> &Path {
        match &self.purpose {
            Purpose::Open(path)
            | Purpose::Save(path)
            | Purpose::BackUpKey(path)
            | Purpose::RestoreKey(path) => path,
        }
    }

    pub fn handle_key(&mut self, key: KeyEvent) -> Outcome {
        if let Some(weak) = self.weak.take() {
            // Yes: on to typing it again; anything else, type another.
            return match key.code {
                KeyCode::Esc => Outcome::Cancel,
                KeyCode::Char(c) if tr::is_yes(c) => {
                    self.first = Some(weak);
                    Outcome::Typing
                }
                _ => Outcome::Typing,
            };
        }
        match key.code {
            KeyCode::Esc => Outcome::Cancel,
            KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => Outcome::Typing,
            KeyCode::Char(c) => {
                self.replace();
                self.input.push(c);
                Outcome::Typing
            }
            KeyCode::Backspace => {
                self.replace_next = false;
                self.input.pop();
                Outcome::Typing
            }
            KeyCode::Enter => self.enter(),
            _ => {
                // An arrow, Home or End: the kept password is edited.
                self.replace_next = false;
                Outcome::Typing
            }
        }
    }

    /// Pasted text, as if typed; line breaks are dropped.
    pub fn paste(&mut self, text: &str) {
        self.replace();
        self.input
            .extend(text.chars().filter(|c| !matches!(c, '\n' | '\r')));
    }

    /// After a wrong password: `tried` stays, so it can be fixed; the
    /// next character typed replaces it.
    pub fn retry(&mut self, tried: String) {
        self.input = tried;
        self.replace_next = true;
    }

    /// Typing starts over, after a wrong password.
    fn replace(&mut self) {
        if std::mem::take(&mut self.replace_next) {
            self.input.clear();
        }
    }

    fn enter(&mut self) -> Outcome {
        self.replace_next = false;
        if self.input.is_empty() {
            return Outcome::Empty;
        }
        let input = std::mem::take(&mut self.input);
        if !self.purpose.is_new() {
            return Outcome::Done(input);
        }
        match self.first.take() {
            None if strength::rate(&input).strength == Strength::Weak => {
                self.weak = Some(input);
                Outcome::Typing
            }
            None => {
                self.first = Some(input);
                Outcome::Typing
            }
            Some(first) if first == input => Outcome::Done(input),
            Some(_) => Outcome::Mismatch,
        }
    }

    /// The status-bar line: what is asked, and a `*` per character.
    pub fn line(&self) -> String {
        if let Some(weak) = &self.weak {
            let reason = strength_label(strength::rate(weak));
            return tf("password-weak-ask-console", &[("reason", &reason)]);
        }
        let file = short_name(self.path());
        let question = match (&self.purpose, &self.first) {
            (Purpose::Open(_) | Purpose::RestoreKey(_), _) => {
                tf("password-open", &[("file", &file)])
            }
            (Purpose::Save(_), None) => tf("password-new", &[("file", &file)]),
            (Purpose::BackUpKey(_), None) => tf("password-key-backup", &[("file", &file)]),
            (Purpose::Save(_) | Purpose::BackUpKey(_), Some(_)) => t("password-again"),
        };
        let stars = "*".repeat(self.input.chars().count());
        // A new password's strength, as it is typed.
        if self.purpose.is_new() && self.first.is_none() && !self.input.is_empty() {
            let label = strength_label(strength::rate(&self.input));
            return format!("{question} {stars}  ({label})");
        }
        format!("{question} {stars}")
    }
}

/// A password's strength in words, and why when weak.
fn strength_label(rating: Rating) -> String {
    t(match (rating.strength, rating.weakness) {
        (Strength::Strong, _) => "password-strong",
        (Strength::Fair, _) => "password-fair",
        (Strength::Weak, Some(Weakness::Common)) => "password-weak-common",
        (Strength::Weak, Some(Weakness::Predictable)) => "password-weak-predictable",
        (Strength::Weak, Some(Weakness::Simple)) => "password-weak-simple",
        (Strength::Weak, _) => "password-weak-short",
    })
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

        assert_eq!(prompt.handle_key(key(KeyCode::Esc)), Outcome::Cancel);
    }

    #[test]
    fn after_a_wrong_password_it_stays_to_fix_or_replace() {
        let mut prompt = PasswordPrompt::new(Purpose::Open("/tmp/notes.age".into()));
        // The first character typed replaces it.
        prompt.retry("wrong".into());
        assert!(prompt.line().ends_with(" *****"), "kept: {}", prompt.line());
        type_text(&mut prompt, "pw");
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("pw".into())
        );
        // Backspace fixes its end instead.
        prompt.retry("pwx".into());
        prompt.handle_key(key(KeyCode::Backspace));
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("pw".into())
        );
        // So does an arrow, then typing adds to it.
        prompt.retry("p".into());
        prompt.handle_key(key(KeyCode::Right));
        type_text(&mut prompt, "w");
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("pw".into())
        );
        // A paste replaces it, as typing does; Enter tries it again.
        prompt.retry("wrong".into());
        prompt.paste("pw");
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("pw".into())
        );
        prompt.retry("pw".into());
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("pw".into())
        );
    }

    #[test]
    fn a_key_backup_asks_a_new_password_and_a_restore_one_entry() {
        let mut backup = PasswordPrompt::new(Purpose::BackUpKey("/tmp/aued-key-backup.age".into()));
        let line = backup.line();
        assert!(
            line.starts_with("Password for the key backup aued-key-backup.age"),
            "{line}"
        );
        type_text(&mut backup, STRONG);
        assert!(
            backup.line().ends_with("  (Strong)"),
            "rated: {}",
            backup.line()
        );
        assert_eq!(backup.handle_key(key(KeyCode::Enter)), Outcome::Typing);
        assert!(backup.line().starts_with("Type the same password again"));
        type_text(&mut backup, STRONG);
        assert_eq!(
            backup.handle_key(key(KeyCode::Enter)),
            Outcome::Done(STRONG.into())
        );
        // A weak one asks before going on.
        let mut weak = PasswordPrompt::new(Purpose::BackUpKey("/tmp/k.age".into()));
        type_text(&mut weak, "zqx");
        assert_eq!(weak.handle_key(key(KeyCode::Enter)), Outcome::Typing);
        assert!(weak.line().ends_with("(y/n)"), "{}", weak.line());

        let mut restore = PasswordPrompt::new(Purpose::RestoreKey("/tmp/k.age".into()));
        assert!(restore.line().starts_with("Password for k.age"));
        type_text(&mut restore, "zqx");
        assert!(!restore.line().contains('('), "not rated");
        assert_eq!(
            restore.handle_key(key(KeyCode::Enter)),
            Outcome::Done("zqx".into())
        );
    }

    #[test]
    fn saving_asks_twice_and_starts_over_on_a_mismatch() {
        let path = PathBuf::from("/tmp/notes.age");
        let mut prompt = PasswordPrompt::new(Purpose::Save(path.clone()));
        assert_eq!(prompt.path(), path.as_path());
        assert!(prompt.line().starts_with("New password for notes.age"));
        type_text(&mut prompt, STRONG);
        assert!(prompt.line().ends_with("  (Strong)"), "{}", prompt.line());
        assert_eq!(prompt.handle_key(key(KeyCode::Enter)), Outcome::Typing);
        assert!(prompt.line().starts_with("Type the same password again"));
        type_text(&mut prompt, "two");
        assert!(!prompt.line().contains('('), "no strength the second time");
        assert_eq!(prompt.handle_key(key(KeyCode::Enter)), Outcome::Mismatch);
        assert!(prompt.line().starts_with("New password"), "from the start");

        type_text(&mut prompt, STRONG);
        prompt.handle_key(key(KeyCode::Enter));
        type_text(&mut prompt, STRONG);
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done(STRONG.into())
        );
        assert_eq!(prompt.purpose(), &Purpose::Save(path));
    }

    const STRONG: &str = "x7#Kq9!mPz2w";

    #[test]
    fn a_weak_new_password_asks_before_it_is_used() {
        let mut prompt = PasswordPrompt::new(Purpose::Save("/tmp/notes.age".into()));
        type_text(&mut prompt, "zqx");
        assert!(
            prompt
                .line()
                .ends_with("(Weak: too short (10 characters or more))"),
            "{}",
            prompt.line()
        );
        assert_eq!(prompt.handle_key(key(KeyCode::Enter)), Outcome::Typing);
        assert_eq!(
            prompt.line(),
            "Weak: too short (10 characters or more). It could be guessed: use it anyway? (y/n)"
        );
        // No: type another, from the start.
        assert_eq!(prompt.handle_key(key(KeyCode::Char('n'))), Outcome::Typing);
        assert!(
            prompt.line().starts_with("New password"),
            "{}",
            prompt.line()
        );
        assert!(prompt.line().ends_with(' '), "emptied: {}", prompt.line());

        // Yes: on to typing it again, and it is used.
        type_text(&mut prompt, "contraseña");
        prompt.handle_key(key(KeyCode::Enter));
        assert!(prompt.line().starts_with("Weak: one of the most used"));
        assert_eq!(prompt.handle_key(key(KeyCode::Char('y'))), Outcome::Typing);
        assert!(prompt.line().starts_with("Type the same password again"));
        type_text(&mut prompt, "contraseña");
        assert_eq!(
            prompt.handle_key(key(KeyCode::Enter)),
            Outcome::Done("contraseña".into())
        );

        // Esc at the question: no password.
        let mut prompt = PasswordPrompt::new(Purpose::Save("/tmp/notes.age".into()));
        type_text(&mut prompt, "1234");
        prompt.handle_key(key(KeyCode::Enter));
        assert_eq!(prompt.handle_key(key(KeyCode::Esc)), Outcome::Cancel);

        // Opening a file: never rated.
        let mut open = PasswordPrompt::new(Purpose::Open("/tmp/notes.age".into()));
        type_text(&mut open, "1234");
        assert!(!open.line().contains('('));
        assert_eq!(
            open.handle_key(key(KeyCode::Enter)),
            Outcome::Done("1234".into())
        );
    }
}
