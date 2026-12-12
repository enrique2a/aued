use std::env;
use std::io::{self, Write};
use std::path::{Path, PathBuf};

use aued_core::Buffer;
use crossterm::event::{
    self, DisableBracketedPaste, EnableBracketedPaste, Event, KeyCode, KeyEventKind, KeyModifiers,
};
use crossterm::execute;
use ratatui::layout::{Constraint, Layout};
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::Paragraph;
use ratatui::DefaultTerminal;

const HELP_TEXT: &str = "\
Ctrl+S          Save (asks for a file name if the document is untitled)
Ctrl+O          Open a file (asks first if there are unsaved changes)
Ctrl+Z          Undo (a word at a time when typing)
Ctrl+Y          Redo
Ctrl+Q          Quit (asks if there are unsaved changes)
Ctrl+G          Go to line
Arrows          Move cursor
Home / End      Start / end of line
Ctrl+Home / End Start / end of document
Alt+M           Middle of line
F8 / Ctrl+K     Mark start / cancel mark
Ctrl+C          Copy from mark to cursor, clears the mark
Ctrl+V          Paste
Alt+W           Copy current/next word
Alt+L           Copy current line
Alt+Up / Down   Copy previous / next line
Ctrl+F          Find (highlights matches, ignores case/accents)
Ctrl+R          Find and replace (Tab switches field, Enter replaces
                and advances, Ctrl+A replaces all as one undo step)
Ctrl+L          Toggle read-only mode
F10 / Ctrl+H    This help

Esc to close this help";

fn main() -> io::Result<()> {
    let mut read_only = false;
    let mut file_arg: Option<String> = None;
    let mut args = env::args();
    let program = args.next().unwrap_or_else(|| "aued".to_string());
    for arg in args {
        match arg.as_str() {
            "-r" | "--read-only" => read_only = true,
            _ => {
                if file_arg.is_none() {
                    file_arg = Some(arg);
                }
            }
        }
    }
    let mut buffer = match file_arg {
        None => Buffer::new(),
        Some(file_arg) => load_file(Path::new(&file_arg)).unwrap_or_else(|msg| {
            eprintln!("{program}: {msg}");
            std::process::exit(1);
        }),
    };

    let mut terminal = ratatui::try_init()?;
    execute!(io::stdout(), EnableBracketedPaste)?;
    let result = run(&mut terminal, &mut buffer, read_only);
    let _ = execute!(io::stdout(), DisableBracketedPaste);
    ratatui::try_restore()?;
    result
}

/// What to do with the file name typed into the "Save as" prompt.
#[derive(Debug, PartialEq)]
enum SaveTarget {
    /// Nothing usable was typed; keep the prompt open.
    Empty,
    /// The path names a directory, which can't be overwritten with text.
    Directory(PathBuf),
    /// A file already exists there; ask before overwriting it.
    ConfirmOverwrite(PathBuf),
    /// Nothing is there yet; save directly.
    Save(PathBuf),
}

/// Decides what the "Save as" prompt should do with `input`. Surrounding
/// whitespace is ignored, since a stray space is easy to type on a phone.
fn check_save_target(input: &str) -> SaveTarget {
    let name = input.trim();
    if name.is_empty() {
        return SaveTarget::Empty;
    }
    let path = PathBuf::from(name);
    if path.is_dir() {
        SaveTarget::Directory(path)
    } else if path.exists() {
        SaveTarget::ConfirmOverwrite(path)
    } else {
        SaveTarget::Save(path)
    }
}

/// Saves `buffer` to `path` and returns the status-bar message.
fn save_to(buffer: &mut Buffer, path: &Path) -> String {
    match buffer.save_as(path) {
        Ok(()) => format!("Saved as {}", path.display()),
        Err(e) => format!("Save failed: {e}"),
    }
}

/// Loads `path` into a fresh buffer for the "Open" prompt and the command
/// line. A path that doesn't exist yet gives an empty buffer that will be
/// created there on the first save. Errors come back as a status message.
fn load_file(path: &Path) -> Result<Buffer, String> {
    if path.is_dir() {
        return Err(format!("{} is a folder", path.display()));
    }
    if !path.exists() {
        return Ok(Buffer::new_with_path(path));
    }
    Buffer::open(path).map_err(|e| match e.kind() {
        io::ErrorKind::InvalidData => {
            format!("Can't open {}: not a UTF-8 text file", path.display())
        }
        _ => format!("Can't open {}: {e}", path.display()),
    })
}

/// Truncates `path` (keeping its end) to fit in `max_width` columns, so the
/// status bar's fixed hints never get pushed off-screen by a long path.
fn truncate_path(path: &str, max_width: usize) -> String {
    let max_width = max_width.max(1);
    if path.chars().count() <= max_width {
        return path.to_string();
    }
    let chars: Vec<char> = path.chars().collect();
    let keep = max_width.saturating_sub(1).min(chars.len());
    let start = chars.len() - keep;
    format!("…{}", chars[start..].iter().collect::<String>())
}

/// Splits `text` into chunks of at most `width` chars each (a hard wrap,
/// with no inserted spaces — see CLAUDE.md on Chinese line wrap). Always
/// returns at least one chunk, even for empty text.
fn wrap_chars(text: &str, width: usize) -> Vec<String> {
    if width == 0 || text.is_empty() {
        return vec![text.to_string()];
    }
    text.chars()
        .collect::<Vec<_>>()
        .chunks(width)
        .map(|chunk| chunk.iter().collect())
        .collect()
}

const BASE64_ALPHABET: &[u8; 64] =
    b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Standard base64 encoding (with `=` padding), used for OSC 52.
fn base64_encode(data: &[u8]) -> String {
    let mut out = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let b0 = chunk[0];
        let b1 = chunk.get(1).copied().unwrap_or(0);
        let b2 = chunk.get(2).copied().unwrap_or(0);
        let n = (u32::from(b0) << 16) | (u32::from(b1) << 8) | u32::from(b2);
        out.push(BASE64_ALPHABET[(n >> 18 & 0x3F) as usize] as char);
        out.push(BASE64_ALPHABET[(n >> 12 & 0x3F) as usize] as char);
        out.push(if chunk.len() > 1 {
            BASE64_ALPHABET[(n >> 6 & 0x3F) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            BASE64_ALPHABET[(n & 0x3F) as usize] as char
        } else {
            '='
        });
    }
    out
}

/// Pushes `text` to the system clipboard via OSC 52, which terminals that
/// support it (and SSH clients that forward it) apply on the user's local
/// machine even when aued is running on a remote host.
fn write_osc52(text: &str) -> io::Result<()> {
    let encoded = base64_encode(text.as_bytes());
    let mut stdout = io::stdout();
    write!(stdout, "\x1b]52;c;{encoded}\x07")?;
    stdout.flush()
}

/// One visual (post-wrap) row: its line-number label (only on a line's
/// first row), its text, and the absolute char offset `text` starts at.
struct VisualRow {
    label: Option<usize>,
    text: String,
    abs_start: usize,
}

fn build_visual_rows(buffer: &Buffer, content_width: usize) -> (Vec<usize>, Vec<VisualRow>) {
    let total_lines = buffer.len_lines();
    let mut line_start_row = Vec::with_capacity(total_lines);
    let mut rows = Vec::new();
    for line_idx in 0..total_lines {
        line_start_row.push(rows.len());
        let text = buffer.line_text(line_idx);
        let line_abs_start = buffer.line_start_char(line_idx);
        for (i, chunk) in wrap_chars(&text, content_width).into_iter().enumerate() {
            rows.push(VisualRow {
                label: if i == 0 { Some(line_idx + 1) } else { None },
                abs_start: line_abs_start + i * content_width,
                text: chunk,
            });
        }
    }
    (line_start_row, rows)
}

/// Renders one visual row as gutter + content, splitting the content into
/// styled spans according to `highlight`, which maps an absolute char
/// position to the style it should render with (`None` for no style).
fn render_row(
    row: &VisualRow,
    gutter_width: usize,
    highlight: &dyn Fn(usize) -> Option<Style>,
) -> Line<'static> {
    let number = match row.label {
        Some(n) => format!("{n:>gutter_width$}"),
        None => " ".repeat(gutter_width),
    };
    let mut spans = vec![Span::raw(format!("{number} "))];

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

fn run(terminal: &mut DefaultTerminal, buffer: &mut Buffer, mut read_only: bool) -> io::Result<()> {
    let mut status = String::new();
    let mut confirm_quit = false;
    let mut goto_input: Option<String> = None;
    let mut save_as_input: Option<String> = None;
    let mut confirm_overwrite: Option<PathBuf> = None;
    let mut open_input: Option<String> = None;
    let mut confirm_discard = false;
    let mut help_visible = false;
    let mut clipboard = String::new();
    let mut search: Option<SearchState> = None;
    let mut scroll: u16 = 0;

    loop {
        terminal.draw(|frame| {
            let area = frame.area();
            let chunks = Layout::vertical([Constraint::Min(1), Constraint::Length(1)]).split(area);
            let text_area = chunks[0];
            let status_area = chunks[1];

            if help_visible {
                frame.render_widget(Paragraph::new(HELP_TEXT), text_area);
                frame.render_widget(Paragraph::new("F10 / Ctrl+H or Esc to close"), status_area);
                return;
            }

            let gutter_width = buffer.len_lines().to_string().len().max(1);
            let content_width = (text_area.width as usize)
                .saturating_sub(gutter_width + 1)
                .max(1);

            let (line_start_row, visual_rows) = build_visual_rows(buffer, content_width);

            let (cur_line, cur_col) = buffer.cursor_line_col();
            let line_rows = line_start_row
                .get(cur_line + 1)
                .copied()
                .unwrap_or(visual_rows.len())
                - line_start_row[cur_line];
            let row_in_line = (cur_col / content_width).min(line_rows.saturating_sub(1));
            let col_in_row = cur_col - row_in_line * content_width;
            let cursor_visual_row = line_start_row[cur_line] + row_in_line;

            let height = text_area.height as usize;
            if height > 0 {
                if cursor_visual_row < scroll as usize {
                    scroll = cursor_visual_row as u16;
                } else if cursor_visual_row >= scroll as usize + height {
                    scroll = (cursor_visual_row + 1 - height) as u16;
                }
            }

            let selection = buffer.selection_range();
            let highlight = |abs: usize| -> Option<Style> {
                if let Some(s) = &search {
                    if !s.matches.is_empty() {
                        let (cs, ce) = s.matches[s.current];
                        if abs >= cs && abs < ce {
                            return Some(Style::new().add_modifier(Modifier::REVERSED));
                        }
                        if s.matches.iter().any(|&(ms, me)| abs >= ms && abs < me) {
                            return Some(Style::new().add_modifier(Modifier::UNDERLINED));
                        }
                    }
                    None
                } else {
                    let (sel_start, sel_end) = selection?;
                    (abs >= sel_start && abs < sel_end)
                        .then(|| Style::new().add_modifier(Modifier::REVERSED))
                }
            };
            let lines: Vec<Line> = visual_rows
                .iter()
                .skip(scroll as usize)
                .take(height)
                .map(|row| render_row(row, gutter_width, &highlight))
                .collect();
            frame.render_widget(Paragraph::new(lines), text_area);

            let dirty_marker = if buffer.is_dirty() { "*" } else { "" };
            let readonly_tag = if read_only { " [READ-ONLY]" } else { "" };
            let status_line = if confirm_quit {
                "Unsaved changes. Quit anyway? (y/n)".to_string()
            } else if confirm_discard {
                "Unsaved changes. Discard them and open another file? (y/n)".to_string()
            } else if let Some(input) = &open_input {
                if status.is_empty() {
                    format!("Open: {input}  [Enter open, Esc cancel]")
                } else {
                    format!("Open: {input}  {status}")
                }
            } else if let Some(path) = &confirm_overwrite {
                format!("{} exists. Overwrite? (y/n)", path.display())
            } else if let Some(input) = &save_as_input {
                if status.is_empty() {
                    format!("Save as: {input}  [Enter save, Esc cancel]")
                } else {
                    format!("Save as: {input}  {status}")
                }
            } else if let Some(input) = &goto_input {
                format!("Go to line: {input}")
            } else if let Some(s) = &search {
                if status.starts_with("Read-only") {
                    status.clone()
                } else {
                    // A message from the last action (e.g. "Replaced 3")
                    // takes the counter's place until the next keystroke.
                    let counter = if !status.is_empty() {
                        status.clone()
                    } else if s.matches.is_empty() {
                        "No matches".to_string()
                    } else {
                        format!("{}/{}", s.current + 1, s.matches.len())
                    };
                    if s.is_replace {
                        let (find_marker, replace_marker) =
                            if s.editing_replacement { ("", "> ") } else { ("> ", "") };
                        format!(
                            "{find_marker}Find: {}  {replace_marker}Replace: {}  {counter}  [Tab switch, Enter replace+next, Ctrl+A all, Esc cancel]",
                            s.query, s.replacement
                        )
                    } else {
                        format!("Find: {}  {counter}  [Enter next, Esc cancel]", s.query)
                    }
                }
            } else if !status.is_empty() {
                if status.starts_with("Read-only") {
                    status.clone()
                } else {
                    format!("{status}{readonly_tag}")
                }
            } else if buffer.mark().is_some() {
                format!("-- MARK --  Ctrl+C copy  F8/Ctrl+K cancel{readonly_tag}  F10/Ctrl+H help")
            } else {
                let suffix = format!("{dirty_marker}{readonly_tag}  F10/Ctrl+H help");
                let available = (status_area.width as usize)
                    .saturating_sub(suffix.chars().count())
                    .max(4);
                let path_display = buffer
                    .path()
                    .map(|p| truncate_path(&p.display().to_string(), available))
                    .unwrap_or_else(|| "[Untitled]".to_string());
                format!("{path_display}{suffix}")
            };
            frame.render_widget(Paragraph::new(status_line), status_area);

            // NOTE: assumes one terminal column per char; double-width CJK
            // columns are handled in a later stage, per CLAUDE.md.
            let cursor_x = (text_area.x + gutter_width as u16 + 1 + col_in_row as u16)
                .min(text_area.right().saturating_sub(1));
            let cursor_y = (text_area.y + (cursor_visual_row - scroll as usize) as u16)
                .min(text_area.bottom().saturating_sub(1));
            frame.set_cursor_position((cursor_x, cursor_y));
        })?;

        let key = match event::read()? {
            Event::Key(k) if k.kind == KeyEventKind::Press => k,
            Event::Paste(text) if save_as_input.is_some() || open_input.is_some() => {
                if let Some(input) = save_as_input.as_mut().or(open_input.as_mut()) {
                    input.extend(text.chars().filter(|c| !c.is_control()));
                }
                continue;
            }
            Event::Paste(text) => {
                if read_only {
                    status = "Read-only — Ctrl+L to unlock".to_string();
                } else {
                    buffer.insert(&text);
                    status.clear();
                }
                continue;
            }
            _ => continue,
        };

        if help_visible {
            if matches!(key.code, KeyCode::F(10) | KeyCode::Esc)
                || matches!(key.code, KeyCode::Char('h' | 'H') if key.modifiers.contains(KeyModifiers::CONTROL))
            {
                help_visible = false;
            }
            continue;
        }

        if confirm_quit {
            match key.code {
                KeyCode::Char('y' | 'Y') => return Ok(()),
                _ => {
                    confirm_quit = false;
                    status.clear();
                }
            }
            continue;
        }

        if confirm_discard {
            confirm_discard = false;
            if matches!(key.code, KeyCode::Char('y' | 'Y')) {
                open_input = Some(String::new());
                status.clear();
            } else {
                status = "Kept the current file".to_string();
            }
            continue;
        }

        if let Some(input) = open_input.as_mut() {
            match key.code {
                KeyCode::Esc => {
                    open_input = None;
                    status.clear();
                }
                KeyCode::Enter => {
                    let name = input.trim();
                    if name.is_empty() {
                        status = "Type a file name".to_string();
                    } else {
                        match load_file(Path::new(name)) {
                            Ok(new_buffer) => {
                                *buffer = new_buffer;
                                status = if buffer.path().is_some_and(|p| p.exists()) {
                                    format!("Opened {name}")
                                } else {
                                    format!("New file {name}")
                                };
                                open_input = None;
                                search = None;
                                goto_input = None;
                                scroll = 0;
                            }
                            // Keep the prompt open so the name can be fixed.
                            Err(msg) => status = msg,
                        }
                    }
                }
                KeyCode::Backspace => {
                    input.pop();
                    status.clear();
                }
                KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => {}
                KeyCode::Char(c) => {
                    input.push(c);
                    status.clear();
                }
                _ => {}
            }
            continue;
        }

        if let Some(path) = confirm_overwrite.take() {
            status = match key.code {
                KeyCode::Char('y' | 'Y') => save_to(buffer, &path),
                _ => "Not saved".to_string(),
            };
            continue;
        }

        if let Some(input) = save_as_input.as_mut() {
            match key.code {
                KeyCode::Esc => {
                    save_as_input = None;
                    status = "Not saved".to_string();
                }
                KeyCode::Enter => match check_save_target(input) {
                    SaveTarget::Empty => status = "Type a file name".to_string(),
                    SaveTarget::Directory(path) => {
                        status = format!("{} is a folder", path.display());
                    }
                    SaveTarget::ConfirmOverwrite(path) => {
                        save_as_input = None;
                        status.clear();
                        confirm_overwrite = Some(path);
                    }
                    SaveTarget::Save(path) => {
                        status = save_to(buffer, &path);
                        // Keep the prompt open on failure so the name can be fixed.
                        if buffer.path() == Some(path.as_path()) {
                            save_as_input = None;
                        }
                    }
                },
                KeyCode::Backspace => {
                    input.pop();
                    status.clear();
                }
                KeyCode::Char(_) if key.modifiers.contains(KeyModifiers::CONTROL) => {}
                KeyCode::Char(c) => {
                    input.push(c);
                    status.clear();
                }
                _ => {}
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
                        status = "Read-only — Ctrl+L to unlock".to_string();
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
                        0 => "No matches to replace".to_string(),
                        1 => "Replaced 1".to_string(),
                        n => format!("Replaced {n}"),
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

        match key.code {
            KeyCode::F(10) => help_visible = true,
            KeyCode::F(8) => buffer.toggle_mark(),
            KeyCode::Char(c) if key.modifiers.contains(KeyModifiers::CONTROL) => match c {
                's' | 'S' if buffer.path().is_none() => {
                    save_as_input = Some(String::new());
                    status.clear();
                }
                's' | 'S' => {
                    status = match buffer.save() {
                        Ok(()) => "Saved".to_string(),
                        Err(e) => format!("Save failed: {e}"),
                    };
                }
                'z' | 'Z' | 'y' | 'Y' if read_only => {
                    status = "Read-only — Ctrl+L to unlock".to_string();
                }
                'z' | 'Z' => {
                    status = if buffer.undo() {
                        String::new()
                    } else {
                        "Nothing to undo".to_string()
                    };
                }
                'y' | 'Y' => {
                    status = if buffer.redo() {
                        String::new()
                    } else {
                        "Nothing to redo".to_string()
                    };
                }
                'o' | 'O' => {
                    if buffer.is_dirty() {
                        confirm_discard = true;
                    } else {
                        open_input = Some(String::new());
                    }
                    status.clear();
                }
                'q' | 'Q' => {
                    if buffer.is_dirty() {
                        confirm_quit = true;
                    } else {
                        return Ok(());
                    }
                }
                'g' | 'G' => {
                    goto_input = Some(String::new());
                    status.clear();
                }
                'c' | 'C' => {
                    if let Some(text) = buffer.selected_text() {
                        buffer.clear_mark();
                        status = match write_osc52(&text) {
                            Ok(()) => "Copied".to_string(),
                            Err(e) => format!("Copied (OSC 52 failed: {e})"),
                        };
                        clipboard = text;
                    } else {
                        status = "Nothing marked (press F8/Ctrl+K to mark)".to_string();
                    }
                }
                'v' | 'V' if read_only => {
                    status = "Read-only — Ctrl+L to unlock".to_string();
                }
                'v' | 'V' if !clipboard.is_empty() => {
                    buffer.insert(&clipboard);
                    status.clear();
                }
                'l' | 'L' => {
                    read_only = !read_only;
                    status = if read_only {
                        "Read-only mode".to_string()
                    } else {
                        "Editing enabled".to_string()
                    };
                }
                'h' | 'H' => help_visible = true,
                'k' | 'K' => buffer.toggle_mark(),
                'f' | 'F' => {
                    search = Some(SearchState::new(false));
                    status.clear();
                }
                'r' | 'R' => {
                    if read_only {
                        status = "Read-only — Ctrl+L to unlock".to_string();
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
            KeyCode::Char('m' | 'M') if key.modifiers.contains(KeyModifiers::ALT) => {
                buffer.move_line_middle();
            }
            KeyCode::Char('w' | 'W') if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(word) = buffer.copy_word() {
                    status = match write_osc52(&word) {
                        Ok(()) => "Copied word".to_string(),
                        Err(e) => format!("Copied word (OSC 52 failed: {e})"),
                    };
                    clipboard = word;
                } else {
                    status = "No word to copy".to_string();
                }
            }
            KeyCode::Char('l' | 'L') if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(text) = buffer.copy_line(0) {
                    status = match write_osc52(&text) {
                        Ok(()) => "Copied line".to_string(),
                        Err(e) => format!("Copied line (OSC 52 failed: {e})"),
                    };
                    clipboard = text;
                }
            }
            KeyCode::Up if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(text) = buffer.copy_line(-1) {
                    status = match write_osc52(&text) {
                        Ok(()) => "Copied previous line".to_string(),
                        Err(e) => format!("Copied previous line (OSC 52 failed: {e})"),
                    };
                    clipboard = text;
                } else {
                    status = "No previous line".to_string();
                }
            }
            KeyCode::Down if key.modifiers.contains(KeyModifiers::ALT) => {
                if let Some(text) = buffer.copy_line(1) {
                    status = match write_osc52(&text) {
                        Ok(()) => "Copied next line".to_string(),
                        Err(e) => format!("Copied next line (OSC 52 failed: {e})"),
                    };
                    clipboard = text;
                } else {
                    status = "No next line".to_string();
                }
            }
            KeyCode::Char(_) | KeyCode::Enter | KeyCode::Backspace | KeyCode::Delete
                if read_only =>
            {
                status = "Read-only — Ctrl+L to unlock".to_string();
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
                buffer.delete_backward(1);
                status.clear();
            }
            KeyCode::Delete => {
                buffer.delete_forward(1);
                status.clear();
            }
            KeyCode::Left => buffer.move_left(1),
            KeyCode::Right => buffer.move_right(1),
            KeyCode::Up => buffer.move_up(),
            KeyCode::Down => buffer.move_down(),
            KeyCode::Home if key.modifiers.contains(KeyModifiers::CONTROL) => {
                buffer.move_document_start();
            }
            KeyCode::Home => buffer.move_line_start(),
            KeyCode::End if key.modifiers.contains(KeyModifiers::CONTROL) => {
                buffer.move_document_end();
            }
            KeyCode::End => buffer.move_line_end(),
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn base64_matches_known_vectors() {
        assert_eq!(base64_encode(b""), "");
        assert_eq!(base64_encode(b"f"), "Zg==");
        assert_eq!(base64_encode(b"fo"), "Zm8=");
        assert_eq!(base64_encode(b"foo"), "Zm9v");
        assert_eq!(base64_encode(b"hello world"), "aGVsbG8gd29ybGQ=");
    }

    #[test]
    fn wrap_chars_always_returns_at_least_one_chunk() {
        assert_eq!(wrap_chars("", 10), vec![""]);
        assert_eq!(wrap_chars("abc", 0), vec!["abc"]);
        assert_eq!(wrap_chars("abcde", 2), vec!["ab", "cd", "e"]);
        assert_eq!(wrap_chars("你好吗世界", 2), vec!["你好", "吗世", "界"]);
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

    #[test]
    fn save_target_rejects_blank_input() {
        assert_eq!(check_save_target(""), SaveTarget::Empty);
        assert_eq!(check_save_target("   "), SaveTarget::Empty);
    }

    #[test]
    fn save_target_new_file_saves_directly_and_trims_spaces() {
        let dir = temp_dir("new_file");
        let path = dir.join("notas ñ 你好.txt");
        let input = format!("  {}  ", path.display());
        assert_eq!(check_save_target(&input), SaveTarget::Save(path));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_target_existing_file_asks_to_overwrite() {
        let dir = temp_dir("existing");
        let path = dir.join("existing.txt");
        std::fs::write(&path, "old").unwrap();
        assert_eq!(
            check_save_target(&path.display().to_string()),
            SaveTarget::ConfirmOverwrite(path)
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_target_refuses_a_directory() {
        let dir = temp_dir("directory");
        assert_eq!(
            check_save_target(&dir.display().to_string()),
            SaveTarget::Directory(dir.clone())
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_to_adopts_the_path_or_reports_failure() {
        let dir = temp_dir("save_to");
        let mut buffer = Buffer::new();
        buffer.insert("hola");

        let bad = dir.join("missing_folder").join("x.txt");
        assert!(save_to(&mut buffer, &bad).starts_with("Save failed"));
        assert_eq!(buffer.path(), None);
        assert!(buffer.is_dirty());

        let good = dir.join("x.txt");
        assert!(save_to(&mut buffer, &good).starts_with("Saved as"));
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
        let mut buffer = load_file(&path).expect("should open");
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
        let buffer = load_file(&path).expect("missing file should give a new buffer");
        assert_eq!(buffer.text(), "");
        assert_eq!(buffer.path(), Some(path.as_path()));
        assert!(!path.exists(), "nothing is written until the first save");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn load_file_refuses_folders_and_binary_files() {
        let dir = temp_dir("load_errors");
        let err = load_file(&dir).err().expect("folder should fail");
        assert!(err.ends_with("is a folder"), "{err}");

        let binary = dir.join("image.bin");
        std::fs::write(&binary, [0xff, 0xfe, 0x00, 0x80]).unwrap();
        let err = load_file(&binary).err().expect("binary should fail");
        assert!(err.ends_with("not a UTF-8 text file"), "{err}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn truncate_path_handles_a_tiny_width() {
        let result = truncate_path("archivo_con_nombre_largo.txt", 1);
        assert_eq!(result.chars().count(), 1);
    }
}
