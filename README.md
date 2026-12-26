# aued (Aurlen Editor)

A simple and very lightweight text editor. Pronounced "a-ued".

## Status

Early development. The console (terminal/SSH) version works, and the
graphical app (Flutter) runs on Linux, Windows and Android; macOS and iOS
are not set up yet.

## Platforms

Linux, Windows, macOS, Android and iOS. Console mode (terminal and SSH) and
graphical mode (including on Windows through RDP from a phone).

## Workspace layout

- `crates/aued-core` — text buffer, cursor, selection (also by columns),
  undo/redo, search, line edits (duplicate and delete lines), file I/O,
  and tabs shown in one or two views. All
  editing logic lives here.
- `crates/aued-tui` — console front end (ratatui + crossterm), binary `aued`.
- `crates/aued-ffi` — C-style API over aued-core for the Flutter app (shared
  library `libaued_ffi`; static for iOS). See the notes at the top of its
  `src/lib.rs` for the rules on handles, text, positions and errors.
- `app/` — Flutter GUI, calling aued-ffi through `dart:ffi` (in progress;
  see `app/README.md` to run, test and build it for Linux, Windows and
  Android).
- `i18n/` — translation files (English default, Spanish, Simplified Chinese).

## Building

```sh
cargo build
cargo run --bin aued -- [-r|--read-only] [--no-mouse] [--lang en|es|zh-CN] [file]
```

Without a file, aued opens an empty, untitled document; Ctrl+S then shows
the same file browser to pick a folder, where you type the new name (or pick
an existing file to overwrite, after confirming). With a file that doesn't exist yet, it is created on the
first save. Ctrl+O opens a file browser: move with the arrows, Enter opens a
file or folder, Backspace goes up, and typing filters the list (or offers to
create a new file with that name).

With unsaved changes, Ctrl+O and Ctrl+Q (quit) ask first, on the status
line: S (or Y) saves, then opens or quits; D discards the changes and goes
on; Esc or any other key cancels. Saving an untitled file this way goes
through the browser, and the open or quit follows once it is saved there;
leaving the browser, or a save that fails, cancels it.

F10 or Ctrl+H shows the list of shortcuts. It fits any screen width: long
lines wrap, under the description column when there is room. ↑/↓, PgUp/PgDn,
Home/End and the mouse wheel scroll it, and the status bar shows the position
(for example `13–24/46`) when it doesn't fit. Esc, F10, Ctrl+H or a click
closes it.

## Languages

aued is translated into English, Spanish and Simplified Chinese. To change
the language, open the help (F10 or Ctrl+H) and press Tab; the choice is saved
in a small settings file:

- Linux and others: `~/.config/aued/settings` (or `$XDG_CONFIG_HOME/aued/settings`)
- macOS: `~/Library/Application Support/aued/settings`
- Windows: `%APPDATA%\aued\settings`

The language used is, in order: `--lang es` (or `en`, `zh-CN`) on the
command line, the saved choice, the system language (`LANGUAGE`, `LC_ALL`,
`LC_MESSAGES` or `LANG`), and English. The texts live in `i18n/` and are built
into the binary.

## Cursor line

The cursor's line number is bold and the others are dim. On terminals with
256 colors (`TERM` ending in `256color`, or `COLORTERM=truecolor`), the
cursor's line, every row of it when it wraps, also gets a background a
shade off the terminal's own: a little lighter on a dark background, a
little darker on a light one. The selection and search matches show on top
of it. aued asks the terminal for its background color when it starts
(OSC 11, which GNOME Terminal, xfce4-terminal, Ptyxis, xterm, kitty,
Konsole, foot and tmux answer, over SSH too). A terminal that doesn't tell
gets the gray `COLORFGBG` points to, or no background, only the bold
number. Set `console_background = light` (or `dark`) in the settings file
to choose the gray yourself. `line_highlight = off` turns all of this off,
in the console and in the graphical app alike (View ▸ Highlight current
line).

## Mouse

Click moves the cursor, drag selects, double-click selects a word and the
wheel (or a swipe in Termux) scrolls. In the file browser, click a row to select it
and click it again (or double-click) to open it. While aued uses the mouse, hold Shift
for the terminal's own selection, or start aued with `--no-mouse`.
aued asks the terminal only for clicks, drags and the wheel, not for every
movement of the pointer, and drops any input left unread when it quits.

## Column selection

Ctrl+B starts a column selection at the cursor (Ctrl+B again or Esc ends
it), and the arrows then draw a rectangle across lines; Alt+Shift+arrows
start or grow one anywhere, where the terminal passes them through.
Columns are counted as on screen, so a Chinese character takes two, and a
corner can go past the end of a short line. While it is active:

- typing, Backspace and Delete act on every line at once (a block with no
  width is a cursor on all of them, handy to add `- ` or `#` to many
  lines); lines too short to reach the column are padded with spaces;
- Ctrl+C copies its piece of each line, one per line;
- Ctrl+V (or a terminal paste) puts the text on every line, or one line
  on each when it has as many lines as the block; other text is pasted
  at the cursor as usual;
- each change undoes as one step; Enter, a click or Ctrl+Z ends it.

## Duplicate and delete lines

Ctrl+D duplicates the cursor's line right below it, the cursor moving to
the copy at the same column; Ctrl+E deletes the line with its line break,
the cursor keeping its column on the line that moves up. With a selection
or a column selection they act on every line it covers (and a duplicated
selection moves to the copy). Each is one undo step, keeps the file's own
line breaks, and is blocked in read-only mode (Ctrl+L).

## Keys in Termux

Over SSH from a phone, Termux shows a bar of extra keys above the
keyboard. These two rows suit aued: arrows, Home/End and PgUp/PgDn to
move, F8 (mark), F10 (help) and one-tap Save, Undo and column selection.
Put them in `~/.termux/termux.properties` (a `\` at a line's end goes on
on the next line), then run `termux-reload-settings`:

```properties
extra-keys = [ \
  ['ESC', 'CTRL', 'ALT', 'HOME', 'UP', 'END', 'PGUP', \
   {macro: 'CTRL s', display: 'Save'}], \
  ['F8', 'F10', {macro: 'CTRL b', display: 'Col'}, \
   'LEFT', 'DOWN', 'RIGHT', 'PGDN', {macro: 'CTRL z', display: 'Undo'}] \
]
```

CTRL and ALT apply to the next key, typed or tapped, as in aued's own key
bar in the app: CTRL then `g` goes to a line, CTRL then `q` quits.

## Clipboard

Copying sends the text to the terminal through OSC 52, which works over SSH
in terminals that support it (e.g. Termux, Windows Terminal). On a local
Linux desktop aued also uses `wl-copy` (Wayland) or `xclip` / `xsel` (X11),
because some terminals, such as xfce4-terminal and GNOME Terminal, ignore
OSC 52. If none is installed, install `wl-clipboard` or `xclip`. macOS uses
`pbcopy`.

## The file's path

To paste where a file is (in a chat, a terminal or another program):

- **Console:** Alt+P (or Esc then P) asks `1` for the file's full path
  (`/home/ana/docs/notas.txt`) or `2` for its folder (`/home/ana/docs`),
  and copies it as Copy does (above). A file never saved says so.
- **App:** File ▸ Path, a tab's right-click menu (for that tab, even if
  it isn't the one shown) and Alt+P (the same menu, at the cursor) have
  Copy full path, Copy folder path and, on desktops, Open containing
  folder: the file manager with the file selected on Windows and macOS,
  its folder on Linux. They are greyed for a tab never saved.

## Find in all tabs

In the app, Ctrl+Shift+F, **Search ▸ Find in all tabs…** or **All tabs** in
the find bar looks for a text in every open tab, ignoring case and accents:
the selected text, or one you type and Enter. The matches are listed by
file below the text (on a phone, over it), with their line numbers; click
a file's name to fold it.

A click, or ↑/↓ and Enter, goes to a match and selects it; F4 and Shift+F4
go to the next and the previous one, from the text too. The list keeps up
as you edit, stops at 5000 matches, and is kept in memory only. Esc in it
closes it, and its top edge drags to resize it.

## Text encodings

Most files are UTF-8, and every new one is. A file in another encoding
opens in it and is saved back in it, so the programs that made it still
read it:

- **UTF-16** (little- or big-endian), when it starts with its byte order
  mark, as Windows Notepad's old "Unicode" and PowerShell write it.
- **Windows-1252** for any other file that isn't UTF-8, such as logs and
  CSV files from Windows programs (`é ñ € • “ ”`). Every byte is a
  character there, so such a file always opens and is saved back byte for
  byte.

The status bar shows the encoding, as `[Windows-1252]`. If the text gets a
character the encoding can't hold (such as Chinese or an emoji in a
Windows-1252 file), saving asks first to save it as UTF-8 instead; no
means nothing is written. In the app, **File ▸ Save as UTF-8** changes it
on purpose. A file with NUL bytes that isn't UTF-16 is binary data, not
text, and isn't opened. Encrypted files are always UTF-8 inside.

## Images and Export as HTML

In the app, Ctrl+V with a screenshot on the clipboard (and no text), or
**Edit ▸ Insert image…**, saves the image in a folder beside the file
(`notes.images/` for `notes.txt`) and adds a line of its own,
`![](notes.images/screenshot-….png)`, as Markdown writes it. The file stays
plain text; the app shows the image below that line, and the console
shows the line as text. An untitled tab is saved first.

To use an image somewhere else, right-click it (or its line), or use the
Edit menu: **Copy image** puts the image itself on the clipboard, to paste
in a chat, an email or a document, and **Save image as…** writes it to a
file of its own. From an encrypted file the image comes out decrypted;
saving it asks first.

**File ▸ Export as HTML…** writes one `.html` file with the text (its
lines and spaces as written) and its images inside, to share or keep.
Open it in a browser; **Print ▸ Save as PDF** there makes a PDF, with no
image split across pages. The export of an encrypted file is not
encrypted, so the app asks first.

## Encrypted files

aued opens and saves files encrypted in the age format
(age-encryption.org/v1), either with a key or with a password:

- **Key:** the post-quantum hybrid key type, ML-KEM-768 + X25519 to wrap
  the file key and ChaCha20-Poly1305 for the text. Files open with `age`
  1.3 or later, and keys from `age-keygen -pq` work.
- **Password:** age's scrypt mode. The password is stretched by scrypt
  (about a second of work on the device that saves) into a 256-bit key,
  and the text is again ChaCha20-Poly1305. With no public key involved,
  a quantum computer has nothing to break but the password itself, so
  **use a long one** (five or six random words). `age -d` opens these
  files with the password.

- To encrypt a file, save it with a name ending in `.age` (Save as, or
  Ctrl+S on an untitled file or one started as `aued notes.age`). The
  console asks `1` = my key, `2` = a password; the app asks the same in
  a dialog (where `1` and `2` work too).
- Easier still, without knowing that rule: **Alt+S** in the console (or
  Esc then S) and **File ▸ Save encrypted…** in the app open Save as
  with `.age` already added to the file's name (`notas.txt` →
  `notas.txt.age`; added back if typed without it) and always ask
  `1` / `2`, so they also switch an encrypted file between the key and
  a password. The plain file stays on disk until you delete it; the
  status line says so.
- With the key: the first time, aued makes a key in `key.txt` next
  to the settings file (readable only by you on Linux and macOS) and says
  where it is. **Keep a copy of it somewhere safe: without it the files
  can't be opened.** To use a key you already have, put it in that file
  (`age-keygen -pq -o key.txt`).
- With a password: type it twice (it shows as `*`, or hidden dots in the
  app, which can show it). **If you lose it, the file can't be opened.**
  While you type it, aued rates it as a guide: weak (and why: too short,
  under 10 characters; one of the most used; too many repeats or
  sequences; or too plain for its length), acceptable or strong. A weak
  one asks before it is used (the console after the first entry, `y`
  to go on; the app on OK, where No goes back to change it). It is a
  rough estimate, not a guarantee: random words beat any rule.
  Opening the file asks for it, also for a file named on the command
  line; a wrong one asks again, and Esc (Cancel) opens nothing. aued keeps it in memory while the file is
  open, so Ctrl+S saves with it again without asking.
- Opening a file encrypted to the key decrypts it with that key, whatever
  its name; the status bar shows `[ENCRYPTED]`. Ctrl+S saves it encrypted
  again (with the key or the password it had), and
  once encrypted a document stays encrypted under any name it is saved as.
  The new file is written beside the old one and then moved over it, so a
  failed save never leaves half a file.
- If the key is missing or is not the one the file was encrypted to, aued
  says so and opens nothing.
- The text is in plain form in memory and in the clipboard while you edit.
- In the app, an encrypted tab (and the file in the list of open files on
  a phone) shows a key icon, for the key and for a password alike.
- In the app, an image pasted or inserted into an encrypted file is
  encrypted the same way (to the key, or with the file's password) before
  it is written, as `notes.txt.images/shot.png.age` beside
  `notes.txt.age`; each is an age file that `age -d` opens too. It is shown
  decrypted in memory only. With a password, each image takes about a
  second to open (read in the background, one at a time). An image keeps
  the encryption it was saved with: after switching a file from a password
  to the key, its older images no longer open and show as their text line.

This uses the `age` crate (MIT OR Apache-2.0, by str4d), behind the
`encryption` Cargo feature, on by default. It brings about 130 crates,
all under permissive licenses (mostly MIT / Apache-2.0, plus BSD-3-Clause,
Unicode-3.0 and Unlicense). To build without it:
`cargo build -p aued-core --no-default-features`. The app lists every
crate built into its library, with its license, in Help ▸ About ▸
Licenses; `crates/aued-ffi/licenses/collect.py` writes that list and must
be run again when a dependency changes.

### Backing up your key

The key lives only in `key.txt` on this computer: a new computer or a
formatted disk loses it, and with it every file encrypted to it. In the
app, File ▸ Encryption key:

- **Back up key…** writes a copy (`aued-key-backup.age` by default)
  wherever you choose, such as a USB stick or a cloud folder, encrypted
  with a password you type twice (rated as above; make it strong, since
  the copy may be kept online). The first time a key is made, a dialog
  says where it is and offers this right away.
- **Restore key…** takes such a backup (asking its password) or a plain
  key file (as from `age-keygen -pq`) and makes it the key, so its files
  open again. If you already have a different key it asks first, and
  keeps the current one as `key-old.txt` beside it, never deleting it.
  Tabs already open keep the key they were opened with until closed.
- **Where is my key?** shows the full path of `key.txt`, with a button
  to copy it.

In the console, **Alt+K** (or Esc then K) does the same: `1` backs up
(the file browser offers `aued-key-backup.age`, then the password is
typed twice), `2` restores (pick the file in the browser; a different
key in use asks `(y/n)` first), and `3` shows where the key is and
copies its path to the clipboard. When a save makes the key, the
console asks right away whether to back it up.

The backup is an ordinary age file: `age -d aued-key-backup.age` opens
it too, with its password. Keep the backup and its password apart from
this computer, and the password apart from the backup.

## Unsaved changes

The app keeps the text of every tab with unsaved changes on disk as you
work, so quitting doesn't ask about them, and closing it, a crash or
turning the computer off loses nothing: they come back next time,
marked unsaved, as in Notepad++. View ▸ Keep unsaved changes turns it
off (it's on by default).

- They are kept beside the settings, in `unsaved/` (on Windows
  `%APPDATA%\aued\unsaved`), one numbered folder per running aued,
  each with a `session` list of its tabs and a copy of each changed
  tab's text. Two aued running at once never write over each other.
- **Encrypted tabs are never written in plain text:** a tab encrypted
  to the key is kept encrypted to it, and one with a password is kept
  encrypted to your key, or not at all if you have none (quitting then
  asks about it). Such a tab comes back as an untitled tab named after
  its file: save it again, with its password.
- **Plain tabs are kept in plain text** in that folder, readable only by
  you on Linux and macOS, and by your user on Windows, like the settings
  and the key. Turn the setting off if that's not wanted.
- A file that is gone comes back as an untitled tab with its text; one
  changed on disk since comes back with your changes, and a dialog lists
  both.

**Moving to another computer:** File ▸ Settings folder… shows where
the folder is, with buttons to open it in the file manager (on desktops)
and to copy its path. Copy the whole `aued` settings folder
(`settings`, `key.txt` and `unsaved/`) to the same place on the new one,
with aued closed on both. Your settings, your key and your unsaved tabs
come along; files at paths the new computer doesn't have come back as
untitled tabs. That folder holds your key: keep the copy as safe as
the key itself (or move the key with a backup, see above). On Android and
iOS the folder belongs to the app and can't be copied out this way; the
dialog shows where it is, without Open folder.

## Testing

```sh
cargo fmt
cargo clippy
cargo test
```

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
