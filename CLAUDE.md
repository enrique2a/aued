# aued (Aurlen Editor)

A simple and very lightweight text editor. Pronounced "a-ued".
Repository: https://github.com/enrique2a/aued

## How to work with me
- Reply in English.
- Write all code, names, comments, documentation and commit messages in
  English.
- Before writing code, show a plan and wait for my approval.
- Work in small steps: each one must compile and pass the tests.
- Ask before adding dependencies and check their license.

## Goal
- Platforms: Linux, Windows, macOS, Android and iOS.
- Console mode (terminal and SSH) and graphical mode (also on Windows through
  RDP from a phone).
- For non-technical users: no modes like Vim; open and type.

## Technologies
- Rust: core and console.
- Flutter: graphical interface.

## App languages
- From the start: English (default), Spanish and Simplified Chinese.
- No visible text hard-coded; use translation files.
- Detect the system language and let the user change it (console: Tab on
  the help screen, saved in a `settings` file; `--lang` overrides).
- For Chinese: double-width characters, IME input, suitable fonts, line wrap
  without spaces, and word selection by segmentation.

## Architecture
- `crates/aued-core`: text (ropey), cursor, selection, undo, search, files.
- `crates/aued-tui`: console with ratatui and crossterm; binary `aued`.
- `crates/aued-ffi`: C-style API over aued-core (handles, UTF-8 text,
  status codes); built as a shared library for Linux, Android, Windows and
  macOS, and a static one for iOS.
- `app/`: Flutter interface calling aued-ffi through `dart:ffi` with
  hand-written bindings (no flutter_rust_bridge, to avoid dependencies).
- Editing logic lives only in `aued-core`.

## Features
- Open, save, undo, redo, line numbers, line wrap.
- Copy current or next word; current, previous or next line.
- "Mark start" and "copy up to here".
- Go to start, middle and end of line; start and end of document; go to line.
- In the console, ↑/↓ move by screen row (wrapped lines) and keep the
  screen column across shorter rows; PgUp/PgDn move a screen.

## Tabs (GUI mode)
- Like Notepad++ or Chrome: each tab holds one file.
- Each tab keeps its own cursor, scroll position, selection and undo history.
- New, open, close, switch and reorder tabs; mark unsaved tabs.
- Ask before closing a tab with unsaved changes.
- Opening a file that is already open switches to its tab.
- Shortcuts: Ctrl+T (new), Ctrl+O (open), Ctrl+W (close), Ctrl+Tab and
  Ctrl+Shift+Tab (next and previous).
- On phones: scrollable tab bar with large targets and a list of open files.
- `aued-core` must support several open documents from the start.

## Proposed design (can be changed)
- Shortcuts: Ctrl+S (asks for a name if untitled), Ctrl+O (open), Ctrl+Z (undo), Ctrl+Y (redo), Ctrl+C, Ctrl+V, Ctrl+F, Ctrl+R (replace; Ctrl+A in it replaces all),
  Ctrl+G (go to line), Ctrl+← / → and Alt+B / F (previous / next word),
  Alt+M (middle), F8 / Ctrl+K (mark), F10 / Ctrl+H
  (help) — the Ctrl+ versions are mobile-friendly aliases since F-keys
  aren't reachable on most phone SSH keyboards — and Ctrl+L (toggle
  read-only).
- Read-only mode: editable by default (open and type, per the goal above);
  `-r` / `--read-only` on the command line starts locked, and Ctrl+L
  toggles it anytime. While locked, editing keys are blocked (with a
  status hint) but navigation, search, mark/copy and save still work —
  this protects against accidental edits (e.g. fat-fingering on a phone)
  without turning the editor modal.
- Console: bottom bar with shortcuts, mouse (click, drag, double-click,
  wheel; `--no-mouse` turns it off), clipboard through OSC 52
  (over SSH) plus the system clipboard program on a local desktop
  (wl-copy, xclip/xsel, pbcopy), since some terminals ignore OSC 52.
- File browser for Open and Save as: arrows move, Enter opens (or, when
  saving, picks a folder or an existing name), Backspace goes up, typing filters (ignoring case and accents), `.`
  shows hidden files, `/` or `~/` follows a typed path.
- Search: highlight while typing, counter, ignores case and accents.
- Mobile: floating panel with Move, Select and Edit sections;
  "Keyboard space" setting for RDP.

## License
Apache 2.0, with `LICENSE` and `NOTICE` files that credit the original author.
