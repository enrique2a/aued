# Translations

Each `<locale>.ftl` file holds the UI strings for that language, in
[Fluent](https://projectfluent.org/) syntax. `en.ftl` is the default and
source of truth: every key must exist there first; `es.ftl` and `zh-CN.ftl`
must stay in sync with it.

At startup, aued detects the system locale and falls back to English if the
locale has no translation file. The language can also be changed by the user
at any time from inside the app.

No user-visible text should be hard-coded in `aued-core` or `aued-tui`; it
must go through these translation files instead.

## Supported syntax

The files are built into the binary and read by a small parser in
`aued-core` (`crates/aued-core/src/i18n.rs`), with no Fluent library. It
supports a simple subset of Fluent:

- `key = text` messages; keys start with a letter and use letters, digits,
  `-` and `_`. Lines starting with `#` are comments.
- Text continued on indented lines. The common indentation is removed, so
  relative indentation (e.g. aligned columns) is kept, and blank lines
  between continuation lines are kept too.
- Variables written `{ $name }`, filled in by the program; `{"{"}` for a
  literal brace.

Not supported: plural or select expressions, terms (`-term`), attributes.
Word messages so they don't need plurals (e.g. "Replaced: 3").

A text missing from `es.ftl` or `zh-CN.ftl` falls back to English, and one
missing everywhere shows its key. The test
`built_in_translations_are_complete_and_in_sync` fails if a file has a
syntax error, if the keys differ between files, or if a translation uses
different variables than English.
