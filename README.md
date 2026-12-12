# aued (Aurlen Editor)

A simple and very lightweight text editor. Pronounced "a-ued".

## Status

Early development. The console (terminal/SSH) version is being built first;
a graphical interface (Flutter) will follow in a later phase.

## Platforms

Linux, Windows, macOS, Android and iOS. Console mode (terminal and SSH) and
graphical mode (including on Windows through RDP from a phone).

## Workspace layout

- `crates/aued-core` — text buffer, cursor, selection, undo/redo, search and
  file I/O. All editing logic lives here.
- `crates/aued-tui` — console front end (ratatui + crossterm), binary `aued`.
- `app/` — Flutter GUI, connected via `flutter_rust_bridge` (later phase).
- `i18n/` — translation files (English default, Spanish, Simplified Chinese).

## Building

```sh
cargo build
cargo run --bin aued -- [-r|--read-only] [file]
```

Without a file, aued opens an empty, untitled document; Ctrl+S then asks
for a file name. With a file that doesn't exist yet, it is created on the
first save. Ctrl+O opens another file (it asks first if there are unsaved
changes).

## Testing

```sh
cargo fmt
cargo clippy
cargo test
```

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
