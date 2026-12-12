//! Copying text out of aued: to the terminal through OSC 52 (works over
//! SSH when the terminal supports it, e.g. Termux) and, on a local desktop,
//! to the system clipboard through the platform's clipboard program (for
//! terminals that ignore OSC 52, such as VTE-based ones like xfce4-terminal).

use std::io::{self, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::tr::tf;

/// A program that reads text on stdin and puts it on the system clipboard.
#[derive(Debug, PartialEq)]
pub struct ClipboardProgram {
    pub name: &'static str,
    pub args: &'static [&'static str],
}

const WL_COPY: ClipboardProgram = ClipboardProgram {
    name: "wl-copy",
    args: &[],
};
const XCLIP: ClipboardProgram = ClipboardProgram {
    name: "xclip",
    args: &["-selection", "clipboard"],
};
const XSEL: ClipboardProgram = ClipboardProgram {
    name: "xsel",
    args: &["--clipboard", "--input"],
};
const PBCOPY: ClipboardProgram = ClipboardProgram {
    name: "pbcopy",
    args: &[],
};

/// The clipboard programs to try, in order, for this environment. `var`
/// looks up an environment variable and `os` is [`std::env::consts::OS`].
///
/// Empty over SSH: those programs would fill the server's clipboard, not
/// the user's, and OSC 52 reaches the user's terminal there. Also empty on
/// Windows, where Windows Terminal handles OSC 52 and `clip.exe` would
/// garble non-ASCII text sent as UTF-8.
pub fn programs_for(var: impl Fn(&str) -> Option<String>, os: &str) -> Vec<ClipboardProgram> {
    let is_set = |name: &str| var(name).is_some_and(|v| !v.is_empty());
    if is_set("SSH_CONNECTION") || is_set("SSH_TTY") {
        return Vec::new();
    }
    match os {
        "macos" => vec![PBCOPY],
        "windows" => Vec::new(),
        _ => {
            let mut programs = Vec::new();
            if is_set("WAYLAND_DISPLAY") {
                programs.push(WL_COPY);
            }
            if is_set("DISPLAY") {
                programs.push(XCLIP);
                programs.push(XSEL);
            }
            programs
        }
    }
}

/// Runs `program` with `text` on its stdin. Its output is discarded so it
/// can't draw over the editor. Returns whether it ran and succeeded.
fn run_program(program: &ClipboardProgram, text: &str) -> bool {
    let Ok(mut child) = Command::new(program.name)
        .args(program.args)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    else {
        return false;
    };
    let wrote = child
        .stdin
        .take()
        .is_some_and(|mut stdin| stdin.write_all(text.as_bytes()).is_ok());
    // wl-copy and xclip return as soon as they've read the text (a
    // background copy keeps serving it); don't hang the editor if one
    // doesn't.
    let deadline = Instant::now() + Duration::from_secs(2);
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return wrote && status.success(),
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(10)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return false;
            }
        }
    }
}

/// Copies `text` everywhere it can reach and returns the status message,
/// starting with `label` (e.g. "Copied word").
pub fn copy(text: &str, label: &str) -> String {
    let osc52 = write_osc52(text);
    let programs = programs_for(|name| std::env::var(name).ok(), std::env::consts::OS);
    let system = programs.iter().any(|p| run_program(p, text));
    status_message(label, &programs, system, osc52.err())
}

/// The status-bar message after a copy attempt.
fn status_message(
    label: &str,
    programs: &[ClipboardProgram],
    system: bool,
    osc52_error: Option<io::Error>,
) -> String {
    if system {
        return label.to_string();
    }
    if !programs.is_empty() {
        // A local desktop, but no clipboard program worked: the copy only
        // reaches aued (and the terminal, if it happens to support OSC 52).
        return tf("copied-aued-only", &[("label", label)]);
    }
    match osc52_error {
        None => label.to_string(),
        Some(e) => tf(
            "copy-osc52-failed",
            &[("label", label), ("error", &e.to_string())],
        ),
    }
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

#[cfg(test)]
mod tests {
    use super::*;

    fn env(vars: &'static [(&'static str, &'static str)]) -> impl Fn(&str) -> Option<String> {
        move |name| {
            vars.iter()
                .find(|(k, _)| *k == name)
                .map(|(_, v)| v.to_string())
        }
    }

    #[test]
    fn base64_matches_known_vectors() {
        assert_eq!(base64_encode(b""), "");
        assert_eq!(base64_encode(b"f"), "Zg==");
        assert_eq!(base64_encode(b"fo"), "Zm8=");
        assert_eq!(base64_encode(b"foo"), "Zm9v");
        assert_eq!(base64_encode(b"hello world"), "aGVsbG8gd29ybGQ=");
    }

    #[test]
    fn wayland_prefers_wl_copy_then_x11_programs() {
        let programs = programs_for(
            env(&[("WAYLAND_DISPLAY", "wayland-0"), ("DISPLAY", ":0")]),
            "linux",
        );
        assert_eq!(programs, vec![WL_COPY, XCLIP, XSEL]);
    }

    #[test]
    fn x11_uses_xclip_then_xsel() {
        assert_eq!(
            programs_for(env(&[("DISPLAY", ":0")]), "linux"),
            vec![XCLIP, XSEL]
        );
    }

    #[test]
    fn ssh_sessions_rely_on_osc52_only() {
        let vars = &[
            ("SSH_CONNECTION", "10.0.0.2 50000 10.0.0.1 22"),
            ("WAYLAND_DISPLAY", "wayland-0"),
            ("DISPLAY", "localhost:10.0"),
        ];
        assert!(programs_for(env(vars), "linux").is_empty());
        assert!(programs_for(env(&[("SSH_TTY", "/dev/pts/3")]), "macos").is_empty());
    }

    #[test]
    fn empty_variables_count_as_unset() {
        let vars = &[
            ("SSH_CONNECTION", ""),
            ("WAYLAND_DISPLAY", ""),
            ("DISPLAY", ":1"),
        ];
        assert_eq!(programs_for(env(vars), "linux"), vec![XCLIP, XSEL]);
    }

    #[test]
    fn text_console_without_a_display_has_no_program() {
        assert!(programs_for(env(&[]), "linux").is_empty());
    }

    #[test]
    fn macos_uses_pbcopy_and_windows_relies_on_osc52() {
        assert_eq!(programs_for(env(&[]), "macos"), vec![PBCOPY]);
        assert!(programs_for(env(&[("DISPLAY", ":0")]), "windows").is_empty());
    }

    #[test]
    fn status_message_tells_the_truth() {
        assert_eq!(status_message("Copied", &[WL_COPY], true, None), "Copied");
        assert_eq!(
            status_message("Copied word", &[WL_COPY, XCLIP], false, None),
            "Copied word in aued only — install wl-clipboard or xclip"
        );
        // No program applies (SSH, text console): OSC 52 is the only route.
        assert_eq!(
            status_message("Copied line", &[], false, None),
            "Copied line"
        );
        let err = io::Error::other("broken pipe");
        assert_eq!(
            status_message("Copied", &[], false, Some(err)),
            "Copied (OSC 52 failed: broken pipe)"
        );
    }

    #[test]
    fn a_missing_program_reports_failure() {
        let missing = ClipboardProgram {
            name: "aued-no-such-clipboard-program",
            args: &[],
        };
        assert!(!run_program(&missing, "hola"));
    }
}
