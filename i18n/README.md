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

The Fluent-parsing crate to load these at runtime will be chosen and added
as a dependency in a later stage (needs approval per CLAUDE.md), once the
console UI actually needs to render translated strings.
