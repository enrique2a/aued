# aued — Flutter app

The graphical interface of aued. The editing logic lives in Rust
(`crates/aued-core`); the app calls it through `crates/aued-ffi` with
`dart:ffi` and the hand-written bindings in `lib/src/aued_ffi.dart`. Texts
come from the same `i18n/*.ftl` files as the console, through the library.

Work in progress: it edits one file (typing, including Chinese through the
system's input method; arrows, Home/End, PgUp/PgDn, Ctrl+arrows, Ctrl+Z/Y,
Ctrl+S for a file that has a name; click, drag and double-click; the wheel,
and a finger drag scrolls). Tabs and the other commands come next. Only
Linux desktop is set up; Android comes later.

## Run (Linux)

```sh
cd app
flutter run -d linux                 # an empty untitled document
flutter run -d linux -a path/to/file # open a file
```

The Linux build runs `cargo build -p aued-ffi` itself (debug or release,
matching the app) and puts `libaued_ffi.so` in the bundle's `lib/` folder.

## Test

The tests call the real library, so build it first:

```sh
cargo build -p aued-ffi   # in the repository root
cd app && flutter test
```

To use another copy of the library, set `AUED_FFI_LIB` to its path.

## Dependencies

Only the Flutter SDK, plus `flutter_lints` (BSD-3-Clause) for development.
No packages are used for the Rust bridge or memory: the library exports its
own `aued_buf_new` / `aued_buf_free`.
