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

fn run(terminal: &mut DefaultTerminal, buffer: &mut Buffer) -> io::Result<()> {
    let mut status = String::new();
    let mut confirm_quit = false;
    let mut scroll: u16 = 0;

    loop {
        terminal.draw(|frame| {
            let area = frame.area();
            let chunks = Layout::vertical([Constraint::Min(1), Constraint::Length(1)]).split(area);
            let text_area = chunks[0];
            let status_area = chunks[1];

            let (line, col) = buffer.cursor_line_col();
            let height = text_area.height as usize;
            if height > 0 {
                if line < scroll as usize {
                    scroll = line as u16;
                } else if line >= scroll as usize + height {
                    scroll = (line + 1 - height) as u16;
                }
            }

            let paragraph = Paragraph::new(buffer.text()).scroll((scroll, 0));
            frame.render_widget(paragraph, text_area);

            let path_display = buffer
                .path()
                .map(|p| p.display().to_string())
                .unwrap_or_else(|| "[No Name]".to_string());
            let dirty_marker = if buffer.is_dirty() { "*" } else { "" };
            let status_line = if confirm_quit {
                "Unsaved changes. Quit anyway? (y/n)".to_string()
            } else if !status.is_empty() {
                status.clone()
            } else {
                format!("{path_display}{dirty_marker}  Ctrl+S save  Ctrl+Q quit")
            };
            frame.render_widget(Paragraph::new(status_line), status_area);

            // NOTE: assumes one terminal column per char; double-width CJK
            // columns are handled in a later stage, per CLAUDE.md.
            let cursor_x = text_area.x + col as u16;
            let cursor_y = text_area.y + (line as u16 - scroll);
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
                _ => {}
            },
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
            _ => {}
        }
    }
}
