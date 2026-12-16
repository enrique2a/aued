//! Asking the terminal for its background color (OSC 11), so the cursor
//! line's band can be a shade of it: a little lighter on a dark
//! background, a little darker on a light one. DA1 (`ESC [ c`) goes right
//! after it: every terminal answers that one, so its answer says all
//! answers are in, with no need to wait out a timer.

// Only Unix terminals are asked: elsewhere the asking and the reading of
// answers are left for the tests.
#![cfg_attr(not(unix), allow(dead_code))]

use ratatui::style::Color;

/// What the terminal said about its background.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Background {
    /// It wasn't asked (not a terminal, or Windows).
    NotAsked,
    /// It was asked but didn't tell.
    NoAnswer,
    /// Its background, as red, green, blue.
    Color(u8, u8, u8),
}

/// The questions: the background's color, then DA1.
pub const QUERY: &str = "\x1b]11;?\x1b\\\x1b[c";

/// Whether `bytes` hold the answer to DA1, `ESC [ ? … c`.
pub fn answered(bytes: &[u8]) -> bool {
    bytes.windows(3).enumerate().any(|(i, w)| {
        w == b"\x1b[?"
            && bytes[i + 3..]
                .iter()
                .find(|b| !(b.is_ascii_digit() || **b == b';'))
                .is_some_and(|b| *b == b'c')
    })
}

/// The color in an OSC 11 answer, `ESC ] 11 ; rgb:RRRR/GGGG/BBBB`, ended
/// by BEL or ST; each part has 1 to 4 hex digits.
pub fn parse(bytes: &[u8]) -> Option<(u8, u8, u8)> {
    let text = String::from_utf8_lossy(bytes);
    let at = text.find("]11;")?;
    let rest = &text[at + 4..];
    let rest = rest
        .strip_prefix("rgb:")
        .or_else(|| rest.strip_prefix("rgba:"))?;
    let end = rest.find(['\x07', '\x1b']).unwrap_or(rest.len());
    let mut parts = rest[..end].split('/').map(|p| {
        if p.is_empty() || p.len() > 4 {
            return None;
        }
        let v = u32::from_str_radix(p, 16).ok()?;
        let max = (1u32 << (4 * p.len())) - 1;
        Some(((v * 255 + max / 2) / max) as u8)
    });
    Some((parts.next()??, parts.next()??, parts.next()??))
}

/// The band for a background: 15% toward white on a dark one, 7% toward
/// black on a light one; as is with true color, else the nearest of the
/// 256-color palette's grays.
pub fn band(bg: (u8, u8, u8), true_color: bool) -> Color {
    let (r, g, b) = bg;
    let luma = 0.2126 * r as f32 + 0.7152 * g as f32 + 0.0722 * b as f32;
    let (to, amount) = if luma < 128.0 {
        (255.0, 0.15)
    } else {
        (0.0, 0.07)
    };
    let mix = |c: u8| (c as f32 + (to - c as f32) * amount).round() as u8;
    let (r, g, b) = (mix(r), mix(g), mix(b));
    if true_color {
        return Color::Rgb(r, g, b);
    }
    // Grays 232 to 255 are 8, 18, … 238; 16 is black and 231 white.
    let level = (0.2126 * r as f32 + 0.7152 * g as f32 + 0.0722 * b as f32).round() as i32;
    let gray = ((level - 8 + 5) / 10).clamp(0, 23);
    if level < 4 {
        Color::Indexed(16)
    } else if level > 246 {
        Color::Indexed(231)
    } else {
        Color::Indexed(232 + gray as u8)
    }
}

/// Asks the terminal, in raw mode, and waits up to a second for DA1's
/// answer. The reading goes on in a thread that ends on that answer, so
/// one that comes late is still taken in rather than read as keys.
#[cfg(unix)]
pub fn ask() -> Background {
    use std::io::{IsTerminal, Read, Write};
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    if !std::io::stdin().is_terminal() || !std::io::stdout().is_terminal() {
        return Background::NotAsked;
    }
    let mut out = std::io::stdout();
    if out
        .write_all(QUERY.as_bytes())
        .and_then(|_| out.flush())
        .is_err()
    {
        return Background::NoAnswer;
    }
    let (tx, rx) = mpsc::channel::<Vec<u8>>();
    std::thread::spawn(move || {
        let mut stdin = std::io::stdin();
        let mut seen = Vec::new();
        let mut buf = [0u8; 256];
        while let Ok(n) = stdin.read(&mut buf) {
            if n == 0 {
                break;
            }
            seen.extend_from_slice(&buf[..n]);
            let _ = tx.send(buf[..n].to_vec());
            if answered(&seen) {
                break;
            }
        }
    });
    let deadline = Instant::now() + Duration::from_secs(1);
    let mut got = Vec::new();
    while !answered(&got) {
        let left = deadline.saturating_duration_since(Instant::now());
        match rx.recv_timeout(left) {
            Ok(bytes) => got.extend(bytes),
            Err(_) => break,
        }
    }
    parse(&got).map_or(Background::NoAnswer, |(r, g, b)| Background::Color(r, g, b))
}

#[cfg(not(unix))]
pub fn ask() -> Background {
    Background::NotAsked
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_the_answer_in_its_forms() {
        assert_eq!(
            parse(b"\x1b]11;rgb:ffff/ffff/ffff\x1b\\\x1b[?62;22c"),
            Some((255, 255, 255))
        );
        assert_eq!(parse(b"\x1b]11;rgb:1e1e/1e1e/1e1e\x07"), Some((30, 30, 30)));
        assert_eq!(parse(b"\x1b]11;rgb:00/80/ff\x07"), Some((0, 128, 255)));
        assert_eq!(parse(b"\x1b]11;rgba:0/f/8/ffff\x07"), Some((0, 255, 136)));
        assert_eq!(parse(b"\x1b[?1;2c"), None, "DA1 only");
        assert_eq!(parse(b"\x1b]11;rgb:zz/00/00\x07"), None);
    }

    #[test]
    fn knows_when_da1_answered() {
        assert!(answered(b"\x1b]11;rgb:0/0/0\x07\x1b[?65;1;9c"));
        assert!(answered(b"\x1b[?6c"));
        assert!(!answered(b"\x1b]11;rgb:0/0/0\x07"));
        assert!(!answered(b"\x1b[?65;1"));
    }

    #[test]
    fn the_band_is_a_shade_of_the_background() {
        // Lighter on dark, darker on light, as is with true color.
        assert_eq!(band((0, 0, 0), true), Color::Rgb(38, 38, 38));
        assert_eq!(band((255, 255, 255), true), Color::Rgb(237, 237, 237));
        assert_eq!(band((40, 42, 54), true), Color::Rgb(72, 74, 84));
        // The nearest gray otherwise.
        assert_eq!(band((0, 0, 0), false), Color::Indexed(235));
        assert_eq!(band((255, 255, 255), false), Color::Indexed(255));
    }
}
