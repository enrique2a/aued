//! Translations: the `i18n/*.ftl` files, built into the binary, read with a
//! small parser for a simple subset of [Fluent](https://projectfluent.org/)
//! (no dependency):
//!
//! - `key = text` messages and `#` comments;
//! - text continued on indented lines (common indentation is removed, and
//!   blank lines between continuation lines are kept);
//! - variables written `{ $name }`, and `{"{"}` for a literal brace.
//!
//! Plural and select expressions are not supported: messages are worded
//! so they don't need them. A text missing from a translation falls back to
//! English, and one missing everywhere shows its key.

use std::collections::HashMap;

/// A language the app is translated into.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Lang {
    En,
    Es,
    ZhCn,
}

impl Lang {
    /// All languages, in the order the language switch cycles through.
    pub const ALL: [Lang; 3] = [Lang::En, Lang::Es, Lang::ZhCn];

    /// The code used on the command line and in the settings file.
    pub fn code(self) -> &'static str {
        match self {
            Lang::En => "en",
            Lang::Es => "es",
            Lang::ZhCn => "zh-CN",
        }
    }

    /// The language's own name for itself, shown in the language switch.
    pub fn native_name(self) -> &'static str {
        match self {
            Lang::En => "English",
            Lang::Es => "Español",
            Lang::ZhCn => "中文",
        }
    }

    /// The language for a code or locale name such as `es`, `es_MX.UTF-8`,
    /// `zh-CN` or `zh_TW`. Every Chinese variant maps to Simplified Chinese,
    /// the only Chinese translation. `None` for anything else.
    pub fn from_code(code: &str) -> Option<Lang> {
        let base = code
            .split(['.', '@'])
            .next()?
            .split(['_', '-'])
            .next()?
            .to_ascii_lowercase();
        match base.as_str() {
            "en" => Some(Lang::En),
            "es" => Some(Lang::Es),
            "zh" => Some(Lang::ZhCn),
            _ => None,
        }
    }

    /// The next language in [`Lang::ALL`], wrapping around.
    pub fn next(self) -> Lang {
        let i = Lang::ALL.iter().position(|&l| l == self).unwrap_or(0);
        Lang::ALL[(i + 1) % Lang::ALL.len()]
    }

    fn source(self) -> &'static str {
        match self {
            Lang::En => include_str!("../../../i18n/en.ftl"),
            Lang::Es => include_str!("../../../i18n/es.ftl"),
            Lang::ZhCn => include_str!("../../../i18n/zh-CN.ftl"),
        }
    }
}

/// The system language from the environment, as gettext programs read it:
/// the first supported entry of `LANGUAGE` (a `:`-separated list), then
/// `LC_ALL`, `LC_MESSAGES` and `LANG`. `None` if none names a supported
/// language (including the plain `C` / `POSIX` locales).
pub fn detect_system_lang(var: impl Fn(&str) -> Option<String>) -> Option<Lang> {
    if let Some(list) = var("LANGUAGE") {
        if let Some(lang) = list.split(':').find_map(Lang::from_code) {
            return Some(lang);
        }
    }
    ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .filter_map(|name| var(name).filter(|v| !v.is_empty()))
        .map(|value| Lang::from_code(&value))
        .next()
        .flatten()
}

/// Reads a file in the supported Fluent subset into key → text. The text
/// keeps `{ $name }` variables for [`Translations::format`]. Errors give
/// the 1-based line number.
pub fn parse_ftl(source: &str) -> Result<HashMap<String, String>, String> {
    let mut messages = HashMap::new();
    let mut current: Option<(String, String, Vec<String>, usize)> = None;

    fn finish(
        messages: &mut HashMap<String, String>,
        entry: Option<(String, String, Vec<String>, usize)>,
    ) -> Result<(), String> {
        let Some((key, first, mut lines, line_no)) = entry else {
            return Ok(());
        };
        while lines.last().is_some_and(|l| l.trim().is_empty()) {
            lines.pop();
        }
        let indent = lines
            .iter()
            .filter(|l| !l.trim().is_empty())
            .map(|l| l.len() - l.trim_start().len())
            .min()
            .unwrap_or(0);
        let mut parts: Vec<&str> = Vec::new();
        if !first.is_empty() {
            parts.push(&first);
        }
        parts.extend(lines.iter().map(|l| l.get(indent..).unwrap_or("")));
        if parts.is_empty() {
            return Err(format!("line {line_no}: message `{key}` has no text"));
        }
        let text = unescape(&parts.join("\n")).map_err(|e| format!("line {line_no}: {e}"))?;
        if messages.insert(key.clone(), text).is_some() {
            return Err(format!("line {line_no}: duplicate key `{key}`"));
        }
        Ok(())
    }

    for (i, raw) in source.lines().enumerate() {
        let line_no = i + 1;
        let line = raw.trim_end();
        let indented = line.starts_with(' ');
        if indented || (line.is_empty() && current.is_some()) {
            match current.as_mut() {
                Some((_, _, lines, _)) => lines.push(line.to_string()),
                None if line.trim().is_empty() => {}
                None => return Err(format!("line {line_no}: indented text outside a message")),
            }
            continue;
        }
        finish(&mut messages, current.take())?;
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            return Err(format!("line {line_no}: expected `key = text`"));
        };
        let key = key.trim();
        let valid_key = key.starts_with(|c: char| c.is_ascii_alphabetic())
            && key
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
        if !valid_key {
            return Err(format!("line {line_no}: invalid key `{key}`"));
        }
        current = Some((
            key.to_string(),
            value.trim().to_string(),
            Vec::new(),
            line_no,
        ));
    }
    finish(&mut messages, current)?;
    Ok(messages)
}

/// Checks the placeables of `text` and turns `{"…"}` string literals into
/// plain text, leaving `{ $name }` variables (normalized to `{$name}`).
fn unescape(text: &str) -> Result<String, String> {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(open) = rest.find('{') {
        out.push_str(&rest[..open]);
        let after = &rest[open + 1..];
        let close = after.find('}').ok_or("`{` without a closing `}`")?;
        let inner = after[..close].trim();
        if let Some(name) = inner.strip_prefix('$') {
            if name.is_empty() || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                return Err(format!("invalid variable `{inner}`"));
            }
            out.push_str("{$");
            out.push_str(name);
            out.push('}');
        } else if let Some(literal) = inner.strip_prefix('"').and_then(|s| s.strip_suffix('"')) {
            out.push_str(literal);
        } else {
            return Err(format!("unsupported placeable `{{{inner}}}`"));
        }
        rest = &after[close + 1..];
    }
    if rest.contains('}') {
        return Err("`}` without an opening `{`".to_string());
    }
    out.push_str(rest);
    Ok(out)
}

/// The variable names used in a parsed text, in order.
#[cfg(test)]
fn variables(text: &str) -> Vec<&str> {
    text.split("{$")
        .skip(1)
        .filter_map(|part| part.split_once('}').map(|(name, _)| name))
        .collect()
}

/// The texts for one language, with English as the fallback.
pub struct Translations {
    lang: Lang,
    texts: HashMap<String, String>,
    english: HashMap<String, String>,
}

impl Translations {
    /// Loads the built-in texts for `lang`. The files are checked by the
    /// tests, so a parse error here would be a build mistake; it degrades
    /// to showing keys rather than failing.
    pub fn new(lang: Lang) -> Self {
        let load = |l: Lang| parse_ftl(l.source()).unwrap_or_default();
        Self {
            lang,
            texts: load(lang),
            english: load(Lang::En),
        }
    }

    pub fn lang(&self) -> Lang {
        self.lang
    }

    /// The text for `key`, with no variables filled in.
    pub fn get(&self, key: &str) -> String {
        self.format(key, &[])
    }

    /// The text for `key` with each `{ $name }` replaced by its value from
    /// `args`. Unknown variables are left as written.
    pub fn format(&self, key: &str, args: &[(&str, &str)]) -> String {
        let Some(text) = self.texts.get(key).or_else(|| self.english.get(key)) else {
            return key.to_string();
        };
        let mut out = String::with_capacity(text.len());
        let mut rest = text.as_str();
        while let Some(open) = rest.find("{$") {
            out.push_str(&rest[..open]);
            let after = &rest[open + 2..];
            let close = after.find('}').unwrap_or(after.len());
            let name = &after[..close];
            match args.iter().find(|(n, _)| *n == name) {
                Some((_, value)) => out.push_str(value),
                None => out.push_str(&rest[open..open + 2 + close + 1]),
            }
            rest = after.get(close + 1..).unwrap_or("");
        }
        out.push_str(rest);
        out
    }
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
    fn codes_and_locale_names_map_to_languages() {
        assert_eq!(Lang::from_code("es"), Some(Lang::Es));
        assert_eq!(Lang::from_code("es_MX.UTF-8"), Some(Lang::Es));
        assert_eq!(Lang::from_code("en_US.utf8@euro"), Some(Lang::En));
        assert_eq!(Lang::from_code("zh-CN"), Some(Lang::ZhCn));
        assert_eq!(Lang::from_code("zh_TW.UTF-8"), Some(Lang::ZhCn));
        assert_eq!(Lang::from_code("ZH"), Some(Lang::ZhCn));
        assert_eq!(Lang::from_code("fr_FR"), None);
        assert_eq!(Lang::from_code("C"), None);
        assert_eq!(Lang::from_code(""), None);
        for lang in Lang::ALL {
            assert_eq!(Lang::from_code(lang.code()), Some(lang));
        }
    }

    #[test]
    fn next_cycles_through_all_languages() {
        assert_eq!(Lang::En.next(), Lang::Es);
        assert_eq!(Lang::Es.next(), Lang::ZhCn);
        assert_eq!(Lang::ZhCn.next(), Lang::En);
    }

    #[test]
    fn system_language_follows_gettext_order() {
        assert_eq!(
            detect_system_lang(env(&[("LANG", "es_ES.UTF-8")])),
            Some(Lang::Es)
        );
        assert_eq!(
            detect_system_lang(env(&[("LANG", "es_ES.UTF-8"), ("LC_ALL", "zh_CN.UTF-8")])),
            Some(Lang::ZhCn)
        );
        assert_eq!(
            detect_system_lang(env(&[("LANG", "en_US"), ("LC_MESSAGES", "es_AR")])),
            Some(Lang::Es)
        );
        assert_eq!(
            detect_system_lang(env(&[("LANGUAGE", "fr:es:en"), ("LANG", "en_US")])),
            Some(Lang::Es),
            "first supported entry of LANGUAGE"
        );
        assert_eq!(
            detect_system_lang(env(&[("LC_ALL", ""), ("LANG", "es_CL")])),
            Some(Lang::Es)
        );
        assert_eq!(detect_system_lang(env(&[("LANG", "C.UTF-8")])), None);
        assert_eq!(detect_system_lang(env(&[("LANG", "fr_FR")])), None);
        assert_eq!(detect_system_lang(env(&[])), None);
    }

    #[test]
    fn parses_messages_comments_and_variables() {
        let parsed =
            parse_ftl("# comment\n\nhello = Hola { $name }!\nplain=texto\nbrace = a {\"{\"} b\n")
                .unwrap();
        assert_eq!(parsed["hello"], "Hola {$name}!");
        assert_eq!(parsed["plain"], "texto");
        assert_eq!(parsed["brace"], "a { b");
    }

    #[test]
    fn multiline_text_keeps_relative_indentation_and_blank_lines() {
        let parsed = parse_ftl(
            "help =\n    Ctrl+S   Guardar\n    Ctrl+O   Abrir\n               (con navegador)\n\n    Esc      Cerrar\n\nnext = x\n",
        )
        .unwrap();
        assert_eq!(
            parsed["help"],
            "Ctrl+S   Guardar\nCtrl+O   Abrir\n           (con navegador)\n\nEsc      Cerrar"
        );
        assert_eq!(parsed["next"], "x");

        let parsed = parse_ftl("title = Primera\n  segunda\n").unwrap();
        assert_eq!(parsed["title"], "Primera\nsegunda");
    }

    #[test]
    fn reports_errors_with_line_numbers() {
        assert_eq!(
            parse_ftl("a = 1\nno equals\n").unwrap_err(),
            "line 2: expected `key = text`"
        );
        assert_eq!(
            parse_ftl("a = 1\na = 2\n").unwrap_err(),
            "line 2: duplicate key `a`"
        );
        assert_eq!(
            parse_ftl("9x = 1\n").unwrap_err(),
            "line 1: invalid key `9x`"
        );
        assert_eq!(
            parse_ftl("a =\n").unwrap_err(),
            "line 1: message `a` has no text"
        );
        assert!(parse_ftl("a = { $ }\n")
            .unwrap_err()
            .contains("invalid variable"));
        assert!(parse_ftl("a = { -term }\n")
            .unwrap_err()
            .contains("unsupported placeable"));
        assert!(parse_ftl("a = x }\n")
            .unwrap_err()
            .contains("without an opening"));
        assert!(parse_ftl("  orphan\n")
            .unwrap_err()
            .contains("outside a message"));
    }

    #[test]
    fn format_fills_variables_and_falls_back() {
        let t = Translations {
            lang: Lang::Es,
            texts: parse_ftl("opened = Abierto { $file }\nonly-es = Solo español\n").unwrap(),
            english: parse_ftl("opened = Opened { $file }\nonly-en = Only English\n").unwrap(),
        };
        assert_eq!(
            t.format("opened", &[("file", "notas ñ 你好.txt")]),
            "Abierto notas ñ 你好.txt"
        );
        assert_eq!(t.get("only-es"), "Solo español");
        assert_eq!(t.get("only-en"), "Only English", "falls back to English");
        assert_eq!(t.get("missing"), "missing", "falls back to the key");
        assert_eq!(
            t.get("opened"),
            "Abierto {$file}",
            "unknown variables stay visible"
        );
    }

    /// Every built-in file parses, has exactly the keys English has, and
    /// uses the same variables in each text (in any order).
    #[test]
    fn built_in_translations_are_complete_and_in_sync() {
        let english = parse_ftl(Lang::En.source()).expect("en.ftl parses");
        for lang in [Lang::Es, Lang::ZhCn] {
            let other =
                parse_ftl(lang.source()).unwrap_or_else(|e| panic!("{}.ftl: {e}", lang.code()));
            let mut missing: Vec<_> = english.keys().filter(|k| !other.contains_key(*k)).collect();
            let mut extra: Vec<_> = other.keys().filter(|k| !english.contains_key(*k)).collect();
            missing.sort();
            extra.sort();
            assert!(
                missing.is_empty(),
                "{}.ftl is missing {missing:?}",
                lang.code()
            );
            assert!(
                extra.is_empty(),
                "{}.ftl has keys not in en.ftl: {extra:?}",
                lang.code()
            );
            for (key, text) in &english {
                let mut want = variables(text);
                let mut got = variables(&other[key]);
                want.sort();
                got.sort();
                assert_eq!(
                    got,
                    want,
                    "{}.ftl `{key}` uses different variables",
                    lang.code()
                );
            }
        }
    }
}
