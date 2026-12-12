use std::env;
use std::io;
use std::path::Path;

use aued_core::Buffer;
use crossterm::event::{self, Event, KeyCode, KeyEventKind, KeyModifiers};
use ratatui::layout::{Constraint, Layout};
use ratatui::widgets::Paragraph;
use ratatui::DefaultTerminal;

fn main() -> io::Result<()> {
    let mut args = env::args();
    let program = args.next().unwrap_or_else(|| "aued".to_string());
    let Some(file_arg) = args.next() else {
        eprintln!("Usage: {program} <file>");
        std::process::exit(1);
    };

    let mut buffer = if Path::new(&file_arg).exists() {
        Buffer::open(&file_arg)?
    } else {
        Buffer::new_with_path(&file_arg)
    };

    let mut terminal = ratatui::try_init()?;
    let result = run(&mut terminal, &mut buffer);
    ratatui::try_restore()?;
    result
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

fn run(terminal: &mut DefaultTerminal, buffer: &mut Buffer) -> io::Result<()> {
    let mut status = String::new();
    let mut confirm_quit = false;
    let mut goto_input: Option<String> = None;
    let mut scroll: u16 = 0;

    loop {
        terminal.draw(|frame| {
            let area = frame.area();
            let chunks = Layout::vertical([Constraint::Min(1), Constraint::Length(1)]).split(area);
            let text_area = chunks[0];
            let status_area = chunks[1];

            let total_lines = buffer.len_lines();
            let gutter_width = total_lines.to_string().len().max(1);
            let content_width = (text_area.width as usize)
                .saturating_sub(gutter_width + 1)
                .max(1);

            // Wrap every line and remember where each one's visual rows
            // start, so the cursor's logical (line, col) can be mapped to
            // a visual row/col below.
            let mut line_start_row = Vec::with_capacity(total_lines);
            let mut visual_rows: Vec<(Option<usize>, String)> = Vec::new();
            for line_idx in 0..total_lines {
                line_start_row.push(visual_rows.len());
                let text = buffer.line_text(line_idx);
                for (i, chunk) in wrap_chars(&text, content_width).into_iter().enumerate() {
                    let label = if i == 0 { Some(line_idx + 1) } else { None };
                    visual_rows.push((label, chunk));
                }
            }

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

            let visible_text = visual_rows
                .iter()
                .skip(scroll as usize)
                .take(height)
                .map(|(label, content)| {
                    let number = match label {
                        Some(n) => format!("{n:>gutter_width$}"),
                        None => " ".repeat(gutter_width),
                    };
                    format!("{number} {content}")
                })
                .collect::<Vec<_>>()
                .join("\n");
            frame.render_widget(Paragraph::new(visible_text), text_area);

            let path_display = buffer
                .path()
                .map(|p| p.display().to_string())
                .unwrap_or_else(|| "[No Name]".to_string());
            let dirty_marker = if buffer.is_dirty() { "*" } else { "" };
            let status_line = if confirm_quit {
                "Unsaved changes. Quit anyway? (y/n)".to_string()
            } else if let Some(input) = &goto_input {
                format!("Go to line: {input}")
            } else if !status.is_empty() {
                status.clone()
            } else {
                format!("{path_display}{dirty_marker}  Ctrl+S save  Ctrl+Q quit  Ctrl+G go to line")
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

        let Event::Key(key) = event::read()? else {
            continue;
        };
        if key.kind != KeyEventKind::Press {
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

        match key.code {
            KeyCode::Char(c) if key.modifiers.contains(KeyModifiers::CONTROL) => match c {
                's' | 'S' => {
                    status = match buffer.save() {
                        Ok(()) => "Saved".to_string(),
                        Err(e) => format!("Save failed: {e}"),
                    };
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
                _ => {}
            },
            KeyCode::Char('m' | 'M') if key.modifiers.contains(KeyModifiers::ALT) => {
                buffer.move_line_middle();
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
