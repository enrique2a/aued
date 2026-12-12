# Prompts for aued

Use one at a time. Review the result and commit before you continue.

## 1. Plan (in plan mode)
Read CLAUDE.md. Propose a staged plan for the first console version.
Check which Rust tools I have installed. Do not write code yet.

## 2. Structure
Create the workspace with aued-core and aued-tui, README.md, LICENSE
(Apache 2.0), NOTICE and .gitignore. Ask me for the copyright name.
Prepare the es, en and zh-CN translations now.
The `aued` binary must compile.

## 3. Core
In aued-core, implement open, save, insert, delete, cursor movement and
undo/redo, for several open documents, with tests that include accents, ñ, Chinese and emojis.

## 4. Minimal console
Make `aued file.txt` open the file, allow typing, save with Ctrl+S and quit
with Ctrl+Q, with a warning if there are unsaved changes.

## 5. Navigation and view
Add the navigation from CLAUDE.md, line numbers and line wrap.

## 6. Selection and clipboard
Add selection, copy word or line, mark and copy up to here, paste and OSC 52.
Explain how to test it over SSH.

## 7. Search
Implement find and replace as described in CLAUDE.md, with tests.

## 8. GUI with tabs (after the console version works)
Propose a plan for the Flutter app using aued-core, with tabs as described in
CLAUDE.md. Wait for my approval before writing code.

## After each stage
Run cargo fmt, cargo clippy and cargo test. Summarize what you changed and
how I can test it.
