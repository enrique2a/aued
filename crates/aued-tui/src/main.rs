use std::env;
use std::fmt;
use std::io;
use std::path::{Path, PathBuf};

mod background;
mod browser;
mod clipboard;
mod columns;
mod password;
mod tr;

use aued_core::crypt::{self, CryptError, Keys, Password, Restored};
use aued_core::encoding::Encoding;
use aued_core::files::{self, PathKind};
use aued_core::i18n::{self, Lang};
use aued_core::settings::{self, Settings};
use aued_core::Buffer;
use background::Background;
use browser::{Action, Browser, KeyUse, Mode};
use crossterm::event::{
    self, DisableBracketedPaste, EnableBracketedPaste, Event, KeyCode, KeyEventKind, KeyModifiers,
    MouseButton, MouseEvent, MouseEventKind,
};
use crossterm::execute;
use password::{Outcome, PasswordPrompt, Purpose};
use ratatui::layout::{Constraint, Layout};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::Paragraph;
use ratatui::DefaultTerminal;
use tr::{t, tf};
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

fn main() -> io::Result<()> {
    let mut read_only = false;
    let mut mouse = true;
    let mut file_arg: Option<String> = None;
    let mut lang_arg: Option<String> = None;
    let mut args = env::args();
    let program = args.next().unwrap_or_else(|| "aued".to_string());
    // The language: --lang, else the one saved from the help screen, else
    // the system's, else English. The first three are applied before
    // reading --lang, so errors about --lang itself are shown in them.
    let settings_path = settings::settings_path(|name| env::var(name).ok(), env::consts::OS);
    let saved_lang = settings_path
        .as_deref()
        .and_then(|path| Settings::load(path).get("lang").and_then(Lang::from_code));
    tr::set_lang(
        saved_lang
            .or_else(|| i18n::detect_system_lang(|name| env::var(name).ok()))
            .unwrap_or(Lang::En),
    );
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-r" | "--read-only" => read_only = true,
            "--no-mouse" => mouse = false,
            "--lang" => match args.next() {
                Some(code) => lang_arg = Some(code),
                None => {
                    eprintln!("{program}: {}", t("cli-missing-lang"));
                    std::process::exit(2);
                }
            },
            _ if arg.starts_with("--lang=") => lang_arg = Some(arg["--lang=".len()..].to_string()),
            _ => {
                if file_arg.is_none() {
                    file_arg = Some(arg);
                }
            }
        }
    }
    if let Some(code) = lang_arg {
        match Lang::from_code(&code) {
            Some(lang) => tr::set_lang(lang),
            None => {
                eprintln!("{program}: {}", tf("cli-unknown-lang", &[("lang", &code)]));
                std::process::exit(2);
            }
        }
    }
    // The key for encrypted (.age) files, next to the settings file.
    let mut keys = Keys::new(settings_path.as_deref().map(crypt::key_path));
    // A file encrypted with a password opens once it is typed in the
    // editor; until then the buffer is a new one, so nothing can be saved
    // over the encrypted file by mistake.
    let mut ask_password = None;
    let mut buffer = match file_arg {
        None => Buffer::new(),
        Some(file_arg) => match load_file(Path::new(&file_arg), &mut keys) {
            Ok(buffer) => buffer,
            Err(LoadError::NeedsPassword) => {
                ask_password = Some(PathBuf::from(file_arg));
                Buffer::new()
            }
            Err(LoadError::Failed(msg)) => {
                eprintln!("{program}: {msg}");
                std::process::exit(1);
            }
        },
    };

    let mut terminal = ratatui::try_init()?;
    execute!(io::stdout(), EnableBracketedPaste)?;
    if mouse {
        enable_mouse()?;
    }
    let look = line_look(
        settings_path.as_deref().map(Settings::load).as_ref(),
        |name| env::var(name).ok(),
        background::ask,
    );
    let result = run(
        &mut terminal,
        &mut buffer,
        &mut keys,
        read_only,
        settings_path.as_deref(),
        look,
        ask_password,
    );
    if mouse {
        let _ = disable_mouse();
    }
    let _ = execute!(io::stdout(), DisableBracketedPaste);
    // Whatever the terminal sent that wasn't read, such as mouse reports
    // still on their way, is dropped here rather than left to the shell.
    while event::poll(std::time::Duration::from_millis(50)).unwrap_or(false) {
        if event::read().is_err() {
            break;
        }
    }
    ratatui::try_restore()?;
    result
}

/// Turns on mouse reports for clicks, drags and the wheel (modes 1000 and
/// 1002, in SGR form, 1006), but not plain movement (1003), which would
/// send a report for every cell the pointer crosses.
fn enable_mouse() -> io::Result<()> {
    use std::io::Write;
    let mut out = io::stdout();
    out.write_all(MOUSE_ON.as_bytes())?;
    out.flush()
}

fn disable_mouse() -> io::Result<()> {
    use std::io::Write;
    let mut out = io::stdout();
    out.write_all(MOUSE_OFF.as_bytes())?;
    out.flush()
}

const MOUSE_ON: &str = "\x1b[?1000h\x1b[?1002h\x1b[?1006h";
const MOUSE_OFF: &str = "\x1b[?1006l\x1b[?1002l\x1b[?1000l";

/// The last part of `path` (its file or folder name), for status
/// messages: a full path would push the message off a narrow screen.
/// "Copied word: hola", shortened if the word is long.
fn copied_word_is(word: &str) -> String {
    let shown: String = if word.chars().count() > 40 {
        word.chars().take(40).chain(['…']).collect()
    } else {
        word.to_string()
    };
    tf("copied-word-is", &[("word", &shown)])
}

fn short_name(path: &Path) -> String {
    path.file_name().map_or_else(
        || path.display().to_string(),
        |n| n.to_string_lossy().into_owned(),
    )
}

/// A save that would lose `ch`, which the file's encoding can't hold
/// (such as Chinese in a Windows-1252 file): save as UTF-8 instead? To
/// `path`, or the buffer's own file if `None`.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Utf8Question {
    path: Option<PathBuf>,
    ch: char,
}

/// The question to ask before saving `buffer` plainly to `path` (its own
/// file if `None`), if it holds what its encoding can't. None when the
/// save encrypts it, as that is UTF-8 inside.
fn utf8_needed(buffer: &Buffer, path: Option<&Path>) -> Option<Utf8Question> {
    let target = path.or(buffer.path())?;
    if buffer.is_encrypted() || buffer.asks_how_to_encrypt(target, path.is_none()) {
        return None;
    }
    buffer.unencodable().map(|ch| Utf8Question {
        path: path.map(Path::to_path_buf),
        ch,
    })
}

/// The status line asking `question`.
fn utf8_question_line(question: &Utf8Question, buffer: &Buffer) -> String {
    tf(
        "save-utf8-question-console",
        &[
            ("char", &question.ch.to_string()),
            ("encoding", buffer.encoding().name()),
        ],
    )
}

/// Saves `buffer` to `path` and returns the status-bar message. A name
/// ending in `.age` saves it encrypted (see [`Buffer::save_as_with`]).
fn save_to(buffer: &mut Buffer, path: &Path, keys: &mut Keys) -> String {
    let file = short_name(path);
    match buffer.save_as_with(path, keys) {
        Ok(true) => {
            let key = keys.path().map(|p| p.display().to_string());
            tf(
                "key-created",
                &[("file", &file), ("path", &key.unwrap_or_default())],
            )
        }
        Ok(false) => tf("saved-as", &[("file", &file)]),
        Err(e) => tf("save-failed", &[("error", &error_text(&e, keys))]),
    }
}

/// Saves `buffer` to `path` encrypted to the key, even if it had a
/// password; the status-bar message.
fn save_with_key(buffer: &mut Buffer, path: &Path, keys: &mut Keys) -> String {
    let file = short_name(path);
    let note = plain_left(buffer, path);
    match buffer.save_as_with_key(path, keys) {
        Ok(true) => {
            let key = keys.path().map(|p| p.display().to_string());
            tf(
                "key-created",
                &[("file", &file), ("path", &key.unwrap_or_default())],
            )
        }
        Ok(false) => note.unwrap_or_else(|| tf("saved-as", &[("file", &file)])),
        Err(e) => tf("save-failed", &[("error", &error_text(&e, keys))]),
    }
}

/// Saves `buffer` to `path` encrypted with `password`; the status-bar
/// message.
fn save_with_password(buffer: &mut Buffer, path: &Path, password: &str, keys: &Keys) -> String {
    let note = plain_left(buffer, path);
    match buffer.save_as_with_password(path, password) {
        Ok(()) => note.unwrap_or_else(|| tf("saved-with-password", &[("file", &short_name(path))])),
        Err(e) => tf("save-failed", &[("error", &error_text(&e, keys))]),
    }
}

/// Before `buffer` is saved encrypted to `to`: if it came from a plain
/// file elsewhere, which stays on disk, the message saying so.
fn plain_left(buffer: &Buffer, to: &Path) -> Option<String> {
    let from = buffer.path()?;
    (from != to && !buffer.is_encrypted() && from.is_file()).then(|| {
        tf(
            "saved-encrypted-plain-left",
            &[("file", &short_name(to)), ("plain", &short_name(from))],
        )
    })
}

/// A question about the encryption key, on the status line.
#[derive(Debug, Clone, PartialEq, Eq)]
enum KeyQuestion {
    /// Alt+K: 1 = back up, 2 = restore, 3 = where is it.
    Choice,
    /// The key was just made (at `path`): back it up now? `message` is
    /// what the save said, shown if not.
    BackUpNow { message: String, path: String },
    /// Replace the key in use with the one in `from` (opened with
    /// `password`, if it needed one)?
    Replace {
        from: PathBuf,
        password: Option<String>,
    },
    /// A file is where the backup would go: replace it?
    OverwriteBackup(PathBuf),
}

/// The status line while `question` waits for an answer.
fn key_question_line(question: &KeyQuestion) -> String {
    match question {
        KeyQuestion::Choice => t("key-choice"),
        KeyQuestion::BackUpNow { path, .. } => tf("key-backup-now", &[("path", path)]),
        KeyQuestion::Replace { .. } => t("key-replace-question-console"),
        KeyQuestion::OverwriteBackup(path) => {
            tf("confirm-overwrite", &[("file", &short_name(path))])
        }
    }
}

/// After a save: if it just made the key (there was none before), the
/// question offering to back it up, with the save's `message`.
fn offer_backup(had_key: bool, keys: &mut Keys, message: &str) -> Option<KeyQuestion> {
    if had_key || !keys.exists() {
        return None;
    }
    Some(KeyQuestion::BackUpNow {
        message: message.to_string(),
        path: keys
            .path()
            .map(|p| p.display().to_string())
            .unwrap_or_default(),
    })
}

/// Alt+P's text to copy: the file's full path, or its folder's (`folder`);
/// None while it has no file.
fn path_to_copy(buffer: &Buffer, folder: bool) -> Option<String> {
    let path = buffer.path()?;
    let path = std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf());
    let path = if folder {
        path.parent()?.to_path_buf()
    } else {
        path
    };
    Some(path.display().to_string())
}

/// The name a key backup is offered under.
const KEY_BACKUP_NAME: &str = "aued-key-backup.age";

/// Alt+K 1: the save browser for a backup of the key, offering its usual
/// name; with no key yet, says so instead.
fn start_key_backup(buffer: &Buffer, keys: &mut Keys, browser: &mut Option<Browser>) -> String {
    if !keys.exists() {
        return t("key-none-yet");
    }
    let status = open_browser(Mode::Save, buffer, browser);
    if let Some(b) = browser.as_mut() {
        b.for_key(KeyUse::BackUp, Some(KEY_BACKUP_NAME));
    }
    status
}

/// Alt+K 2: the open browser, to pick a backup (or a key file).
fn start_key_restore(buffer: &Buffer, browser: &mut Option<Browser>) -> String {
    let status = open_browser(Mode::Open, buffer, browser);
    if let Some(b) = browser.as_mut() {
        b.for_key(KeyUse::Restore, None);
    }
    status
}

/// Writes a backup of the key to `to`, encrypted with `password`; the
/// status line after.
fn back_up_key(keys: &mut Keys, to: &Path, password: &str) -> String {
    match keys.back_up(to, &Password::new(password)) {
        Ok(()) => tf("key-backed-up", &[("file", &short_name(to))]),
        Err(e) if CryptError::of(&e) == Some(CryptError::NoKey) => t("key-none-yet"),
        Err(e) => tf("save-failed", &[("error", &error_text(&e, keys))]),
    }
}

/// What a try at restoring the key led to.
#[derive(Debug, PartialEq, Eq)]
enum RestoreStep {
    /// Over: the status line.
    Done(String),
    /// The backup needs its password.
    AskPassword,
    /// The password given was wrong.
    WrongPassword,
    /// A different key is in use: ask before replacing it.
    AskReplace,
}

/// Tries to restore the key from `from` (with `password`, if given; a
/// different key in use only if `replace`).
fn restore_key(keys: &mut Keys, from: &Path, password: Option<&str>, replace: bool) -> RestoreStep {
    let password = password.map(Password::new);
    match keys.restore(from, password.as_ref(), replace) {
        Ok(Restored::Installed) => RestoreStep::Done(t("key-restored")),
        Ok(Restored::Same) => RestoreStep::Done(t("key-same")),
        Ok(Restored::Replaced(old)) => {
            RestoreStep::Done(tf("key-replaced", &[("file", &short_name(&old))]))
        }
        Err(e) => match CryptError::of(&e) {
            Some(CryptError::NeedsPassword) => RestoreStep::AskPassword,
            Some(CryptError::WrongPassword) => RestoreStep::WrongPassword,
            Some(CryptError::BadKey) => {
                RestoreStep::Done(tf("key-not-a-key", &[("file", &short_name(from))]))
            }
            _ if e.kind() == io::ErrorKind::AlreadyExists => RestoreStep::AskReplace,
            _ => RestoreStep::Done(tf(
                "key-restore-failed",
                &[("error", &error_text(&e, keys))],
            )),
        },
    }
}

/// Alt+K 3: the status line saying where the key is (or will be made),
/// and the path, to copy; just a message where there is no place for one.
fn key_place(keys: &mut Keys) -> (String, Option<String>) {
    let Some(path) = keys.path().map(|p| p.display().to_string()) else {
        return (t("crypt-no-key-place"), None);
    };
    let message = if keys.exists() {
        tf("key-where-console", &[("path", &path)])
    } else {
        tf("key-where-none-console", &[("path", &path)])
    };
    (message, Some(path))
}

/// Alt+S, Save encrypted: the save browser in the file's folder, offering
/// its name with `.age`.
fn start_save_encrypted(buffer: &Buffer, browser: &mut Option<Browser>) -> String {
    let status = open_browser(Mode::Save, buffer, browser);
    if let Some(b) = browser.as_mut() {
        let name = buffer.path().and_then(Path::file_name).map(|n| {
            crypt::with_age_name(Path::new(n))
                .to_string_lossy()
                .into_owned()
        });
        b.encrypt(name.as_deref());
    }
    status
}

/// An error for the status bar: the encryption's reasons translated,
/// others as the system words them.
fn error_text(e: &io::Error, keys: &Keys) -> String {
    match CryptError::of(e) {
        Some(CryptError::NoKey) => match keys.path() {
            Some(path) => tf("crypt-no-key", &[("path", &path.display().to_string())]),
            None => t("crypt-no-key-place"),
        },
        Some(CryptError::WrongKey) => t("crypt-wrong-key"),
        Some(CryptError::NeedsPassword) => t("crypt-needs-password"),
        Some(CryptError::WrongPassword) => t("crypt-wrong-password"),
        Some(CryptError::BadKey) => match keys.path() {
            Some(path) => tf("crypt-bad-key", &[("path", &path.display().to_string())]),
            None => t("crypt-damaged"),
        },
        Some(CryptError::NotUtf8) => t("crypt-not-utf8"),
        Some(CryptError::Unsupported) => t("crypt-unsupported"),
        Some(_) => t("crypt-damaged"),
        None => e.to_string(),
    }
}

/// Why [`load_file`] gave no buffer.
#[derive(Debug, PartialEq, Eq)]
enum LoadError {
    /// The file is encrypted with a password: ask for it.
    NeedsPassword,
    /// A status message saying what went wrong.
    Failed(String),
}

impl fmt::Display for LoadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NeedsPassword => f.write_str(&t("crypt-needs-password")),
            Self::Failed(msg) => f.write_str(msg),
        }
    }
}

/// Loads `path` into a fresh buffer for the "Open" prompt and the command
/// line. A path that doesn't exist yet gives an empty buffer that will be
/// created there on the first save.
fn load_file(path: &Path, keys: &mut Keys) -> Result<Buffer, LoadError> {
    if path.is_dir() {
        let msg = tf("is-folder", &[("name", &short_name(path))]);
        return Err(LoadError::Failed(msg));
    }
    if !path.exists() {
        return Ok(Buffer::new_with_path(path));
    }
    Buffer::open_with(path, keys).map_err(|e| match CryptError::of(&e) {
        Some(CryptError::NeedsPassword) => LoadError::NeedsPassword,
        _ => LoadError::Failed(open_error(path, &e, keys)),
    })
}

/// The status message for a file that didn't open.
fn open_error(path: &Path, e: &io::Error, keys: &Keys) -> String {
    let file = short_name(path);
    match e.kind() {
        _ if CryptError::of(e).is_some() => tf(
            "open-failed",
            &[("file", &file), ("error", &error_text(e, keys))],
        ),
        io::ErrorKind::InvalidData => tf("open-not-text", &[("file", &file)]),
        _ => tf("open-failed", &[("file", &file), ("error", &e.to_string())]),
    }
}

/// Handles a mouse event over the text: click moves the cursor, drag
/// selects, double-click selects a word, the wheel scrolls the view.
fn handle_text_mouse(
    m: MouseEvent,
    buffer: &mut Buffer,
    view: &TextView,
    top: &mut Top,
    follow_cursor: &mut bool,
    drag_anchor: &mut Option<usize>,
    last_click: &mut Option<(std::time::Instant, u16, u16)>,
) {
    let area = view.area;
    let inside = m.row >= area.y && m.row < area.bottom();
    match m.kind {
        MouseEventKind::ScrollUp => {
            *top = rows_back(buffer, view.width, *top, WHEEL_LINES).0;
            *follow_cursor = false;
        }
        MouseEventKind::ScrollDown => {
            *top = rows_forward(buffer, view.width, *top, WHEEL_LINES);
            *follow_cursor = false;
        }
        MouseEventKind::Down(MouseButton::Left) if inside => {
            // The rows as they are now: the wheel may have moved them since
            // the last draw.
            let pos = build_view(buffer, area, *top).position_at(m.column, m.row);
            let now = std::time::Instant::now();
            let double = last_click.is_some_and(|(t, x, y)| {
                now.duration_since(t) <= DOUBLE_CLICK && x == m.column && y == m.row
            });
            *follow_cursor = true;
            if double {
                *last_click = None;
                *drag_anchor = None;
                if let Some((start, end)) = buffer.word_range_at(pos) {
                    buffer.set_mark(start);
                    buffer.set_cursor(end);
                }
                return;
            }
            *last_click = Some((now, m.column, m.row));
            buffer.clear_mark();
            buffer.clear_block();
            buffer.set_cursor(pos);
            *drag_anchor = Some(pos);
        }
        MouseEventKind::Drag(MouseButton::Left) => {
            let Some(anchor) = *drag_anchor else {
                return;
            };
            // Dragging past the top or bottom edge scrolls one line.
            let height = (area.height as usize).max(1);
            let y = if m.row < area.y {
                *top = rows_back(buffer, view.width, *top, 1).0;
                area.y
            } else if m.row >= area.bottom() {
                let down = rows_forward(buffer, view.width, *top, 1);
                *top = clamp_end(buffer, view.width, height, down);
                area.bottom().saturating_sub(1)
            } else {
                m.row
            };
            let pos = build_view(buffer, area, *top).position_at(m.column, y);
            *follow_cursor = true;
            buffer.set_mark(anchor);
            buffer.set_cursor(pos);
        }
        MouseEventKind::Up(MouseButton::Left) => {
            *drag_anchor = None;
            // A plain click leaves no empty selection behind.
            if buffer.mark() == Some(buffer.cursor()) {
                buffer.clear_mark();
            }
        }
        _ => {}
    }
}

/// Opens the file browser in the current file's folder, or in the folder
/// aued was started from. Returns the status message (empty on success).
fn open_browser(mode: Mode, buffer: &Buffer, browser: &mut Option<Browser>) -> String {
    let start = buffer
        .path()
        .and_then(Path::parent)
        .filter(|p| !p.as_os_str().is_empty())
        .map_or_else(|| PathBuf::from("."), Path::to_path_buf);
    match Browser::new(mode, &start).or_else(|_| Browser::new(mode, Path::new("."))) {
        Ok(b) => {
            *browser = Some(b);
            String::new()
        }
        Err(msg) => msg,
    }
}

/// Truncates `path` (keeping its end) to fit in `max_width` columns, so the
/// status bar's fixed hints never get pushed off-screen by a long path.
fn truncate_path(path: &str, max_width: usize) -> String {
    let max_width = max_width.max(1);
    if path.width() <= max_width {
        return path.to_string();
    }
    // Keep as many chars from the end as fit after the "…".
    let mut kept = Vec::new();
    let mut used = 0;
    for c in path.chars().rev() {
        let w = char_width(c);
        if used + w > max_width.saturating_sub(1) {
            break;
        }
        used += w;
        kept.push(c);
    }
    format!("…{}", kept.into_iter().rev().collect::<String>())
}

/// Wraps one line of prose to `width` screen columns, breaking after the
/// last space that fits. Text without spaces such as Chinese breaks between
/// its characters, filling the row, and a word too long for a row breaks by
/// width. The space at a break is dropped. Always returns at least one row.
#[cfg(test)]
fn word_wrap(line: &str, width: usize) -> Vec<String> {
    wrap_hanging(line, width, 0)
}

/// Like [`word_wrap`], but rows after the first are indented by `indent`
/// columns (a hanging indent), so wrapped text lines up under itself.
fn wrap_hanging(line: &str, width: usize, indent: usize) -> Vec<String> {
    if width == 0 || line.width() <= width {
        return vec![line.to_string()];
    }
    let indent = if width > indent { indent } else { 0 };
    let is_wide = |c: char| char_width(c) == 2;
    let row_width = |row: &[char]| row.iter().map(|&ch| char_width(ch)).sum::<usize>();
    let mut rows: Vec<String> = Vec::new();
    let mut row: Vec<char> = Vec::new();
    let finish = |rows: &mut Vec<String>, row: Vec<char>| {
        let text: String = row.into_iter().collect();
        let text = text.trim_end();
        rows.push(if rows.is_empty() {
            text.to_string()
        } else {
            format!("{}{text}", " ".repeat(indent))
        });
    };
    for c in line.chars() {
        let w = char_width(c);
        let limit = if rows.is_empty() {
            width
        } else {
            width - indent
        };
        let used = row_width(&row);
        if c == ' ' && used + w > limit {
            // A space that doesn't fit ends the row and is dropped.
            finish(&mut rows, std::mem::take(&mut row));
            continue;
        }
        if used + w > limit && !row.is_empty() {
            let last_is_wide = row.last().is_some_and(|&ch| is_wide(ch));
            match row.iter().rposition(|&ch| ch == ' ') {
                // Between Chinese characters any point is a break, and the
                // current one fills the row best.
                // Closing punctuation such as 。 never starts a row: the
                // character before it moves down too.
                _ if (is_wide(c) || last_is_wide) && no_row_start(c) && row.len() > 1 => {
                    let rest = row.split_off(row.len() - 1);
                    finish(&mut rows, std::mem::replace(&mut row, rest));
                }
                _ if is_wide(c) || last_is_wide => finish(&mut rows, std::mem::take(&mut row)),
                // Break after the last space, unless it's the row's first
                // char (that would leave an empty row).
                Some(space) if space > 0 => {
                    let rest = row.split_off(space + 1);
                    finish(&mut rows, std::mem::replace(&mut row, rest));
                }
                _ => finish(&mut rows, std::mem::take(&mut row)),
            }
            // A carried-over word can still be too long for the new row.
            let limit = width - indent;
            while row_width(&row) + w > limit && !row.is_empty() {
                let mut taken = 0;
                let split = row
                    .iter()
                    .position(|&ch| {
                        taken += char_width(ch);
                        taken > limit
                    })
                    .unwrap_or(row.len());
                let rest = row.split_off(split.max(1));
                finish(&mut rows, std::mem::replace(&mut row, rest));
            }
        }
        if c == ' ' && row.is_empty() && !rows.is_empty() {
            continue; // no leading space on a wrapped row
        }
        row.push(c);
    }
    if !row.is_empty() || rows.is_empty() {
        finish(&mut rows, row);
    }
    rows
}

/// Chinese punctuation that must not start a row.
fn no_row_start(c: char) -> bool {
    "。，、：；！？）」』》】…".contains(c)
}

/// The column where help descriptions start, after the key names.
const HELP_KEY_COLUMN: usize = 16;

/// The help text as screen rows for `width` columns. The text is written
/// with hand-wrapped entries ("Ctrl+S" + description at column 16, more
/// description on indented lines); each entry is joined back into one line
/// and re-wrapped to the screen, with wrapped rows indented to the
/// description column when the screen is wide enough for that.
fn help_rows(text: &str, width: usize) -> Vec<String> {
    let mut entries: Vec<String> = Vec::new();
    for line in text.lines() {
        let continues = line.starts_with(' ')
            && !line.trim().is_empty()
            && entries.last().is_some_and(|e| !e.trim().is_empty());
        match entries.last_mut() {
            Some(entry) if continues => {
                let next = line.trim();
                // Chinese runs on without a space; other text gets one.
                let joins_cjk = entry.chars().last().is_some_and(|c| char_width(c) == 2)
                    && next.chars().next().is_some_and(|c| char_width(c) == 2);
                if !joins_cjk {
                    entry.push(' ');
                }
                entry.push_str(next);
            }
            _ => entries.push(line.to_string()),
        }
    }
    // Below this many columns for the description, indenting wastes room.
    let indent = if width >= HELP_KEY_COLUMN + 20 {
        HELP_KEY_COLUMN
    } else {
        0
    };
    entries
        .iter()
        .flat_map(|entry| {
            let hanging = if starts_description_at(entry, HELP_KEY_COLUMN) {
                indent
            } else {
                0
            };
            wrap_hanging(entry, width, hanging)
        })
        .collect()
}

/// Whether `line` has a key name followed by text starting exactly at
/// screen column `col` (after at least one space).
fn starts_description_at(line: &str, col: usize) -> bool {
    if line.starts_with(' ') {
        return false;
    }
    let mut x = 0;
    let mut prev = None;
    for c in line.chars() {
        if x == col {
            return c != ' ' && prev == Some(' ');
        }
        if x > col {
            return false;
        }
        x += char_width(c);
        prev = Some(c);
    }
    false
}

/// The furthest the help can scroll: until its last row is at the bottom.
fn max_help_scroll(total_rows: usize, visible_rows: usize) -> usize {
    total_rows.saturating_sub(visible_rows)
}

/// Screen columns `c` takes: 2 for Chinese and most emoji, 0 for combining
/// marks, 1 otherwise (control chars, which have no width, count as 0).
fn char_width(c: char) -> usize {
    c.width().unwrap_or(0)
}

/// Splits `text` into rows that each fit in `width` screen columns (a hard
/// wrap, with no inserted spaces — see CLAUDE.md on Chinese line wrap). A
/// double-width char that doesn't fit at the end of a row starts the next
/// one. Always returns at least one row, even for empty text.
fn wrap_by_width(text: &str, width: usize) -> Vec<String> {
    if width == 0 || text.is_empty() {
        return vec![text.to_string()];
    }
    let mut rows = Vec::new();
    let mut row = String::new();
    let mut used = 0;
    for c in text.chars() {
        let w = char_width(c);
        if used + w > width && !row.is_empty() {
            rows.push(std::mem::take(&mut row));
            used = 0;
        }
        row.push(c);
        used += w;
    }
    rows.push(row);
    rows
}

/// One visual (post-wrap) row: its line-number label (only on a line's
/// first row), its text, the absolute char offset `text` starts at, and
/// the line it belongs to.
struct VisualRow {
    label: Option<usize>,
    text: String,
    abs_start: usize,
    line: usize,
}

/// Where the view starts: a line, and a row of it when it wraps. Unlike a
/// count of rows from the top of the document, it needs no wrapping of
/// the lines above it.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct Top {
    line: usize,
    row: usize,
}

/// The rows of line `line`, wrapped to `width` columns.
fn line_rows(buffer: &Buffer, line: usize, width: usize) -> Vec<VisualRow> {
    let text = buffer.line_text(line);
    let mut abs_start = buffer.line_start_char(line);
    wrap_by_width(&text, width)
        .into_iter()
        .enumerate()
        .map(|(i, chunk)| {
            let row = VisualRow {
                label: (i == 0).then_some(line + 1),
                abs_start,
                line,
                text: chunk,
            };
            abs_start += row.text.chars().count();
            row
        })
        .collect()
}

fn row_count(buffer: &Buffer, line: usize, width: usize) -> usize {
    wrap_by_width(&buffer.line_text(line), width).len()
}

/// `top` moved up `n` rows, or as far as the first; and how far it went.
fn rows_back(buffer: &Buffer, width: usize, top: Top, n: usize) -> (Top, usize) {
    let mut at = top;
    let mut moved = 0;
    while moved < n {
        if at.row > 0 {
            let step = at.row.min(n - moved);
            at.row -= step;
            moved += step;
        } else if at.line > 0 {
            at.line -= 1;
            at.row = row_count(buffer, at.line, width) - 1;
            moved += 1;
        } else {
            break;
        }
    }
    (at, moved)
}

/// `top` moved down `n` rows, or as far as the document's last row.
fn rows_forward(buffer: &Buffer, width: usize, top: Top, n: usize) -> Top {
    let last_line = buffer.len_lines() - 1;
    let mut at = top;
    let mut left = n;
    while left > 0 {
        let count = row_count(buffer, at.line, width);
        let here = count - 1 - at.row.min(count - 1);
        if left <= here {
            at.row += left;
            break;
        }
        if at.line == last_line {
            at.row = count - 1;
            break;
        }
        left -= here + 1;
        at = Top {
            line: at.line + 1,
            row: 0,
        };
    }
    at
}

/// The row the cursor is on. At a wrap point that's the next row, where
/// the cursor is drawn.
fn cursor_top(buffer: &Buffer, width: usize) -> Top {
    let cursor = buffer.cursor();
    let (line, _) = buffer.cursor_line_col();
    let rows = line_rows(buffer, line, width);
    let row = rows
        .iter()
        .rposition(|r| r.abs_start <= cursor)
        .unwrap_or(0);
    Top { line, row }
}

/// `top` moved just enough for the cursor to be on a screen `height`
/// rows high.
fn follow(buffer: &Buffer, width: usize, height: usize, top: Top) -> Top {
    let cursor = cursor_top(buffer, width);
    if cursor < top {
        return cursor;
    }
    // Rows from the top to the cursor, counted up to a screen.
    let mut distance = 0;
    let mut at = top;
    while at.line < cursor.line && distance < height {
        let count = row_count(buffer, at.line, width);
        distance += count - at.row.min(count - 1);
        at = Top {
            line: at.line + 1,
            row: 0,
        };
    }
    distance += cursor.row - at.row.min(cursor.row);
    if distance < height {
        top
    } else {
        rows_back(buffer, width, cursor, height - 1).0
    }
}

/// `top`, or one higher so the last row ends the screen rather than
/// leaving empty rows under it, as far as the document allows.
fn clamp_end(buffer: &Buffer, width: usize, height: usize, top: Top) -> Top {
    let last_line = buffer.len_lines() - 1;
    let last = Top {
        line: last_line,
        row: row_count(buffer, last_line, width) - 1,
    };
    let end = rows_back(buffer, width, last, height - 1).0;
    top.min(end)
}

/// The line numbers' width, and the columns left for text.
fn text_geometry(buffer: &Buffer, area: ratatui::layout::Rect) -> (usize, usize) {
    let gutter_width = buffer.len_lines().to_string().len().max(1);
    let width = (area.width as usize)
        .saturating_sub(gutter_width + 1)
        .max(1);
    (gutter_width, width)
}

/// The rows around a screen starting at `top`: one screen above it and
/// two below, enough for ↑/↓, PgUp/PgDn and clicks, so only these lines
/// are wrapped, however long the document.
fn build_view(buffer: &Buffer, area: ratatui::layout::Rect, top: Top) -> TextView {
    let (gutter_width, width) = text_geometry(buffer, area);
    let height = (area.height as usize).max(1);
    let (start, above) = rows_back(buffer, width, top, height);
    let wanted = above + 3 * height;
    let mut visual: Vec<VisualRow> = Vec::with_capacity(wanted);
    let mut line = start.line;
    let mut skip = start.row;
    let lines = buffer.len_lines();
    while visual.len() < wanted && line < lines {
        visual.extend(line_rows(buffer, line, width).into_iter().skip(skip));
        skip = 0;
        line += 1;
    }
    let at_end = line >= lines && visual.len() <= wanted;
    visual.truncate(wanted);
    let rows = visual
        .iter()
        .enumerate()
        .map(|(i, r)| RowSpan {
            start: r.abs_start,
            widths: r.text.chars().map(char_width).collect(),
            last_of_line: visual.get(i + 1).is_none_or(|n| n.label.is_some()),
        })
        .collect();
    TextView {
        area,
        gutter_width,
        width,
        rows,
        visual,
        top_index: above,
        at_end,
    }
}

/// How the cursor's line stands out, as the graphical app's does: its
/// number bold and the others dim, and its rows on a soft gray when the
/// terminal has the colors for it.
#[derive(Debug, Clone, Copy, PartialEq)]
struct LineLook {
    on: bool,
    band: Option<Color>,
}

/// The cursor line's look, from the settings shared with the app
/// (`line_highlight = off` turns it off; `console_background = light` or
/// `dark` says what the terminal is) and from the terminal. A band needs
/// 256 colors (`TERM` with `256color`, `COLORTERM` truecolor, or Windows
/// Terminal). Its color is a shade of the background the terminal tells
/// when `ask`ed; one that doesn't tell gets the light or dark gray that
/// `COLORFGBG` says, else none, as a wrong guess can hide the text. Where
/// the terminal isn't asked (Windows), dark is assumed.
fn line_look(
    settings: Option<&Settings>,
    var: impl Fn(&str) -> Option<String>,
    ask: impl FnOnce() -> Background,
) -> LineLook {
    let get = |key: &str| settings.and_then(|s| s.get(key));
    if get("line_highlight") == Some("off") {
        return LineLook {
            on: false,
            band: None,
        };
    }
    let term = var("TERM").unwrap_or_default();
    let colorterm = var("COLORTERM").unwrap_or_default();
    let true_color = matches!(colorterm.as_str(), "truecolor" | "24bit");
    let colors = term.contains("256color")
        || term.contains("direct")
        || true_color
        || var("WT_SESSION").is_some();
    let gray = |light: bool| Color::Indexed(if light { 254 } else { 236 });
    let band = if !colors {
        None
    } else {
        match get("console_background") {
            Some("light") => Some(gray(true)),
            Some("dark") => Some(gray(false)),
            _ => {
                let fgbg = var("COLORFGBG")
                    .and_then(|v| v.rsplit(';').next().map(str::to_string))
                    .map(|bg| bg == "7" || bg == "15");
                match ask() {
                    Background::Color(r, g, b) => Some(background::band((r, g, b), true_color)),
                    Background::NoAnswer => fgbg.map(gray),
                    Background::NotAsked => Some(gray(fgbg.unwrap_or(false))),
                }
            }
        }
    };
    LineLook { on: true, band }
}

/// Renders one visual row as gutter + content, splitting the content into
/// styled spans according to `highlight`, which maps an absolute char
/// position to the style it should render with (`None` for no style).
/// `current` says the row is on the cursor's line, which `look` makes
/// stand out, its band reaching `width` columns of content.
fn render_row(
    row: &VisualRow,
    gutter_width: usize,
    highlight: &dyn Fn(usize) -> Option<Style>,
    look: LineLook,
    current: bool,
    width: usize,
) -> Line<'static> {
    let number = match row.label {
        Some(n) => format!("{n:>gutter_width$}"),
        None => " ".repeat(gutter_width),
    };
    let number_style = match (look.on, current) {
        (false, _) => Style::new(),
        (true, true) => Style::new().add_modifier(Modifier::BOLD),
        (true, false) => Style::new().add_modifier(Modifier::DIM),
    };
    let band = look.band.filter(|_| look.on && current);
    let mut spans = vec![Span::styled(number, number_style), Span::raw(" ")];

    let mut run = String::new();
    let mut run_style: Option<Style> = None;
    let mut started = false;
    for (i, ch) in row.text.chars().enumerate() {
        let style = highlight(row.abs_start + i);
        if started && style != run_style {
            spans.push(make_span(std::mem::take(&mut run), run_style));
        }
        run_style = style;
        started = true;
        run.push(ch);
    }
    if !run.is_empty() {
        spans.push(make_span(run, run_style));
    }
    if let Some(bg) = band {
        // The gray under the text, and on to the edge.
        for span in spans.iter_mut().skip(2) {
            span.style = span.style.bg(bg);
        }
        let used: usize = row.text.chars().map(char_width).sum();
        if used < width {
            spans.push(Span::styled(" ".repeat(width - used), Style::new().bg(bg)));
        }
    }
    Line::from(spans)
}

fn make_span(text: String, style: Option<Style>) -> Span<'static> {
    match style {
        Some(style) => Span::styled(text, style),
        None => Span::raw(text),
    }
}

/// An active find or find-and-replace session.
struct SearchState {
    query: String,
    replacement: String,
    is_replace: bool,
    editing_replacement: bool,
    matches: Vec<(usize, usize)>,
    current: usize,
}

impl SearchState {
    fn new(is_replace: bool) -> Self {
        Self {
            query: String::new(),
            replacement: String::new(),
            is_replace,
            editing_replacement: false,
            matches: Vec::new(),
            current: 0,
        }
    }

    fn recompute(&mut self, buffer: &Buffer) {
        self.matches = buffer.find_all(&self.query);
        if self.current >= self.matches.len() {
            self.current = 0;
        }
    }
}

/// Where one visual row's text sits in the document, kept from the last
/// draw so mouse positions can be mapped back to text positions.
#[derive(Debug, Clone, PartialEq)]
struct RowSpan {
    start: usize,
    /// Screen width of each char in the row, in order.
    widths: Vec<usize>,
    /// Whether this is the last (or only) row of its line, so a click past
    /// its text lands at the end of the line rather than on the next row.
    last_of_line: bool,
}

/// The text area as last drawn.
#[derive(Default)]
struct TextView {
    area: ratatui::layout::Rect,
    gutter_width: usize,
    /// Columns for text.
    width: usize,
    /// The rows around the screen ([`build_view`]), as spans and as text.
    rows: Vec<RowSpan>,
    visual: Vec<VisualRow>,
    /// Which of them is at the top of the screen.
    top_index: usize,
    /// Whether the rows reach the end of the document.
    at_end: bool,
}
impl TextView {
    /// The document position under screen cell (`x`, `y`). Cells on the
    /// line-number gutter map to the row's start, cells past a row's text
    /// to its end, and cells below the last row to the end of the
    /// document.
    fn position_at(&self, x: u16, y: u16) -> usize {
        let row = self.top_index + y.saturating_sub(self.area.y) as usize;
        let Some(span) = self.rows.get(row) else {
            return self.rows.last().map_or(0, |r| r.start + r.widths.len());
        };
        let col = (x.saturating_sub(self.area.x) as usize).saturating_sub(self.gutter_width + 1);
        span.position_at_col(col)
    }

    /// The row showing `pos`, if it is among these rows. At a wrap point
    /// that's the next row, matching where the cursor is drawn.
    fn row_of(&self, pos: usize) -> Option<usize> {
        let first = self.rows.first()?;
        let last = self.rows.last()?;
        if pos < first.start || (!self.at_end && pos > last.start + last.widths.len()) {
            return None;
        }
        self.rows.iter().rposition(|r| r.start <= pos)
    }

    /// Moves `pos` by `delta` visual rows (negative is up), keeping the
    /// screen column `goal` (the cursor's own column when `None`). Returns
    /// the new position and the column to remember, or `None` when there
    /// is no row in that direction.
    fn vertical(&self, pos: usize, goal: Option<usize>, delta: isize) -> Option<(usize, usize)> {
        let row = self.row_of(pos)?;
        let span = self.rows.get(row)?;
        let goal = goal.unwrap_or_else(|| span.col_of(pos));
        let last = self.rows.len() - 1;
        let target = row.saturating_add_signed(delta).min(last);
        if target == row {
            return None;
        }
        Some((self.rows[target].position_at_col(goal), goal))
    }
}
impl RowSpan {
    /// The position for screen column `col` of this row: the char whose
    /// cells cover it (either half of a double-width char lands on it), or
    /// past the text the end of the row. On a wrapped row that's before its
    /// last char, since one more would be the start of the next row.
    fn position_at_col(&self, col: usize) -> usize {
        let mut left = 0;
        for (i, w) in self.widths.iter().enumerate() {
            if col < left + w {
                return self.start + i;
            }
            left += w;
        }
        let len = self.widths.len();
        self.start
            + if self.last_of_line {
                len
            } else {
                len.saturating_sub(1)
            }
    }

    /// The screen column of `pos` within this row.
    fn col_of(&self, pos: usize) -> usize {
        self.widths
            .iter()
            .take(pos.saturating_sub(self.start))
            .sum()
    }
}

/// How long two clicks on the same cell may be apart to count as a
/// double-click.
const DOUBLE_CLICK: std::time::Duration = std::time::Duration::from_millis(400);

/// Lines scrolled per mouse-wheel step.
const WHEEL_LINES: usize = 3;

/// Switches to the next language and saves it as the user's choice.
/// Returns a status message if it couldn't be saved.
fn switch_language(settings_path: Option<&Path>) -> Option<String> {
    let lang = tr::lang().next();
    tr::set_lang(lang);
    let error = match settings_path {
        None => t("settings-no-folder"),
        Some(path) => match Settings::update(path, "lang", lang.code()) {
            Ok(()) => return None,
            Err(e) => e.to_string(),
        },
    };
    Some(tf("language-save-failed", &[("error", &error)]))
}

/// A whole-line edit from the keyboard.
#[derive(Clone, Copy)]
enum LineEdit {
    /// Ctrl+D: the cursor's line, or the selected lines, copied below.
    Duplicate,
    /// Ctrl+E: the cursor's line, or the selected lines, taken out.
    Delete,
}

/// Ctrl+D or Ctrl+E on `buffer`: the status line after it (the
/// read-only hint, instead of the edit, while locked).
/// Backspace or Delete: the selection goes, as one undo step; without
/// one, the character before or after the cursor.
fn delete_key(buffer: &mut Buffer, forward: bool) {
    if buffer.replace_selection("") {
        return;
    }
    if forward {
        buffer.delete_forward(1);
    } else {
        buffer.delete_backward(1);
    }
}

/// Ctrl+X: takes the text from the mark to the cursor out, as one undo
/// step, for the clipboard. Else the hint to show, changing nothing.
fn cut_key(buffer: &mut Buffer, read_only: bool) -> Result<String, String> {
    if read_only {
        return Err(t("read-only-hint"));
    }
    buffer.cut().ok_or_else(|| t("nothing-marked"))
}

/// With Shift (Ctrl+Shift+Home / End), the move that follows selects
/// from the cursor: the mark goes where it is, unless one is set.
fn select_from_cursor(buffer: &mut Buffer, modifiers: KeyModifiers) {
    if modifiers.contains(KeyModifiers::SHIFT) && buffer.mark().is_none() {
        buffer.set_mark(buffer.cursor());
    }
}

fn line_edit(buffer: &mut Buffer, read_only: bool, edit: LineEdit) -> String {
    if read_only {
        return t("read-only-hint");
    }
    match edit {
        LineEdit::Duplicate => buffer.duplicate_lines(),
        LineEdit::Delete => {
            buffer.delete_lines();
        }
    }
    String::new()
}

/// What waits on unsaved changes: quitting (Ctrl+Q) or opening another
/// file (Ctrl+O).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Unsaved {
    Quit,
    Open,
}

/// An answer to "unsaved changes: save, discard or cancel?".
#[derive(Debug, PartialEq, Eq)]
enum Answer {
    Save,
    Discard,
    Cancel,
}

/// S or Y saves (in every language), D discards; Esc and any other key
/// cancel, so a slip never loses work.
fn unsaved_answer(code: KeyCode) -> Answer {
    match code {
        KeyCode::Char('s' | 'S' | 'y' | 'Y') => Answer::Save,
        KeyCode::Char('d' | 'D') => Answer::Discard,
        _ => Answer::Cancel,
    }
}

/// After a save the question started: `None` while it is still going on
/// (`busy`: the browser or an encryption question is open), then whether
/// the quit or open goes on, which it does only once nothing is unsaved.
fn resume_after_save(busy: bool, dirty: bool) -> Option<bool> {
    (!busy).then_some(!dirty)
}

/// Ctrl+S: saves a file that has a name, and gives the status line; an
/// untitled one opens the browser to pick a place and a name, and a new
/// `.age` file asks first how to encrypt it.
fn start_save(
    buffer: &mut Buffer,
    keys: &Keys,
    browser: &mut Option<Browser>,
    encrypt_choice: &mut Option<PathBuf>,
) -> String {
    let Some(path) = buffer.path().map(Path::to_path_buf) else {
        return open_browser(Mode::Save, buffer, browser);
    };
    if buffer.asks_how_to_encrypt(&path, true) {
        *encrypt_choice = Some(path);
        return String::new();
    }
    match buffer.save() {
        Ok(()) => t("saved"),
        Err(e) => tf("save-failed", &[("error", &error_text(&e, keys))]),
    }
}

fn run(
    terminal: &mut DefaultTerminal,
    buffer: &mut Buffer,
    keys: &mut Keys,
    mut read_only: bool,
    settings_path: Option<&Path>,
    look: LineLook,
    ask_password: Option<PathBuf>,
) -> io::Result<()> {
    let mut status = String::new();
    // The password being typed, and the file waiting for "key or
    // password?" before it is saved.
    let mut password = ask_password.map(|path| PasswordPrompt::new(Purpose::Open(path)));
    let mut encrypt_choice: Option<PathBuf> = None;
    // Save encrypted, between its browser and its questions.
    let mut encrypting = false;
    // A quit or an open waiting on "save, discard or cancel?", and then
    // on the save it started (through the browser or the encryption
    // questions when it needs them).
    let mut confirm_unsaved: Option<Unsaved> = None;
    let mut after_save: Option<Unsaved> = None;
    let mut goto_input: Option<String> = None;
    let mut confirm_overwrite: Option<PathBuf> = None;
    let mut utf8_question: Option<Utf8Question> = None;
    let mut key_question: Option<KeyQuestion> = None;
    // Alt+P asked which path to copy.
    let mut path_choice = false;
    let mut browser: Option<Browser> = None;
    let mut help_visible = false;
    // Help scroll position, and its visible rows from the last draw.
    let mut help_scroll: usize = 0;
    let mut help_page: usize = 1;
    let mut clipboard = String::new();
    let mut search: Option<SearchState> = None;
    let mut top = Top::default();
    // False after the wheel scrolls the view away from the cursor; any key
    // brings the view back to it.
    let mut follow_cursor = true;
    let mut view = TextView::default();
    let mut drag_anchor: Option<usize> = None;
    let mut last_click: Option<(std::time::Instant, u16, u16)> = None;
    // The screen column ↑/↓/PgUp/PgDn keep while moved through shorter
    // rows; any other action forgets it.
    let mut goal_col: Option<usize> = None;

    // Whether the last event was the mouse's, which leaves the text as it
    // was: while more wait, they are taken before drawing again, so a
    // slow screen doesn't fall behind a wheel or a drag.
    let mut mouse_only = false;
    loop {
        // A save started from the question is over: once saved, the quit
        // or open goes on; not saved (cancelled or failed), it is dropped.
        if let Some(next) = after_save {
            let busy = browser.is_some()
                || key_question.is_some()
                || encrypt_choice.is_some()
                || password.is_some()
                || confirm_overwrite.is_some()
                || utf8_question.is_some();
            match resume_after_save(busy, buffer.is_dirty()) {
                None => {}
                Some(false) => after_save = None,
                Some(true) => {
                    after_save = None;
                    match next {
                        Unsaved::Quit => return Ok(()),
                        Unsaved::Open => status = open_browser(Mode::Open, buffer, &mut browser),
                    }
                }
            }
        }
        let skip_draw = mouse_only && event::poll(std::time::Duration::ZERO)?;
        if !skip_draw {
            terminal.draw(|frame| {
                let area = frame.area();
                let chunks =
                    Layout::vertical([Constraint::Min(1), Constraint::Length(1)]).split(area);
                let text_area = chunks[0];
                let status_area = chunks[1];

                if help_visible {
                    // The language line stays on top; the text below scrolls.
                    let language = tf("help-language", &[("name", tr::lang().native_name())]);
                    let width = text_area.width as usize;
                    let rows = help_rows(&t("help-text"), width);
                    let header = wrap_hanging(&language, width, 0);
                    let visible = (text_area.height as usize)
                        .saturating_sub(header.len() + 1)
                        .max(1);
                    help_page = visible;
                    help_scroll = help_scroll.min(max_help_scroll(rows.len(), visible));
                    let bold = Style::new().add_modifier(Modifier::BOLD);
                    let mut lines: Vec<Line> =
                        header.into_iter().map(|r| Line::styled(r, bold)).collect();
                    lines.push(Line::raw(""));
                    lines.extend(
                        rows.iter()
                            .skip(help_scroll)
                            .take(visible)
                            .map(|r| Line::raw(r.clone())),
                    );
                    frame.render_widget(Paragraph::new(lines), text_area);
                    let hint = if !status.is_empty() {
                        status.clone()
                    } else if rows.len() > visible {
                        // Position first, so a narrow screen doesn't cut it off.
                        let last = (help_scroll + visible).min(rows.len());
                        format!(
                            "{}–{last}/{}  {}",
                            help_scroll + 1,
                            rows.len(),
                            t("help-close-hint")
                        )
                    } else {
                        t("help-close-hint")
                    };
                    frame.render_widget(Paragraph::new(hint), status_area);
                    return;
                }

                if let Some(b) = browser.as_mut() {
                    let cursor = b.render(frame, text_area);
                    let hint = if status.is_empty() {
                        b.hint()
                    } else {
                        status.clone()
                    };
                    frame.render_widget(Paragraph::new(hint), status_area);
                    frame.set_cursor_position(cursor);
                    return;
                }

                let height = (text_area.height as usize).max(1);
                let (gutter_width, content_width) = text_geometry(buffer, text_area);
                if follow_cursor {
                    top = follow(buffer, content_width, height, top);
                }
                // The wheel may have asked for more than there is: stop when
                // the last row reaches the bottom of the screen.
                top = clamp_end(buffer, content_width, height, top);
                view = build_view(buffer, text_area, top);

                let selection = buffer.selection_range();
                let block = buffer.block_ranges();
                let highlight = |abs: usize| -> Option<Style> {
                    if let Some(s) = &search {
                        if !s.matches.is_empty() {
                            let (cs, ce) = s.matches[s.current];
                            if abs >= cs && abs < ce {
                                return Some(Style::new().add_modifier(Modifier::REVERSED));
                            }
                            // The first match ending after `abs`; they are in order.
                            let i = s.matches.partition_point(|&(_, me)| me <= abs);
                            if s.matches.get(i).is_some_and(|&(ms, _)| ms <= abs) {
                                return Some(Style::new().add_modifier(Modifier::UNDERLINED));
                            }
                        }
                        None
                    } else if !block.is_empty() {
                        // Its piece of each line; with no width, the cell
                        // where typing goes.
                        let i = block.partition_point(|&(_, end)| end < abs);
                        block
                            .get(i)
                            .is_some_and(|&(start, end)| {
                                (abs >= start && abs < end) || (start == end && abs == start)
                            })
                            .then(|| Style::new().add_modifier(Modifier::REVERSED))
                    } else {
                        let (sel_start, sel_end) = selection?;
                        (abs >= sel_start && abs < sel_end)
                            .then(|| Style::new().add_modifier(Modifier::REVERSED))
                    }
                };
                let (cursor_line, _) = buffer.cursor_line_col();
                let lines: Vec<Line> = view
                    .visual
                    .iter()
                    .skip(view.top_index)
                    .take(height)
                    .map(|row| {
                        render_row(
                            row,
                            gutter_width,
                            &highlight,
                            look,
                            row.line == cursor_line,
                            content_width,
                        )
                    })
                    .collect();
                frame.render_widget(Paragraph::new(lines), text_area);

                let dirty_marker = if buffer.is_dirty() { "*" } else { "" };
                let mut readonly_tag = if read_only {
                    format!(" {}", t("status-read-only-tag"))
                } else {
                    String::new()
                };
                if buffer.is_encrypted() {
                    readonly_tag = format!(" {}{readonly_tag}", t("status-encrypted-tag"));
                } else if buffer.encoding() != Encoding::Utf8 {
                    let tag = tf(
                        "status-encoding-tag",
                        &[("encoding", buffer.encoding().name())],
                    );
                    readonly_tag = format!(" {tag}{readonly_tag}");
                }
                // The read-only hint wins over other status lines, so a blocked
                // key always explains itself.
                let read_only_hint = t("read-only-hint");
                let help_hint = t("status-help-hint");
                let status_line = if let Some(next) = confirm_unsaved {
                    match next {
                        Unsaved::Quit => t("confirm-quit"),
                        Unsaved::Open => t("confirm-discard"),
                    }
                } else if let Some(path) = &confirm_overwrite {
                    tf("confirm-overwrite", &[("file", &short_name(path))])
                } else if let Some(question) = &utf8_question {
                    utf8_question_line(question, buffer)
                } else if let Some(path) = &encrypt_choice {
                    tf("encrypt-choice", &[("file", &short_name(path))])
                } else if let Some(question) = &key_question {
                    key_question_line(question)
                } else if path_choice {
                    t("path-choice")
                } else if let Some(prompt) = &password {
                    if status.is_empty() {
                        prompt.line()
                    } else {
                        format!("{status}  {}", prompt.line())
                    }
                } else if let Some(input) = &goto_input {
                    format!("{} {input}", t("goto-prompt"))
                } else if let Some(s) = &search {
                    if status == read_only_hint {
                        status.clone()
                    } else {
                        // A message from the last action (e.g. "Replaced 3")
                        // takes the counter's place until the next keystroke.
                        let counter = if !status.is_empty() {
                            status.clone()
                        } else if s.matches.is_empty() {
                            t("find-no-matches")
                        } else {
                            format!("{}/{}", s.current + 1, s.matches.len())
                        };
                        if s.is_replace {
                            let (find_marker, replace_marker) = if s.editing_replacement {
                                ("", "> ")
                            } else {
                                ("> ", "")
                            };
                            format!(
                                "{find_marker}{} {}  {replace_marker}{} {}  {counter}  {}",
                                t("find-label"),
                                s.query,
                                t("replace-label"),
                                s.replacement,
                                t("replace-hint")
                            )
                        } else {
                            format!(
                                "{} {}  {counter}  {}",
                                t("find-label"),
                                s.query,
                                t("find-hint")
                            )
                        }
                    }
                } else if !status.is_empty() {
                    if status == read_only_hint {
                        status.clone()
                    } else {
                        format!("{status}{readonly_tag}")
                    }
                } else if buffer.block().is_some() {
                    format!("{}{readonly_tag}  {help_hint}", t("status-block"))
                } else if buffer.mark().is_some() {
                    format!("{}{readonly_tag}  {help_hint}", t("status-mark"))
                } else {
                    let suffix = format!("{dirty_marker}{readonly_tag}  {help_hint}");
                    let available = (status_area.width as usize)
                        .saturating_sub(suffix.width())
                        .max(4);
                    let path_display = buffer
                        .path()
                        .map(|p| truncate_path(&p.display().to_string(), available))
                        .unwrap_or_else(|| t("status-untitled"));
                    format!("{path_display}{suffix}")
                };
                frame.render_widget(Paragraph::new(status_line), status_area);

                // After wheel scrolling the cursor may be off screen: then it
                // isn't drawn at all.
                let cursor = buffer.cursor();
                if let Some(row) = view
                    .row_of(cursor)
                    .filter(|&r| r >= view.top_index && r < view.top_index + height)
                {
                    let row_on_screen = row - view.top_index;
                    let col_in_row = view.rows[row].col_of(cursor);
                    let cursor_x = (text_area.x + gutter_width as u16 + 1 + col_in_row as u16)
                        .min(text_area.right().saturating_sub(1));
                    let cursor_y = text_area.y + row_on_screen as u16;
                    frame.set_cursor_position((cursor_x, cursor_y));
                }
            })?;
        }

        // A browser action from the mouse, handled like one from a key.
        let mut browser_mouse: Option<Action> = None;
        let event = event::read()?;
        // Not in the file browser, where a click may open another file.
        mouse_only = matches!(event, Event::Mouse(_)) && browser.is_none();
        let key = match event {
            Event::Key(k) if k.kind == KeyEventKind::Press => {
                follow_cursor = true;
                Some(k)
            }
            Event::Mouse(m) if browser.is_some() => {
                browser_mouse = browser.as_mut().map(|b| b.handle_mouse(m));
                None
            }
            Event::Mouse(m) if help_visible => {
                match m.kind {
                    MouseEventKind::Down(_) => help_visible = false,
                    MouseEventKind::ScrollUp => {
                        help_scroll = help_scroll.saturating_sub(WHEEL_LINES)
                    }
                    // Clamped to the end when drawn.
                    MouseEventKind::ScrollDown => help_scroll += WHEEL_LINES,
                    _ => {}
                }
                continue;
            }
            // The mouse is ignored while a question, a prompt or the find bar
            // has the keyboard.
            Event::Mouse(_)
                if confirm_unsaved.is_some()
                    || confirm_overwrite.is_some()
                    || utf8_question.is_some()
                    || key_question.is_some()
                    || path_choice
                    || encrypt_choice.is_some()
                    || password.is_some()
                    || goto_input.is_some()
                    || search.is_some() =>
            {
                continue
            }
            Event::Mouse(m) => {
                handle_text_mouse(
                    m,
                    buffer,
                    &view,
                    &mut top,
                    &mut follow_cursor,
                    &mut drag_anchor,
                    &mut last_click,
                );
                // Only real actions clear the message: not plain movement, nor
                // the release of the click that just opened a file.
                if matches!(
                    m.kind,
                    MouseEventKind::Down(_)
                        | MouseEventKind::Drag(_)
                        | MouseEventKind::ScrollUp
                        | MouseEventKind::ScrollDown
                ) {
                    status.clear();
                }
                continue;
            }
            Event::Paste(text) if password.is_some() => {
                if let Some(prompt) = password.as_mut() {
                    prompt.paste(&text);
                }
                status.clear();
                continue;
            }
            Event::Paste(text) if browser.is_some() => {
                if let Some(b) = browser.as_mut() {
                    b.paste(&text);
                }
                status.clear();
                continue;
            }
            Event::Paste(text) => {
                if read_only {
                    status = t("read-only-hint");
                } else if buffer.block().is_some() {
                    columns::paste(buffer, &text);
                    status.clear();
                } else {
                    buffer.insert(&text);
                    status.clear();
                }
                continue;
            }
            _ => continue,
        };

        // Checked first: while the browser is open, no question, prompt or
        // help screen can be.
        if let Some(b) = browser.as_mut() {
            let action = match (browser_mouse, key) {
                (Some(action), _) => action,
                (None, Some(key)) => b.handle_key(key),
                (None, None) => continue,
            };
            // Plain mouse movement must not wipe a message like "Saved".
            if key.is_some() || action != Action::None {
                status.clear();
            }
            match action {
                Action::None => {}
                Action::Cancel => {
                    browser = None;
                    encrypting = false;
                    if buffer.path().is_none() {
                        status = t("not-saved");
                    }
                }
                Action::Save(picked)
                    if browser.as_ref().and_then(Browser::key_use) == Some(KeyUse::BackUp) =>
                {
                    let to = crypt::with_age_name(&picked);
                    match files::path_kind(&to) {
                        PathKind::Folder => {
                            status = tf("is-folder", &[("name", &short_name(&to))]);
                        }
                        PathKind::File => {
                            browser = None;
                            key_question = Some(KeyQuestion::OverwriteBackup(to));
                        }
                        PathKind::Missing => {
                            browser = None;
                            password = Some(PasswordPrompt::new(Purpose::BackUpKey(to)));
                        }
                    }
                }
                Action::Open(path)
                    if browser.as_ref().and_then(Browser::key_use) == Some(KeyUse::Restore) =>
                {
                    browser = None;
                    match restore_key(keys, &path, None, false) {
                        RestoreStep::Done(message) => status = message,
                        RestoreStep::AskPassword | RestoreStep::WrongPassword => {
                            password = Some(PasswordPrompt::new(Purpose::RestoreKey(path)));
                        }
                        RestoreStep::AskReplace => {
                            key_question = Some(KeyQuestion::Replace {
                                from: path,
                                password: None,
                            });
                        }
                    }
                }
                Action::Save(picked) => {
                    encrypting = browser.as_ref().is_some_and(Browser::encrypts);
                    let path = if encrypting {
                        crypt::with_age_name(&picked)
                    } else {
                        picked
                    };
                    match files::path_kind(&path) {
                        // Stay in the browser so another name can be picked.
                        PathKind::Folder => {
                            status = tf("is-folder", &[("name", &short_name(&path))]);
                        }
                        PathKind::File => {
                            browser = None;
                            confirm_overwrite = Some(path);
                        }
                        PathKind::Missing
                            if encrypting || buffer.asks_how_to_encrypt(&path, false) =>
                        {
                            browser = None;
                            encrypt_choice = Some(path);
                        }
                        PathKind::Missing if utf8_needed(buffer, Some(&path)).is_some() => {
                            browser = None;
                            utf8_question = utf8_needed(buffer, Some(&path));
                        }
                        PathKind::Missing => {
                            let had_key = keys.exists();
                            status = save_to(buffer, &path, keys);
                            key_question = offer_backup(had_key, keys, &status);
                            // On failure, stay in the browser to pick elsewhere.
                            if buffer.path() == Some(path.as_path()) {
                                browser = None;
                            }
                        }
                    }
                }
                Action::Message(msg) => status = msg,
                Action::Open(path) => match load_file(&path, keys) {
                    Ok(new_buffer) => {
                        let name = short_name(&path);
                        status = if path.exists() {
                            tf("opened", &[("file", &name)])
                        } else {
                            tf("new-file", &[("file", &name)])
                        };
                        *buffer = new_buffer;
                        browser = None;
                        search = None;
                        goto_input = None;
                        top = Top::default();
                    }
                    Err(LoadError::NeedsPassword) => {
                        browser = None;
                        password = Some(PasswordPrompt::new(Purpose::Open(path)));
                    }
                    // Stay in the browser so another file can be picked.
                    Err(LoadError::Failed(msg)) => status = msg,
                },
            }
            continue;
        }

        let Some(key) = key else {
            // A mouse action places the cursor anew.
            goal_col = None;
            continue;
        };
        let vertical_key = !key.modifiers.contains(KeyModifiers::ALT)
            && matches!(
                key.code,
                KeyCode::Up | KeyCode::Down | KeyCode::PageUp | KeyCode::PageDown
            );
        if !vertical_key {
            goal_col = None;
        }

        if help_visible {
            // Moves past the end are clamped when drawn.
            match key.code {
                KeyCode::Tab => {
                    status = switch_language(settings_path).unwrap_or_default();
                    continue;
                }
                KeyCode::Up => help_scroll = help_scroll.saturating_sub(1),
                KeyCode::Down => help_scroll += 1,
                KeyCode::PageUp => help_scroll = help_scroll.saturating_sub(help_page),
                KeyCode::PageDown => help_scroll += help_page,
                KeyCode::Home => help_scroll = 0,
                KeyCode::End => help_scroll = usize::MAX / 2,
                _ => {}
            }
            if matches!(key.code, KeyCode::F(10) | KeyCode::Esc)
                || matches!(key.code, KeyCode::Char('h' | 'H') if key.modifiers.contains(KeyModifiers::CONTROL))
            {
                help_visible = false;
            }
            continue;
        }

        if let Some(next) = confirm_unsaved.take() {
            match unsaved_answer(key.code) {
                Answer::Save => {
                    utf8_question = utf8_needed(buffer, None);
                    if utf8_question.is_some() {
                        status.clear();
                    } else {
                        status = start_save(buffer, keys, &mut browser, &mut encrypt_choice);
                    }
                    after_save = Some(next);
                }
                Answer::Discard => match next {
                    Unsaved::Quit => return Ok(()),
                    Unsaved::Open => status = open_browser(Mode::Open, buffer, &mut browser),
                },
                Answer::Cancel => {
                    status = match next {
                        Unsaved::Quit => String::new(),
                        Unsaved::Open => t("kept-current-file"),
                    };
                }
            }
            continue;
        }

        if let Some(path) = confirm_overwrite.take() {
            let encrypt = std::mem::take(&mut encrypting);
            status = match key.code {
                KeyCode::Char(c)
                    if tr::is_yes(c) && (encrypt || buffer.asks_how_to_encrypt(&path, false)) =>
                {
                    encrypt_choice = Some(path);
                    String::new()
                }
                KeyCode::Char(c) if tr::is_yes(c) && utf8_needed(buffer, Some(&path)).is_some() => {
                    utf8_question = utf8_needed(buffer, Some(&path));
                    String::new()
                }
                KeyCode::Char(c) if tr::is_yes(c) => {
                    let had_key = keys.exists();
                    let message = save_to(buffer, &path, keys);
                    key_question = offer_backup(had_key, keys, &message);
                    message
                }
                _ => t("not-saved"),
            };
            continue;
        }

        if let Some(question) = utf8_question.take() {
            status = match key.code {
                KeyCode::Char(c) if tr::is_yes(c) => {
                    buffer.set_encoding(Encoding::Utf8);
                    match &question.path {
                        Some(path) => save_to(buffer, path, keys),
                        None => start_save(buffer, keys, &mut browser, &mut encrypt_choice),
                    }
                }
                _ => t("not-saved"),
            };
            continue;
        }

        if let Some(path) = encrypt_choice.take() {
            status = match key.code {
                KeyCode::Char('1') => {
                    let had_key = keys.exists();
                    let message = save_with_key(buffer, &path, keys);
                    key_question = offer_backup(had_key, keys, &message);
                    message
                }
                KeyCode::Char('2') => {
                    password = Some(PasswordPrompt::new(Purpose::Save(path)));
                    String::new()
                }
                _ => t("not-saved"),
            };
            continue;
        }

        if path_choice {
            path_choice = false;
            let folder = match key.code {
                KeyCode::Char('1') => Some(false),
                KeyCode::Char('2') => Some(true),
                _ => None,
            };
            status = match folder.map(|folder| path_to_copy(buffer, folder)) {
                Some(Some(path)) => {
                    let copied = clipboard::copy(&path, &tf("path-copied", &[("path", &path)]));
                    clipboard = path;
                    copied
                }
                Some(None) => t("path-not-saved-console"),
                None => String::new(),
            };
            continue;
        }

        if let Some(question) = key_question.take() {
            let yes = matches!(key.code, KeyCode::Char(c) if tr::is_yes(c));
            status = match question {
                KeyQuestion::Choice => match key.code {
                    KeyCode::Char('1') => start_key_backup(buffer, keys, &mut browser),
                    KeyCode::Char('2') => start_key_restore(buffer, &mut browser),
                    KeyCode::Char('3') => match key_place(keys) {
                        (message, Some(path)) => {
                            let copied = clipboard::copy(&path, &message);
                            clipboard = path;
                            copied
                        }
                        (message, None) => message,
                    },
                    _ => String::new(),
                },
                KeyQuestion::BackUpNow { .. } if yes => {
                    start_key_backup(buffer, keys, &mut browser)
                }
                KeyQuestion::BackUpNow { message, .. } => message,
                KeyQuestion::Replace { from, password } if yes => {
                    match restore_key(keys, &from, password.as_deref(), true) {
                        RestoreStep::Done(message) => message,
                        _ => t("key-not-restored"),
                    }
                }
                KeyQuestion::Replace { .. } => t("key-not-restored"),
                KeyQuestion::OverwriteBackup(to) if yes => {
                    password = Some(PasswordPrompt::new(Purpose::BackUpKey(to)));
                    String::new()
                }
                KeyQuestion::OverwriteBackup(_) => t("not-saved"),
            };
            continue;
        }

        if let Some(prompt) = password.as_mut() {
            status.clear();
            match prompt.handle_key(key) {
                Outcome::Typing => {}
                Outcome::Empty => status = t("password-empty"),
                Outcome::Mismatch => status = t("password-mismatch"),
                Outcome::Cancel => {
                    status = match prompt.purpose() {
                        Purpose::Open(_) => t("not-opened"),
                        Purpose::Save(_) | Purpose::BackUpKey(_) => t("not-saved"),
                        Purpose::RestoreKey(_) => t("key-not-restored"),
                    };
                    password = None;
                }
                Outcome::Done(secret) => match prompt.purpose().clone() {
                    Purpose::BackUpKey(to) => {
                        status = back_up_key(keys, &to, &secret);
                        password = None;
                    }
                    Purpose::RestoreKey(from) => {
                        match restore_key(keys, &from, Some(&secret), false) {
                            RestoreStep::Done(message) => {
                                status = message;
                                password = None;
                            }
                            // Ask again.
                            RestoreStep::WrongPassword | RestoreStep::AskPassword => {
                                status = t("password-wrong-kept");
                                prompt.retry(secret);
                            }
                            RestoreStep::AskReplace => {
                                key_question = Some(KeyQuestion::Replace {
                                    from,
                                    password: Some(secret),
                                });
                                password = None;
                            }
                        }
                    }
                    Purpose::Save(path) => {
                        status = save_with_password(buffer, &path, &secret, keys);
                        password = None;
                    }
                    Purpose::Open(path) => match Buffer::open_with_password(&path, &secret) {
                        Ok(new_buffer) => {
                            status = tf("opened", &[("file", &short_name(&path))]);
                            *buffer = new_buffer;
                            search = None;
                            goto_input = None;
                            top = Top::default();
                            password = None;
                        }
                        // Ask again.
                        Err(e) if CryptError::of(&e) == Some(CryptError::WrongPassword) => {
                            status = t("password-wrong-kept");
                            prompt.retry(secret);
                        }
                        Err(e) => {
                            status = open_error(&path, &e, keys);
                            password = None;
                        }
                    },
                },
            }
            continue;
        }

        if let Some(input) = goto_input.as_mut() {
            match key.code {
                KeyCode::Char(c) if c.is_ascii_digit() => input.push(c),
                KeyCode::Backspace => {
                    input.pop();
                }
                KeyCode::Enter => {
                    if let Ok(n) = input.parse::<usize>() {
                        buffer.goto_line(n.saturating_sub(1));
                    }
                    goto_input = None;
                }
                KeyCode::Esc => goto_input = None,
                _ => {}
            }
            continue;
        }

        if let Some(s) = search.as_mut() {
            // Any key replaces the last action's message with the counter
            // again; Esc keeps it visible after the bar closes.
            if key.code != KeyCode::Esc {
                status.clear();
            }
            match key.code {
                KeyCode::Esc => search = None,
                KeyCode::Char('r' | 'R') if key.modifiers.contains(KeyModifiers::CONTROL) => {
                    if read_only {
                        status = t("read-only-hint");
                    } else {
                        s.is_replace = true;
                        status.clear();
                    }
                }
                KeyCode::Char('a' | 'A')
                    if s.is_replace && key.modifiers.contains(KeyModifiers::CONTROL) =>
                {
                    let count = buffer.replace_all(&s.query, &s.replacement);
                    s.recompute(buffer);
                    status = match count {
                        0 => t("replace-none"),
                        n => tf("replaced-count", &[("count", &n.to_string())]),
                    };
                }
                KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => {}
                KeyCode::Tab if s.is_replace => s.editing_replacement = !s.editing_replacement,
                KeyCode::Char(c) => {
                    if s.editing_replacement {
                        s.replacement.push(c);
                    } else {
                        s.query.push(c);
                        s.recompute(buffer);
                    }
                    status.clear();
                }
                KeyCode::Backspace => {
                    if s.editing_replacement {
                        s.replacement.pop();
                    } else {
                        s.query.pop();
                        s.recompute(buffer);
                    }
                    status.clear();
                }
                KeyCode::Enter if !s.matches.is_empty() && s.is_replace => {
                    let (start, end) = s.matches[s.current];
                    buffer.replace_range(start, end, &s.replacement);
                    s.recompute(buffer);
                }
                KeyCode::Enter if !s.matches.is_empty() => {
                    s.current = (s.current + 1) % s.matches.len();
                    buffer.set_cursor(s.matches[s.current].0);
                }
                _ => {}
            }
            continue;
        }

        // A column selection first: Alt+Shift+arrows, and the keys that
        // act on every line while one is active.
        match columns::handle_key(buffer, &key, &clipboard, read_only) {
            columns::Outcome::Done => {
                status.clear();
                continue;
            }
            columns::Outcome::Copy(text) => {
                status = clipboard::copy(&text, &t("copied"));
                clipboard = text;
                continue;
            }
            columns::Outcome::NotMine => {}
        }
        // Other moves take the block's corner along with the cursor.
        let block_follows = buffer.block().is_some()
            && matches!(
                key.code,
                KeyCode::Home | KeyCode::End | KeyCode::PageUp | KeyCode::PageDown
            );

        match key.code {
            KeyCode::F(10) => {
                help_visible = true;
                help_scroll = 0;
                status.clear();
            }
            KeyCode::F(8) => buffer.toggle_mark(),
            KeyCode::Char(c) if key.modifiers.contains(KeyModifiers::CONTROL) => match c {
                's' | 'S' => {
                    utf8_question = utf8_needed(buffer, None);
                    if utf8_question.is_some() {
                        status.clear();
                    } else {
                        status = start_save(buffer, keys, &mut browser, &mut encrypt_choice);
                    }
                }
                'z' | 'Z' | 'y' | 'Y' if read_only => {
                    status = t("read-only-hint");
                }
                'z' | 'Z' => {
                    status = if buffer.undo() {
                        String::new()
                    } else {
                        t("nothing-to-undo")
                    };
                }
                'y' | 'Y' => {
                    status = if buffer.redo() {
                        String::new()
                    } else {
                        t("nothing-to-redo")
                    };
                }
                'o' | 'O' => {
                    if buffer.is_dirty() {
                        confirm_unsaved = Some(Unsaved::Open);
                        status.clear();
                    } else {
                        status = open_browser(Mode::Open, buffer, &mut browser);
                    }
                }
                'q' | 'Q' => {
                    if buffer.is_dirty() {
                        confirm_unsaved = Some(Unsaved::Quit);
                    } else {
                        return Ok(());
                    }
                }
                'g' | 'G' => {
                    goto_input = Some(String::new());
                    status.clear();
                }
                'c' | 'C' => {
                    if buffer.mark().is_none() {
                        // No mark: the cursor's word, as Alt+W.
                        if let Some(word) = buffer.copy_word() {
                            status = clipboard::copy(&word, &copied_word_is(&word));
                            clipboard = word;
                        } else {
                            status = t("no-word");
                        }
                    } else if let Some(text) = buffer.selected_text() {
                        buffer.clear_mark();
                        status = clipboard::copy(&text, &t("copied"));
                        clipboard = text;
                    } else {
                        status = t("nothing-marked");
                    }
                }
                'x' | 'X' => match cut_key(buffer, read_only) {
                    Ok(text) => {
                        status = clipboard::copy(&text, &t("cut-done"));
                        clipboard = text;
                    }
                    Err(hint) => status = hint,
                },
                'v' | 'V' if read_only => {
                    status = t("read-only-hint");
                }
                'v' | 'V' if !clipboard.is_empty() => {
                    buffer.insert(&clipboard);
                    status.clear();
                }
                'l' | 'L' => {
                    read_only = !read_only;
                    status = if read_only {
                        t("read-only-on")
                    } else {
                        t("read-only-off")
                    };
                }
                'h' | 'H' => {
                    help_visible = true;
                    help_scroll = 0;
                    status.clear();
                }
                'k' | 'K' => buffer.toggle_mark(),
                'd' | 'D' => status = line_edit(buffer, read_only, LineEdit::Duplicate),
                'e' | 'E' => status = line_edit(buffer, read_only, LineEdit::Delete),
                'b' | 'B' => {
                    buffer.toggle_block();
                    status.clear();
                }
                'f' | 'F' => {
                    search = Some(SearchState::new(false));
                    status.clear();
                }
                'r' | 'R' => {
                    if read_only {
                        status = t("read-only-hint");
                    } else {
                        match search.as_mut() {
                            Some(s) => s.is_replace = true,
                            None => search = Some(SearchState::new(true)),
                        }
                        status.clear();
                    }
                }
                _ => {}
            },
            KeyCode::Char('b' | 'B') if key.modifiers.contains(KeyModifiers::ALT) => {
                buffer.move_word_left();
            }
            KeyCode::Char('f' | 'F') if key.modifiers.contains(KeyModifiers::ALT) => {
                buffer.move_word_right();
            }
            KeyCode::Char('m' | 'M') if key.modifiers.contains(KeyModifiers::ALT) => {
                buffer.move_line_middle();
            }
            KeyCode::Char('p' | 'P') if key.modifiers.contains(KeyModifiers::ALT) => {
                status = if buffer.path().is_some() {
                    path_choice = true;
                    String::new()
                } else {
                    t("path-not-saved-console")
                };
            }
            KeyCode::Char('k' | 'K') if key.modifiers.contains(KeyModifiers::ALT) => {
                key_question = Some(KeyQuestion::Choice);
                status.clear();
            }
            KeyCode::Char('s' | 'S') if key.modifiers.contains(KeyModifiers::ALT) => {
                status = start_save_encrypted(buffer, &mut browser);
            }
            KeyCode::Char('w' | 'W') if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(word) = buffer.copy_word() {
                    status = clipboard::copy(&word, &t("copied-word"));
                    clipboard = word;
                } else {
                    status = t("no-word");
                }
            }
            KeyCode::Char('l' | 'L') if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(text) = buffer.copy_line(0) {
                    status = clipboard::copy(&text, &t("copied-line"));
                    clipboard = text;
                }
            }
            KeyCode::Up if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(text) = buffer.copy_line(-1) {
                    status = clipboard::copy(&text, &t("copied-previous-line"));
                    clipboard = text;
                } else {
                    status = t("no-previous-line");
                }
            }
            KeyCode::Down if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(text) = buffer.copy_line(1) {
                    status = clipboard::copy(&text, &t("copied-next-line"));
                    clipboard = text;
                } else {
                    status = t("no-next-line");
                }
            }
            KeyCode::Char(_) | KeyCode::Enter | KeyCode::Backspace | KeyCode::Delete
                if read_only =>
            {
                status = t("read-only-hint");
            }
            KeyCode::Char(c) => {
                buffer.insert(&c.to_string());
                status.clear();
            }
            KeyCode::Enter => {
                buffer.insert("\n");
                status.clear();
            }
            KeyCode::Backspace => {
                delete_key(buffer, false);
                status.clear();
            }
            KeyCode::Delete => {
                delete_key(buffer, true);
                status.clear();
            }
            KeyCode::Left if key.modifiers.contains(KeyModifiers::CONTROL) => {
                buffer.move_word_left();
            }
            KeyCode::Right if key.modifiers.contains(KeyModifiers::CONTROL) => {
                buffer.move_word_right();
            }
            KeyCode::Left => buffer.move_left(1),
            KeyCode::Right => buffer.move_right(1),
            KeyCode::Up | KeyCode::Down | KeyCode::PageUp | KeyCode::PageDown => {
                // A page keeps one row of the previous screen in view.
                let page = (view.area.height as isize - 1).max(1);
                let delta = match key.code {
                    KeyCode::Up => -1,
                    KeyCode::Down => 1,
                    KeyCode::PageUp => -page,
                    _ => page,
                };
                // The rows around the cursor as the text is now, which a key
                // may have changed since the last draw.
                let height = (view.area.height as usize).max(1);
                top = follow(buffer, view.width, height, top);
                let around = build_view(buffer, view.area, top);
                if let Some((pos, goal)) = around.vertical(buffer.cursor(), goal_col, delta) {
                    buffer.set_cursor(pos);
                    goal_col = Some(goal);
                }
            }
            KeyCode::Home if key.modifiers.contains(KeyModifiers::CONTROL) => {
                select_from_cursor(buffer, key.modifiers);
                buffer.move_document_start();
            }
            KeyCode::Home => buffer.move_line_start(),
            KeyCode::End if key.modifiers.contains(KeyModifiers::CONTROL) => {
                select_from_cursor(buffer, key.modifiers);
                buffer.move_document_end();
            }
            KeyCode::End => buffer.move_line_end(),
            _ => {}
        }
        if block_follows {
            buffer.block_follow_cursor();
        }
    }
}

#[cfg(test)]
mod tests {

    #[test]
    fn ctrl_c_without_a_mark_says_the_word_it_copied() {
        assert_eq!(super::copied_word_is("hola"), "Copied word: hola");
        let long = "a".repeat(50);
        assert_eq!(
            super::copied_word_is(&long),
            format!("Copied word: {}…", "a".repeat(40))
        );
    }

    fn env<'a>(pairs: &'a [(&'a str, &'a str)]) -> impl Fn(&str) -> Option<String> + 'a {
        move |name| {
            pairs
                .iter()
                .find(|(k, _)| *k == name)
                .map(|(_, v)| v.to_string())
        }
    }

    #[test]
    fn line_look_from_settings_and_terminal() {
        let with = |band: Option<Color>| LineLook { on: true, band };
        let dark = with(Some(Color::Indexed(236)));
        let light = with(Some(Color::Indexed(254)));
        let xterm = [("TERM", "xterm-256color")];
        let white = || Background::Color(255, 255, 255);
        let silent = || Background::NoAnswer;
        let not_asked = || Background::NotAsked;
        let asked = |_: &str| -> Background { panic!("asked") };

        // A shade of what the terminal tells.
        assert_eq!(
            line_look(None, env(&xterm), white),
            with(Some(background::band((255, 255, 255), false)))
        );
        assert_eq!(
            line_look(
                None,
                env(&[("TERM", "xterm-256color"), ("COLORTERM", "truecolor")]),
                || { Background::Color(0, 0, 0) }
            ),
            with(Some(Color::Rgb(38, 38, 38)))
        );
        // Silent: COLORFGBG, else no band rather than a wrong guess.
        assert_eq!(line_look(None, env(&xterm), silent), with(None));
        assert_eq!(
            line_look(
                None,
                env(&[("TERM", "xterm-256color"), ("COLORFGBG", "0;15")]),
                silent
            ),
            light
        );
        // Not asked (Windows): COLORFGBG, else dark.
        assert_eq!(line_look(None, env(&xterm), not_asked), dark);
        // 16 colors: no band, and no question.
        assert_eq!(
            line_look(None, env(&[("TERM", "linux")]), || asked("")),
            with(None)
        );
        // The setting wins, and the terminal isn't asked.
        let s = Settings::parse("console_background = light\n");
        assert_eq!(line_look(Some(&s), env(&xterm), || asked("")), light);
        let s = Settings::parse("line_highlight = off\n");
        assert_eq!(
            line_look(Some(&s), env(&xterm), || asked("")),
            LineLook {
                on: false,
                band: None
            }
        );
    }

    #[test]
    fn the_mouse_reports_clicks_drags_and_wheel_but_not_movement() {
        for mode in ["1000", "1002", "1006"] {
            assert!(MOUSE_ON.contains(&format!("?{mode}h")));
            assert!(MOUSE_OFF.contains(&format!("?{mode}l")));
        }
        assert!(!MOUSE_ON.contains("1003"), "plain movement");
    }

    fn buffer_of(text: &str) -> Buffer {
        let mut buffer = Buffer::new();
        buffer.insert(text);
        buffer
    }

    #[test]
    fn rows_move_across_wrapped_lines_and_stop_at_the_ends() {
        // Width 6: "abcdefghijklm" has 3 rows, "xy" 1, "123456789" 2.
        let b = buffer_of("abcdefghijklm\nxy\n123456789");
        let at = |line, row| Top { line, row };
        assert_eq!(rows_forward(&b, 6, at(0, 0), 2), at(0, 2));
        assert_eq!(rows_forward(&b, 6, at(0, 1), 2), at(1, 0));
        assert_eq!(rows_forward(&b, 6, at(0, 0), 4), at(2, 0));
        assert_eq!(rows_forward(&b, 6, at(1, 0), 99), at(2, 1), "last row");
        assert_eq!(rows_back(&b, 6, at(2, 1), 2), (at(1, 0), 2));
        assert_eq!(rows_back(&b, 6, at(1, 0), 1), (at(0, 2), 1));
        assert_eq!(rows_back(&b, 6, at(1, 0), 99), (at(0, 0), 3), "first row");
        // The end: the last row ends a 3-row screen.
        assert_eq!(clamp_end(&b, 6, 3, at(2, 1)), at(1, 0));
        assert_eq!(clamp_end(&b, 6, 3, at(0, 1)), at(0, 1));
        assert_eq!(clamp_end(&b, 6, 99, at(2, 0)), at(0, 0));
    }

    #[test]
    fn the_view_follows_the_cursor_past_65535_rows() {
        let text: String = (0..100_000).map(|i| format!("{i}\n")).collect();
        let mut b = buffer_of(&text);
        b.move_document_end();
        let top = follow(&b, 20, 10, Top::default());
        // The empty line after the last newline is 100000; it is the last
        // of 10 rows on the screen.
        assert_eq!(
            top,
            Top {
                line: 99_991,
                row: 0
            }
        );
        let area = ratatui::layout::Rect::new(0, 0, 27, 10);
        let view = build_view(&b, area, top);
        let row = view.row_of(b.cursor()).unwrap();
        assert_eq!(row - view.top_index, 9);
        assert_eq!(view.visual[view.top_index].label, Some(99_992));

        // Back to the start, and PgUp from the middle keeps the column.
        b.move_document_start();
        assert_eq!(follow(&b, 20, 10, top), Top::default());
        b.set_cursor(b.line_start_char(70_000) + 2);
        let top = follow(&b, 20, 10, Top::default());
        let view = build_view(&b, area, top);
        let (pos, _) = view.vertical(b.cursor(), None, -9).unwrap();
        assert_eq!(pos, b.line_start_char(69_991) + 2);
    }

    #[test]
    fn drawing_a_big_document_does_not_depend_on_its_size() {
        // 200 000 lines of 300 chars, 60 MB: the rows of a screen still
        // take a moment, as only about three screens are wrapped.
        let line = "x".repeat(299) + "\n";
        let mut b = buffer_of(&line.repeat(200_000));
        b.set_cursor(b.line_start_char(150_000));
        let area = ratatui::layout::Rect::new(0, 0, 120, 40);
        let started = std::time::Instant::now();
        let (_, width) = text_geometry(&b, area);
        let top = follow(&b, width, 40, Top::default());
        let top = clamp_end(&b, width, 40, top);
        let view = build_view(&b, area, top);
        let took = started.elapsed();
        assert!(view.row_of(b.cursor()).is_some());
        assert!(view.rows.len() <= 4 * 40);
        assert!(took < std::time::Duration::from_millis(200), "{took:?}");
    }

    #[test]
    fn the_cursor_row_stands_out() {
        let row = VisualRow {
            label: Some(7),
            text: "abc".to_string(),
            abs_start: 10,
            line: 6,
        };
        let look = LineLook {
            on: true,
            band: Some(Color::Indexed(236)),
        };
        let selected =
            |abs: usize| (abs == 11).then(|| Style::new().add_modifier(Modifier::REVERSED));
        let line = render_row(&row, 2, &selected, look, true, 8);
        let bold = Style::new().add_modifier(Modifier::BOLD);
        let bg = Style::new().bg(Color::Indexed(236));
        assert_eq!(line.spans[0].content, " 7");
        assert_eq!(line.spans[0].style, bold);
        // a, the selected b (reversed, on the gray), c, and the padding.
        assert_eq!(line.spans[2].style, bg);
        assert_eq!(line.spans[3].style, bg.add_modifier(Modifier::REVERSED));
        assert_eq!(line.spans[4].style, bg);
        assert_eq!(line.spans[5].content, "     ");
        assert_eq!(line.spans[5].style, bg);

        // Another row: a dim number, no gray.
        let line = render_row(&row, 2, &selected, look, false, 8);
        assert_eq!(
            line.spans[0].style,
            Style::new().add_modifier(Modifier::DIM)
        );
        assert_eq!(line.spans.len(), 5);
        assert_eq!(line.spans[2].style, Style::new());

        // Off: as before, plain numbers.
        let off = LineLook {
            on: false,
            band: None,
        };
        let line = render_row(&row, 2, &selected, off, true, 8);
        assert_eq!(line.spans[0].style, Style::new());
        assert_eq!(line.spans.len(), 5);
    }

    use super::*;

    #[test]
    fn wrap_always_returns_at_least_one_row() {
        assert_eq!(wrap_by_width("", 10), vec![""]);
        assert_eq!(wrap_by_width("abc", 0), vec!["abc"]);
        assert_eq!(wrap_by_width("abcde", 2), vec!["ab", "cd", "e"]);
    }

    #[test]
    fn wrap_counts_chinese_and_emoji_as_two_columns() {
        assert_eq!(wrap_by_width("你好吗世界", 4), vec!["你好", "吗世", "界"]);
        assert_eq!(wrap_by_width("ab你好", 4), vec!["ab你", "好"]);
        // "a你" is 3 columns; "好" wouldn't fit in the 4th, so it moves on.
        assert_eq!(wrap_by_width("a你好", 4), vec!["a你", "好"]);
        assert_eq!(wrap_by_width("🙂🙂🙂", 5), vec!["🙂🙂", "🙂"]);
        assert_eq!(wrap_by_width("niño", 3), vec!["niñ", "o"]);
    }

    #[test]
    fn wrap_keeps_a_wide_char_even_in_a_one_column_row() {
        assert_eq!(wrap_by_width("你a", 1), vec!["你", "a"]);
    }

    #[test]
    fn combining_marks_take_no_column() {
        // "e" followed by a separate combining acute accent.
        assert_eq!(
            wrap_by_width("e\u{301}e\u{301}", 1),
            vec!["e\u{301}", "e\u{301}"]
        );
    }

    /// The row (from the document's first) and screen column of the
    /// cursor at `cursor`, with rows `width` columns wide.
    fn cursor_at(text: &str, cursor: usize, width: usize) -> (usize, usize) {
        let mut buffer = Buffer::new();
        buffer.insert(text);
        buffer.set_cursor(cursor);
        // A 1-digit gutter and its space take 2 columns.
        let area = ratatui::layout::Rect::new(0, 0, width as u16 + 2, 20);
        let view = build_view(&buffer, area, Top::default());
        let row = view.row_of(cursor).unwrap();
        (row, view.rows[row].col_of(cursor))
    }

    #[test]
    fn cursor_column_counts_screen_width() {
        assert_eq!(cursor_at("你好 world", 2, 40), (0, 4));
        assert_eq!(cursor_at("你好 world", 4, 40), (0, 6));
        assert_eq!(cursor_at("a🙂b", 2, 40), (0, 3));
        assert_eq!(cursor_at("abc", 3, 40), (0, 3));
    }

    #[test]
    fn cursor_on_wrapped_chinese_rows() {
        // Rows of width 4: "你好" (0..2), "吗世" (2..4), "界" (4..5).
        assert_eq!(cursor_at("你好吗世界", 1, 4), (0, 2));
        assert_eq!(
            cursor_at("你好吗世界", 2, 4),
            (1, 0),
            "wrap point: next row"
        );
        assert_eq!(cursor_at("你好吗世界", 5, 4), (2, 2), "end of the line");
        assert_eq!(
            cursor_at("一\n你好吗", 4, 4),
            (2, 0),
            "second line, wrapped"
        );
    }

    #[test]
    fn truncate_path_keeps_short_paths_untouched() {
        assert_eq!(truncate_path("short.txt", 20), "short.txt");
    }

    #[test]
    fn truncate_path_keeps_the_end_with_an_ellipsis() {
        let result = truncate_path("/very/long/path/to/file.txt", 10);
        assert_eq!(result, "…/file.txt");
        assert_eq!(result.chars().count(), 10);
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aued_tui_test_{}_{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// A view of `text` wrapped at 6 columns, with a 1-digit gutter (so
    /// text starts at x = 2) and the area at y = 0, from its first row.
    fn view_of(text: &str) -> TextView {
        view_from(text, Top::default())
    }

    fn view_from(text: &str, top: Top) -> TextView {
        let mut buffer = Buffer::new();
        buffer.insert(text);
        build_view(&buffer, ratatui::layout::Rect::new(0, 0, 8, 20), top)
    }

    #[test]
    fn click_maps_screen_cells_to_text_positions() {
        let view = view_of("hola\nmundo largo\n");
        // Rows: "hola" (0..4), "mundo " (5..11), "largo" (11..16), "" (17).
        assert_eq!(view.position_at(2, 0), 0, "first char");
        assert_eq!(view.position_at(4, 0), 2, "inside hola");
        assert_eq!(view.position_at(0, 0), 0, "gutter: row start");
        assert_eq!(view.position_at(7, 0), 4, "past the text: end of line");
        assert_eq!(view.position_at(3, 1), 6, "first wrapped row");
        assert_eq!(
            view.position_at(7, 1),
            10,
            "end of a wrapped row stays on it"
        );
        assert_eq!(view.position_at(7, 2), 16, "last wrapped row: end of line");
    }

    #[test]
    fn clicks_on_either_half_of_a_wide_char_land_on_it() {
        // Rows of width 6: "a你好" (0..3, cells a|你你|好好) and "世" (3..4).
        let view = view_of("a你好世");
        assert_eq!(view.position_at(2, 0), 0, "a");
        assert_eq!(view.position_at(3, 0), 1, "left half of 你");
        assert_eq!(view.position_at(4, 0), 1, "right half of 你");
        assert_eq!(view.position_at(5, 0), 2, "left half of 好");
        assert_eq!(view.position_at(6, 0), 2, "right half of 好");
        assert_eq!(
            view.position_at(7, 0),
            2,
            "past a wrapped row: its last char"
        );
        assert_eq!(view.position_at(4, 1), 4, "past the last row: end");
    }

    /// Presses ↑/↓/PgUp/PgDn (`deltas`) from `start` like the editor does,
    /// returning each position reached.
    fn walk(view: &TextView, start: usize, deltas: &[isize]) -> Vec<usize> {
        let (mut pos, mut goal) = (start, None);
        deltas
            .iter()
            .map(|&d| {
                if let Some((p, g)) = view.vertical(pos, goal, d) {
                    pos = p;
                    goal = Some(g);
                }
                pos
            })
            .collect()
    }

    #[test]
    fn down_moves_through_wrapped_rows_of_one_line() {
        // Width 6: "abcdefghijklm" -> "abcdef" (0..6), "ghijkl" (6..12), "m" (12..13).
        let view = view_of("abcdefghijklm\nxy");
        assert_eq!(
            walk(&view, 2, &[1, 1, 1]),
            vec![8, 13, 16],
            "13: end of the short last row"
        );
        assert_eq!(walk(&view, 16, &[-1, -1, -1]), vec![13, 8, 2]);
    }

    #[test]
    fn column_is_remembered_across_short_rows() {
        // Rows: "abcde" (0..5), "" (6), "vwxyz" (7..12).
        let view = view_of("abcde\n\nvwxyz");
        assert_eq!(walk(&view, 4, &[1, 1]), vec![6, 11], "back to column 4");
        assert_eq!(walk(&view, 11, &[-1, -1]), vec![6, 4]);
    }

    #[test]
    fn column_is_kept_in_screen_cells_across_chinese_rows() {
        // Rows: "ab你好" (cells a b 你你 好好), "一二三" (一一 二二 三三).
        let view = view_of("ab你好\n一二三");
        // From before 好 (column 4) down: column 4 is 三's left half.
        assert_eq!(walk(&view, 3, &[1]), vec![7]);
        // From before 二 (column 2) up: column 2 is 你.
        assert_eq!(walk(&view, 6, &[-1]), vec![2]);
        // Column 3 (right half of 你) going down lands before 二.
        let (_, goal) = view.vertical(2, Some(3), 1).unwrap();
        assert_eq!(goal, 3);
        assert_eq!(view.vertical(2, Some(3), 1).unwrap().0, 6);
    }

    #[test]
    fn first_and_last_rows_do_not_move() {
        let view = view_of("uno\ndos");
        assert_eq!(view.vertical(1, None, -1), None);
        assert_eq!(view.vertical(5, None, 1), None);
    }

    #[test]
    fn page_moves_stop_at_the_first_and_last_rows() {
        let text: String = (1..=10).map(|i| format!("línea{i}\n")).collect();
        let view = view_of(&text);
        // Each "líneaN" is 6 or 7 chars; width 6 wraps the longer ones, so
        // just check the ends and that the column survives.
        let last_row = view.rows.len() - 1;
        let (pos, _) = view.vertical(2, None, 100).unwrap();
        assert_eq!(view.row_of(pos), Some(last_row));
        let (pos, goal) = view.vertical(pos, Some(2), -100).unwrap();
        assert_eq!((pos, goal), (2, 2));
    }

    #[test]
    fn click_accounts_for_scrolling_and_space_below_the_text() {
        // Two rows down: the second row of line 1, "largo".
        let view = view_from("hola\nmundo largo\n", Top { line: 1, row: 1 });
        assert_eq!(view.position_at(2, 0), 11, "scrolled by two rows");
        assert_eq!(view.position_at(2, 1), 17, "the empty last line");
        assert_eq!(view.position_at(5, 2), 17, "below the text: document end");
    }

    #[test]
    fn switching_language_saves_it_and_keeps_other_settings() {
        let dir = temp_dir("switch_language");
        let path = dir.join("aued").join("settings");
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, "# notas\nfuture = 1\n").unwrap();

        tr::set_lang(Lang::En);
        assert_eq!(switch_language(Some(&path)), None);
        assert_eq!(tr::lang(), Lang::Es);
        assert_eq!(
            std::fs::read_to_string(&path).unwrap(),
            "# notas\nfuture = 1\nlang = es\n"
        );

        assert_eq!(switch_language(Some(&path)), None);
        assert_eq!(tr::lang(), Lang::ZhCn);
        assert_eq!(Settings::load(&path).get("lang"), Some("zh-CN"));
        tr::set_lang(Lang::En);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn switching_language_without_a_settings_folder_says_so() {
        tr::set_lang(Lang::ZhCn);
        let msg = switch_language(None).expect("a message");
        assert_eq!(tr::lang(), Lang::En, "still switched");
        assert_eq!(
            msg,
            "Language changed, but it couldn't be saved: no settings folder (HOME is not set)"
        );
    }

    #[test]
    fn word_wrap_breaks_at_spaces() {
        assert_eq!(word_wrap("corto", 10), vec!["corto"]);
        assert_eq!(
            word_wrap("Copiar la línea actual o la siguiente", 16),
            vec!["Copiar la línea", "actual o la", "siguiente"]
        );
        for row in word_wrap("Copiar la línea actual o la siguiente", 16) {
            assert!(row.width() <= 16, "{row:?}");
        }
    }

    #[test]
    fn wrap_hanging_indents_the_following_rows() {
        assert_eq!(
            wrap_hanging("Ctrl+O          Abrir archivo y navegar", 30, 16),
            vec!["Ctrl+O          Abrir archivo", "                y navegar"]
        );
    }

    #[test]
    fn wrap_fills_chinese_rows_instead_of_breaking_at_a_space() {
        assert_eq!(
            wrap_hanging("Ctrl+C          复制从标记到光标的内容", 30, 16),
            vec!["Ctrl+C          复制从标记到光", "                标的内容"]
        );
    }

    #[test]
    fn word_wrap_breaks_long_words_and_chinese_by_width() {
        assert_eq!(word_wrap("abcdefghij", 4), vec!["abcd", "efgh", "ij"]);
        assert_eq!(
            word_wrap("打开文件用方向键浏览", 8),
            vec!["打开文件", "用方向键", "浏览"]
        );
        assert_eq!(word_wrap("ab 你好世界", 5), vec!["ab 你", "好世", "界"]);
        assert_eq!(
            word_wrap("uno abcdefghijk", 5),
            vec!["uno", "abcde", "fghij", "k"]
        );
    }

    #[test]
    fn word_wrap_handles_edge_cases() {
        assert_eq!(word_wrap("", 5), vec![""]);
        assert_eq!(word_wrap("a b", 0), vec!["a b"]);
        assert_eq!(word_wrap(" abcdef", 3), vec![" ab", "cde", "f"]);
        assert_eq!(word_wrap("ab    cd", 3), vec!["ab", "cd"]);
    }

    #[test]
    fn help_rows_wrap_every_line_and_keep_blank_ones() {
        let rows = help_rows("uno dos tres\n\ncuatro", 7);
        assert_eq!(rows, vec!["uno dos", "tres", "", "cuatro"]);
    }

    #[test]
    fn closing_punctuation_never_starts_a_row() {
        assert_eq!(word_wrap("滚轮滚动。在", 8), vec!["滚轮滚", "动。在"]);
        assert_eq!(word_wrap("用 a 启动。", 9), vec!["用 a 启", "动。"]);
        assert_eq!(word_wrap("你好，世界", 4), vec!["你", "好，", "世界"]);
    }

    #[test]
    fn help_rows_join_hand_wrapped_entries_before_wrapping() {
        let text = "Ctrl+O          Abrir: navega con flechas,\n                Enter abre\nCtrl+Z          Deshacer";
        // Wide enough for one line each.
        assert_eq!(
            help_rows(text, 80),
            vec![
                "Ctrl+O          Abrir: navega con flechas, Enter abre",
                "Ctrl+Z          Deshacer"
            ]
        );
        // A 40-column phone: wrapped under the description.
        assert_eq!(
            help_rows(text, 40),
            vec![
                "Ctrl+O          Abrir: navega con",
                "                flechas, Enter abre",
                "Ctrl+Z          Deshacer"
            ]
        );
        // Too narrow to indent: rows start at the left edge.
        assert_eq!(
            help_rows(text, 24),
            vec![
                "Ctrl+O          Abrir:",
                "navega con flechas,",
                "Enter abre",
                "Ctrl+Z          Deshacer"
            ]
        );
    }

    #[test]
    fn help_rows_join_chinese_continuations_without_a_space() {
        let text = "鼠标            单击选择，再次单击\n                打开。";
        assert_eq!(
            help_rows(text, 80),
            vec!["鼠标            单击选择，再次单击打开。"]
        );
    }

    #[test]
    fn description_column_is_measured_in_screen_cells() {
        assert!(starts_description_at("Ctrl+S          Guardar", 16));
        assert!(starts_description_at("Ctrl+Home / End Start", 16));
        assert!(starts_description_at("方向键          移动光标", 16));
        assert!(!starts_description_at("Esc to close this help", 16));
        assert!(!starts_description_at("                indented", 16));
        assert!(!starts_description_at("short", 16));
    }

    #[test]
    fn backspace_and_delete_take_the_selection_or_a_character() {
        let mut buffer = Buffer::new();
        buffer.insert("uno dos tres");
        buffer.set_mark(4);
        buffer.set_cursor(8);
        delete_key(&mut buffer, false);
        assert_eq!(buffer.text(), "uno tres");
        assert_eq!((buffer.cursor(), buffer.mark()), (4, None));
        delete_key(&mut buffer, false);
        assert_eq!(buffer.text(), "unotres", "then a character");
        assert!(buffer.undo() && buffer.undo());
        assert_eq!(buffer.text(), "uno dos tres", "the selection: one step");
        buffer.set_mark(0);
        buffer.set_cursor(4);
        delete_key(&mut buffer, true);
        assert_eq!(buffer.text(), "dos tres");
        delete_key(&mut buffer, true);
        assert_eq!(buffer.text(), "os tres");
        // A mark with nothing after it yet: a character, as before.
        buffer.set_mark(0);
        buffer.set_cursor(0);
        delete_key(&mut buffer, true);
        assert_eq!(buffer.text(), "s tres");
    }

    #[test]
    fn ctrl_x_cuts_from_the_mark_to_the_cursor() {
        let mut buffer = Buffer::new();
        buffer.insert("uno dos");
        assert_eq!(cut_key(&mut buffer, false), Err(t("nothing-marked")));
        buffer.set_mark(3);
        assert_eq!(cut_key(&mut buffer, true), Err(t("read-only-hint")));
        assert_eq!(buffer.text(), "uno dos");
        assert_eq!(cut_key(&mut buffer, false), Ok(" dos".to_string()));
        assert_eq!(buffer.text(), "uno");
        assert!(buffer.undo());
        assert_eq!(buffer.text(), "uno dos");
    }

    #[test]
    fn ctrl_shift_home_and_end_select_from_the_cursor() {
        let mut buffer = Buffer::new();
        buffer.insert("uno\ndos");
        buffer.set_cursor(5);
        select_from_cursor(&mut buffer, KeyModifiers::CONTROL);
        assert_eq!(buffer.mark(), None, "without Shift, only a move");
        select_from_cursor(&mut buffer, KeyModifiers::CONTROL | KeyModifiers::SHIFT);
        buffer.move_document_start();
        assert_eq!(buffer.selected_text().as_deref(), Some("uno\nd"));
        // A mark already set stays: the selection runs from it.
        select_from_cursor(&mut buffer, KeyModifiers::CONTROL | KeyModifiers::SHIFT);
        buffer.move_document_end();
        assert_eq!(buffer.selected_text().as_deref(), Some("os"));
    }

    #[test]
    fn ctrl_d_duplicates_and_ctrl_e_deletes_the_line() {
        let mut buffer = Buffer::new();
        buffer.insert("uno\ndos");
        buffer.set_cursor(1);
        assert_eq!(line_edit(&mut buffer, false, LineEdit::Duplicate), "");
        assert_eq!(buffer.text(), "uno\nuno\ndos");
        assert_eq!(buffer.cursor_line_col(), (1, 1), "on the copy");
        assert_eq!(line_edit(&mut buffer, false, LineEdit::Delete), "");
        assert_eq!(buffer.text(), "uno\ndos");
        assert!(buffer.undo());
        assert_eq!(buffer.text(), "uno\nuno\ndos", "one undo step each");
    }

    #[test]
    fn line_edits_are_blocked_while_read_only() {
        let mut buffer = Buffer::new();
        buffer.insert("uno");
        for edit in [LineEdit::Duplicate, LineEdit::Delete] {
            assert_eq!(line_edit(&mut buffer, true, edit), t("read-only-hint"));
        }
        assert_eq!(buffer.text(), "uno");
    }

    #[test]
    fn help_scroll_stops_with_the_last_row_at_the_bottom() {
        assert_eq!(max_help_scroll(30, 10), 20);
        assert_eq!(max_help_scroll(5, 10), 0);
    }

    #[test]
    fn every_language_help_fits_a_40_column_phone() {
        for lang in Lang::ALL {
            let text = aued_core::i18n::Translations::new(lang).get("help-text");
            for row in help_rows(&text, 40) {
                assert!(row.width() <= 40, "{}: {row:?}", lang.code());
            }
        }
    }

    #[test]
    fn short_name_keeps_only_the_last_part() {
        assert_eq!(
            short_name(Path::new("/home/ana/docs/carta ñ 你好.txt")),
            "carta ñ 你好.txt"
        );
        assert_eq!(short_name(Path::new("notas.txt")), "notas.txt");
        assert_eq!(short_name(Path::new("/")), "/");
    }

    #[test]
    fn unsaved_changes_s_or_y_save_d_discards_anything_else_cancels() {
        for c in ['s', 'S', 'y', 'Y'] {
            assert_eq!(unsaved_answer(KeyCode::Char(c)), Answer::Save, "{c}");
        }
        for c in ['d', 'D'] {
            assert_eq!(unsaved_answer(KeyCode::Char(c)), Answer::Discard, "{c}");
        }
        for code in [
            KeyCode::Esc,
            KeyCode::Enter,
            KeyCode::Char('n'),
            KeyCode::Char('q'),
        ] {
            assert_eq!(unsaved_answer(code), Answer::Cancel, "{code:?}");
        }
    }

    #[test]
    fn after_save_waits_then_goes_on_only_if_saved() {
        assert_eq!(resume_after_save(true, true), None, "still in the browser");
        assert_eq!(resume_after_save(true, false), None);
        assert_eq!(resume_after_save(false, false), Some(true), "saved: go on");
        assert_eq!(resume_after_save(false, true), Some(false), "not saved");
    }

    #[test]
    fn start_save_saves_a_named_file_and_browses_for_an_untitled_one() {
        let dir = temp_dir("start_save");
        let keys = Keys::new(None);
        let mut browser = None;
        let mut encrypt = None;

        let mut untitled = Buffer::new();
        untitled.insert("hola");
        start_save(&mut untitled, &keys, &mut browser, &mut encrypt);
        assert!(browser.is_some(), "Save as: pick a place and a name");
        assert!(untitled.is_dirty());

        browser = None;
        let path = dir.join("a.txt");
        let mut named = Buffer::new_with_path(&path);
        named.insert("hola");
        assert_eq!(
            start_save(&mut named, &keys, &mut browser, &mut encrypt),
            t("saved")
        );
        assert!(!named.is_dirty() && browser.is_none());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "hola");

        let gone = dir.join("gone").join("b.txt");
        let mut failing = Buffer::new_with_path(&gone);
        failing.insert("x");
        assert!(
            start_save(&mut failing, &keys, &mut browser, &mut encrypt).starts_with("Save failed")
        );
        assert!(failing.is_dirty(), "a failed save keeps the changes");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_to_adopts_the_path_or_reports_failure() {
        let dir = temp_dir("save_to");
        let mut buffer = Buffer::new();
        buffer.insert("hola");

        let bad = dir.join("missing_folder").join("x.txt");
        assert!(save_to(&mut buffer, &bad, &mut Keys::new(None)).starts_with("Save failed"));
        assert_eq!(buffer.path(), None);
        assert!(buffer.is_dirty());

        let good = dir.join("x.txt");
        assert!(save_to(&mut buffer, &good, &mut Keys::new(None)).starts_with("Saved as"));
        assert_eq!(buffer.path(), Some(good.as_path()));
        assert!(!buffer.is_dirty());
        assert_eq!(std::fs::read_to_string(&good).unwrap(), "hola");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn load_file_opens_existing_text() {
        let dir = temp_dir("load_existing");
        let path = dir.join("texto.txt");
        std::fs::write(&path, "café ñ 你好 🙂").unwrap();
        let mut buffer = load_file(&path, &mut Keys::new(None)).expect("should open");
        assert_eq!(buffer.text(), "café ñ 你好 🙂");
        assert_eq!(buffer.path(), Some(path.as_path()));
        assert!(!buffer.is_dirty());
        assert!(!buffer.undo(), "a freshly opened file has no undo history");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn load_file_missing_path_gives_a_new_named_buffer() {
        let dir = temp_dir("load_missing");
        let path = dir.join("nuevo.txt");
        let buffer =
            load_file(&path, &mut Keys::new(None)).expect("missing file should give a new buffer");
        assert_eq!(buffer.text(), "");
        assert_eq!(buffer.path(), Some(path.as_path()));
        assert!(!path.exists(), "nothing is written until the first save");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn load_file_refuses_folders_and_binary_files() {
        let dir = temp_dir("load_errors");
        let err = load_file(&dir, &mut Keys::new(None))
            .err()
            .expect("folder should fail")
            .to_string();
        assert!(err.ends_with("is a folder"), "{err}");

        let binary = dir.join("image.bin");
        std::fs::write(&binary, [0x89, 0x00, 0xff]).unwrap();
        let err = load_file(&binary, &mut Keys::new(None))
            .err()
            .expect("binary should fail")
            .to_string();
        assert!(err.ends_with("(it holds binary data)"), "{err}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_windows_1252_file_opens_and_asks_before_losing_a_character() {
        let dir = temp_dir("encoding");
        let log = dir.join("log.txt");
        std::fs::write(
            &log,
            b"\xa6 \x95 MobaXterm Personal Edition v25.3 \x95 \xa6\r\n",
        )
        .unwrap();
        let mut keys = Keys::new(Some(dir.join("key.txt")));
        let mut buffer = load_file(&log, &mut keys).unwrap();
        assert_eq!(buffer.encoding(), Encoding::Windows1252);
        assert!(buffer.text().starts_with("¦ • MobaXterm"));
        assert_eq!(utf8_needed(&buffer, None), None, "it all fits");
        buffer.move_document_end();
        buffer.insert("中");
        let question = utf8_needed(&buffer, None).unwrap();
        assert_eq!(
            question,
            Utf8Question {
                path: None,
                ch: '中'
            }
        );
        assert_eq!(
            utf8_question_line(&question, &buffer),
            "Windows-1252 can't hold “中”. Save the file as UTF-8 instead? (y/n)"
        );
        let other = dir.join("copy.txt");
        assert_eq!(
            utf8_needed(&buffer, Some(&other)).map(|q| q.path),
            Some(Some(other))
        );
        assert_eq!(
            utf8_needed(&buffer, Some(&dir.join("copy.age"))),
            None,
            "encrypted, it is UTF-8 inside"
        );
        // A plain save would fail and leave the file as it was.
        assert!(save_to(&mut buffer, &log, &mut keys).starts_with("Save failed"));
        buffer.set_encoding(Encoding::Utf8);
        assert!(save_to(&mut buffer, &log, &mut keys).starts_with("Saved as"));
        assert!(std::fs::read_to_string(&log).unwrap().ends_with("\r\n中"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_age_name_saves_encrypted_and_opens_again_with_the_key() {
        let dir = temp_dir("age_save");
        let mut keys = Keys::new(Some(dir.join("key.txt")));
        let mut buffer = Buffer::new();
        buffer.insert("hola");
        let path = dir.join("nota.age");

        let msg = save_to(&mut buffer, &path, &mut keys);
        assert!(msg.starts_with("Saved encrypted as nota.age"), "{msg}");
        assert!(msg.contains("key.txt"), "{msg}");
        assert!(buffer.is_encrypted());
        let msg = save_to(&mut buffer, &dir.join("otra.age"), &mut keys);
        assert!(
            msg.starts_with("Saved as otra.age"),
            "the key exists: {msg}"
        );

        let opened = load_file(&path, &mut keys).expect("should open");
        assert_eq!(opened.text(), "hola");
        assert!(opened.is_encrypted());

        let err = load_file(&path, &mut Keys::new(Some(dir.join("none.txt"))))
            .err()
            .unwrap()
            .to_string();
        assert!(
            err.starts_with("Can't open nota.age: there is no key at"),
            "{err}"
        );
        let err = load_file(&path, &mut Keys::new(None))
            .err()
            .unwrap()
            .to_string();
        assert!(
            err.ends_with("no settings folder to keep a key in"),
            "{err}"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_password_file_saves_and_asks_for_its_password_to_open() {
        let dir = temp_dir("age_password");
        let keys = Keys::new(Some(dir.join("key.txt")));
        let mut buffer = Buffer::new();
        buffer.insert("hola");
        let path = dir.join("nota.age");

        assert!(buffer.asks_how_to_encrypt(&path, false));
        assert!(!buffer.asks_how_to_encrypt(&dir.join("nota.txt"), false));
        let msg = save_with_password(&mut buffer, &path, "pw", &keys);
        assert_eq!(msg, "Saved nota.age encrypted with a password");
        assert!(buffer.has_password());
        assert!(!dir.join("key.txt").exists(), "no key needed");
        // With its password, no more questions: not on Ctrl+S, nor on
        // Save as to another .age name.
        assert!(!buffer.asks_how_to_encrypt(&path, true));
        assert!(!buffer.asks_how_to_encrypt(&dir.join("otra.age"), false));

        let mut keys = keys;
        assert_eq!(
            load_file(&path, &mut keys).err(),
            Some(LoadError::NeedsPassword)
        );
        assert_eq!(
            LoadError::NeedsPassword.to_string(),
            "it needs its password"
        );
        let wrong = Buffer::open_with_password(&path, "nope").err().unwrap();
        assert_eq!(error_text(&wrong, &keys), "wrong password");
        let opened = Buffer::open_with_password(&path, "pw").unwrap();
        assert_eq!(opened.text(), "hola");

        let failed = save_with_password(&mut buffer, &dir.join("no/such/x.age"), "pw", &keys);
        assert!(failed.starts_with("Save failed:"), "{failed}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn age_names_ask_how_to_encrypt_unless_already_decided() {
        let dir = temp_dir("age_choice");
        let mut keys = Keys::new(Some(dir.join("key.txt")));
        let path = dir.join("nueva.age");
        // `aued nueva.age` for a file not there yet: Ctrl+S asks too, so
        // it never lands unencrypted under an .age name.
        let new = load_file(&path, &mut keys).unwrap();
        assert!(new.asks_how_to_encrypt(&path, true));
        assert!(new.asks_how_to_encrypt(&dir.join("NUEVA.AGE"), false));

        // Encrypted to the key: Ctrl+S keeps it; Save as may switch.
        let mut keyed = Buffer::new();
        save_to(&mut keyed, &path, &mut keys);
        assert!(keyed.is_encrypted());
        assert!(!keyed.asks_how_to_encrypt(&path, true));
        assert!(keyed.asks_how_to_encrypt(&dir.join("otra.age"), false));
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn enter() -> crossterm::event::KeyEvent {
        crossterm::event::KeyEvent::new(KeyCode::Enter, KeyModifiers::NONE)
    }

    const KEY_PASSWORD: &str = "x7#Kq9!mPz2w";

    #[test]
    fn alt_p_copies_the_full_path_or_the_folder() {
        let dir = temp_dir("path_to_copy");
        let mut buffer = Buffer::new();
        assert_eq!(path_to_copy(&buffer, false), None, "not saved yet");
        assert_eq!(path_to_copy(&buffer, true), None);
        let file = dir.join("notas.txt");
        buffer.insert("hola");
        buffer.save_as(&file).unwrap();
        assert_eq!(
            path_to_copy(&buffer, false).as_deref(),
            Some(file.to_str().unwrap())
        );
        assert_eq!(
            path_to_copy(&buffer, true).as_deref(),
            Some(dir.to_str().unwrap())
        );
        assert_eq!(
            tf("path-copied", &[("path", "/x/notas.txt")]),
            "Copied: /x/notas.txt"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_key_backup_is_offered_its_name_and_needs_a_key() {
        let dir = temp_dir("key_backup_start");
        let mut keys = Keys::new(Some(dir.join("key.txt")));
        let mut buffer = Buffer::new();
        buffer.insert("hola");
        buffer.save_as(dir.join("notas.txt")).unwrap();

        let mut browser = None;
        assert_eq!(
            start_key_backup(&buffer, &mut keys, &mut browser),
            "There's no key yet: it's made the first time you save a file with My key."
        );
        assert!(browser.is_none());

        save_to(&mut Buffer::new(), &dir.join("x.age"), &mut keys);
        start_key_backup(&buffer, &mut keys, &mut browser);
        let b = browser.as_mut().expect("the save browser");
        assert_eq!(b.key_use(), Some(KeyUse::BackUp));
        assert!(!b.encrypts());
        assert_eq!(
            b.handle_key(enter()),
            Action::Save(dir.join("aued-key-backup.age"))
        );
        let mut open = None;
        start_key_restore(&buffer, &mut open);
        assert_eq!(open.unwrap().key_use(), Some(KeyUse::Restore));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_key_backup_restores_on_a_new_computer() {
        let dir = temp_dir("key_backup_restore");
        let old = dir.join("old");
        let new = dir.join("new");
        std::fs::create_dir_all(&new).unwrap();
        let mut keys = Keys::new(Some(old.join("key.txt")));
        let mut buffer = Buffer::new();
        buffer.insert("secreto");
        let file = dir.join("nota.age");
        save_to(&mut buffer, &file, &mut keys);

        let backup = dir.join("aued-key-backup.age");
        let msg = back_up_key(&mut keys, &backup, KEY_PASSWORD);
        assert!(
            msg.starts_with("Key backed up to aued-key-backup.age"),
            "{msg}"
        );
        let written = std::fs::read(&backup).unwrap();
        assert!(!String::from_utf8_lossy(&written).contains("AGE-SECRET-KEY"));

        // The new computer has no key: the file can't be opened yet.
        let mut fresh = Keys::new(Some(new.join("key.txt")));
        assert!(load_file(&file, &mut fresh).is_err());
        assert_eq!(
            restore_key(&mut fresh, &backup, None, false),
            RestoreStep::AskPassword
        );
        assert_eq!(
            restore_key(&mut fresh, &backup, Some("wrong one"), false),
            RestoreStep::WrongPassword
        );
        assert_eq!(
            restore_key(&mut fresh, &backup, Some(KEY_PASSWORD), false),
            RestoreStep::Done("Key restored: the files encrypted with it open again.".into())
        );
        assert_eq!(load_file(&file, &mut fresh).unwrap().text(), "secreto");
        assert_eq!(
            restore_key(&mut fresh, &backup, Some(KEY_PASSWORD), false),
            RestoreStep::Done("That is already your key.".into())
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn restoring_a_different_key_asks_and_keeps_the_old_one() {
        let dir = temp_dir("key_replace");
        let mut mine = Keys::new(Some(dir.join("a").join("key.txt")));
        let mut theirs = Keys::new(Some(dir.join("b").join("key.txt")));
        for keys in [&mut mine, &mut theirs] {
            save_to(&mut Buffer::new(), &dir.join("x.age"), keys);
        }
        // A plain key file, as age-keygen makes, restores too.
        let plain = dir.join("b").join("key.txt");
        assert_eq!(
            restore_key(&mut mine, &plain, None, false),
            RestoreStep::AskReplace
        );
        assert_eq!(
            restore_key(&mut mine, &plain, None, true),
            RestoreStep::Done("Key restored. The previous one was kept as key-old.txt.".into())
        );
        assert!(dir.join("a").join("key-old.txt").exists());
        assert_eq!(
            std::fs::read(dir.join("a").join("key.txt")).unwrap(),
            std::fs::read(&plain).unwrap()
        );

        let note = dir.join("notas.txt");
        std::fs::write(&note, "hola").unwrap();
        assert_eq!(
            restore_key(&mut mine, &note, None, false),
            RestoreStep::Done("notas.txt is not a key or a key backup.".into())
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_key_place_and_the_offer_to_back_it_up() {
        let dir = temp_dir("key_place");
        let path = dir.join("key.txt");
        let mut keys = Keys::new(Some(path.clone()));
        let (message, copy) = key_place(&mut keys);
        assert!(message.starts_with("There's no key yet."), "{message}");
        assert_eq!(copy.as_deref(), Some(path.to_str().unwrap()));
        assert_eq!(
            key_place(&mut Keys::new(None)),
            (
                "there is no settings folder to keep a key in".to_string(),
                None
            )
        );

        // No offer where no key was made.
        assert_eq!(offer_backup(false, &mut keys, "Saved"), None);
        let message = save_to(&mut Buffer::new(), &dir.join("x.age"), &mut keys);
        let offer = offer_backup(false, &mut keys, &message).expect("just made");
        assert!(
            key_question_line(&offer).ends_with("Back it up now? (y/n)"),
            "{offer:?}"
        );
        assert_eq!(
            offer_backup(true, &mut keys, &message),
            None,
            "it was there"
        );
        let (message, _) = key_place(&mut keys);
        assert_eq!(message, format!("Your key is {}", path.display()));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn alt_s_offers_the_name_with_age_and_always_asks() {
        let dir = temp_dir("save_encrypted");
        let plain = dir.join("notas.txt");
        let mut buffer = Buffer::new();
        buffer.insert("hola");
        buffer.save_as(&plain).unwrap();

        let mut browser = None;
        start_save_encrypted(&buffer, &mut browser);
        let b = browser.as_mut().expect("the save browser");
        assert!(b.encrypts());
        assert_eq!(
            b.handle_key(crossterm::event::KeyEvent::new(
                KeyCode::Enter,
                KeyModifiers::NONE
            )),
            Action::Save(dir.join("notas.txt.age")),
            "its name, with .age"
        );
        // An untitled buffer: no name offered, still Save encrypted's.
        let mut untitled = None;
        start_save_encrypted(&Buffer::new(), &mut untitled);
        assert!(untitled.is_some_and(|b| b.encrypts()));
        let mut other = None;
        open_browser(Mode::Save, &buffer, &mut other);
        assert!(!other.unwrap().encrypts(), "plain Save as");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn saving_encrypted_tells_the_plain_file_stays_and_can_switch() {
        let dir = temp_dir("plain_left");
        let mut keys = Keys::new(Some(dir.join("key.txt")));
        let plain = dir.join("notas.txt");
        let mut buffer = Buffer::new();
        buffer.insert("hola");
        buffer.save_as(&plain).unwrap();

        let hidden = dir.join("oculta.age");
        assert_eq!(
            save_with_password(&mut buffer, &hidden, "pw", &keys),
            "Saved encrypted as oculta.age; notas.txt is still on disk, unencrypted"
        );
        assert!(buffer.has_password() && plain.is_file());
        // Already encrypted: no note; the key replaces the password.
        let msg = save_with_key(&mut buffer, &hidden, &mut keys);
        assert!(msg.starts_with("Saved encrypted as oculta.age"), "{msg}");
        assert!(msg.contains("key.txt"), "the key was made: {msg}");
        assert!(buffer.is_encrypted() && !buffer.has_password());
        assert!(!crypt::is_password_file(&std::fs::read(&hidden).unwrap()));
        assert_eq!(
            save_with_key(&mut buffer, &dir.join("otra.age"), &mut keys),
            "Saved as otra.age"
        );

        // A plain file with the key made already: the note.
        let mut again = Buffer::new();
        again.insert("adiós");
        again.save_as(&plain).unwrap();
        assert_eq!(
            save_with_key(&mut again, &dir.join("b.age"), &mut keys),
            "Saved encrypted as b.age; notas.txt is still on disk, unencrypted"
        );
        // Never saved there (a new file named on the command line): none.
        let new = Buffer::new_with_path(dir.join("nueva.txt"));
        assert_eq!(plain_left(&new, &dir.join("nueva.txt.age")), None);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn truncate_path_measures_screen_width() {
        let result = truncate_path("/文档/你好世界.txt", 10);
        assert_eq!(result, "…世界.txt", "1 + 8 columns; 好 would need 2 more");
        assert!(result.width() <= 10);
        assert_eq!(truncate_path("/文档/你好.txt", 20), "/文档/你好.txt");
    }

    #[test]
    fn truncate_path_handles_a_tiny_width() {
        let result = truncate_path("archivo_con_nombre_largo.txt", 1);
        assert_eq!(result.chars().count(), 1);
    }
}
