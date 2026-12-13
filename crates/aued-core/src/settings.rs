//! The user's settings file: plain `key = value` lines and `#` comments,
//! with no library. Lines aued doesn't know are kept as they are when it
//! saves, so newer settings or hand-written notes are never lost.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// The settings file's location for this platform: `aued/settings` under
/// `%APPDATA%` on Windows, `~/Library/Application Support` on macOS, and
/// `$XDG_CONFIG_HOME` (or `~/.config`) elsewhere. `None` if the needed
/// variable isn't set. `var` looks up environment variables and `os` is
/// [`std::env::consts::OS`].
pub fn settings_path(var: impl Fn(&str) -> Option<String>, os: &str) -> Option<PathBuf> {
    let set = |name: &str| var(name).filter(|v| !v.is_empty()).map(PathBuf::from);
    let base = match os {
        "windows" => set("APPDATA")?,
        "macos" => set("HOME")?.join("Library").join("Application Support"),
        _ => set("XDG_CONFIG_HOME").or_else(|| set("HOME").map(|h| h.join(".config")))?,
    };
    Some(base.join("aued").join("settings"))
}

/// The contents of a settings file.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Settings {
    lines: Vec<String>,
}

impl Settings {
    pub fn parse(text: &str) -> Self {
        Self {
            lines: text.lines().map(str::to_string).collect(),
        }
    }

    /// Reads `path`; a missing or unreadable file gives empty settings, so
    /// a problem with it never stops the editor from starting.
    pub fn load(path: &Path) -> Self {
        fs::read_to_string(path)
            .map(|text| Self::parse(&text))
            .unwrap_or_default()
    }

    /// Writes the settings to `path`, creating its folder if needed.
    pub fn save(&self, path: &Path) -> io::Result<()> {
        if let Some(dir) = path.parent() {
            fs::create_dir_all(dir)?;
        }
        fs::write(path, self.to_text())
    }

    /// Sets one setting in the file at `path`, read again first so the
    /// other lines in it, perhaps written by another aued, are kept.
    pub fn update(path: &Path, key: &str, value: &str) -> io::Result<()> {
        let mut settings = Self::load(path);
        settings.set(key, value);
        settings.save(path)
    }

    pub fn to_text(&self) -> String {
        let mut text = self.lines.join("\n");
        text.push('\n');
        text
    }

    /// The value of the last `key = value` line for `key`, trimmed.
    pub fn get(&self, key: &str) -> Option<&str> {
        self.lines.iter().rev().find_map(|line| entry(line, key))
    }

    /// Sets `key` to `value`, replacing its existing line(s) or adding one
    /// at the end; every other line stays as it was.
    pub fn set(&mut self, key: &str, value: &str) {
        let new_line = format!("{key} = {value}");
        let mut replaced = false;
        self.lines.retain_mut(|line| {
            if entry(line, key).is_none() {
                return true;
            }
            if replaced {
                return false;
            }
            replaced = true;
            *line = new_line.clone();
            true
        });
        if !replaced {
            self.lines.push(new_line);
        }
    }
}

/// The value of `line` if it is a `key = value` line for `key`.
fn entry<'a>(line: &'a str, key: &str) -> Option<&'a str> {
    let line = line.trim();
    if line.starts_with('#') {
        return None;
    }
    let (k, v) = line.split_once('=')?;
    (k.trim() == key).then(|| v.trim())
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
    fn update_keeps_the_other_lines_of_the_file() {
        let dir = std::env::temp_dir().join(format!("aued_settings_update_{}", std::process::id()));
        let path = dir.join("aued").join("settings");
        Settings::update(&path, "lang", "es").unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "lang = es\n");
        fs::write(&path, "# mine\ntheme = dark\nlang = es\n").unwrap();
        Settings::update(&path, "lang", "zh-CN").unwrap();
        assert_eq!(
            fs::read_to_string(&path).unwrap(),
            "# mine\ntheme = dark\nlang = zh-CN\n"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn path_follows_each_platform_convention() {
        let home = &[("HOME", "/home/ana")];
        assert_eq!(
            settings_path(env(home), "linux"),
            Some(PathBuf::from("/home/ana/.config/aued/settings"))
        );
        assert_eq!(
            settings_path(
                env(&[("HOME", "/home/ana"), ("XDG_CONFIG_HOME", "/cfg")]),
                "linux"
            ),
            Some(PathBuf::from("/cfg/aued/settings"))
        );
        assert_eq!(
            settings_path(
                env(&[("HOME", "/home/ana"), ("XDG_CONFIG_HOME", "")]),
                "android"
            ),
            Some(PathBuf::from("/home/ana/.config/aued/settings")),
            "an empty XDG_CONFIG_HOME is ignored"
        );
        assert_eq!(
            settings_path(env(&[("HOME", "/Users/ana")]), "macos"),
            Some(PathBuf::from(
                "/Users/ana/Library/Application Support/aued/settings"
            ))
        );
        assert_eq!(
            settings_path(
                env(&[("APPDATA", "C:/Users/ana/AppData/Roaming")]),
                "windows"
            ),
            Some(PathBuf::from("C:/Users/ana/AppData/Roaming/aued/settings"))
        );
        assert_eq!(settings_path(env(&[]), "linux"), None);
        assert_eq!(settings_path(env(home), "windows"), None);
    }

    #[test]
    fn get_reads_values_and_ignores_comments() {
        let s = Settings::parse("# lang = zh-CN\nlang = es\n  theme=dark  \n");
        assert_eq!(s.get("lang"), Some("es"));
        assert_eq!(s.get("theme"), Some("dark"));
        assert_eq!(s.get("missing"), None);
    }

    #[test]
    fn set_replaces_or_appends_and_keeps_other_lines() {
        let mut s = Settings::parse("# mis ajustes\nlang = es\nfuture = 1");
        s.set("lang", "zh-CN");
        assert_eq!(s.to_text(), "# mis ajustes\nlang = zh-CN\nfuture = 1\n");

        let mut s = Settings::parse("lang = en\nx = 1\nlang = es");
        s.set("lang", "es");
        assert_eq!(
            s.to_text(),
            "lang = es\nx = 1\n",
            "duplicates collapse to one"
        );

        let mut s = Settings::default();
        s.set("lang", "en");
        assert_eq!(s.to_text(), "lang = en\n");
    }

    #[test]
    fn save_creates_the_folder_and_load_reads_it_back() {
        let dir = std::env::temp_dir().join(format!("aued_settings_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let path = dir.join("aued").join("settings");
        assert_eq!(Settings::load(&path), Settings::default(), "missing file");

        let mut s = Settings::default();
        s.set("lang", "es");
        s.save(&path).unwrap();
        assert_eq!(Settings::load(&path).get("lang"), Some("es"));
        let _ = fs::remove_dir_all(&dir);
    }
}
