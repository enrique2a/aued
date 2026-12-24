# aued — Flutter app

The graphical interface of aued. The editing logic lives in Rust
(`crates/aued-core`); the app calls it through `crates/aued-ffi` with
`dart:ffi` and the hand-written bindings in `lib/src/aued_ffi.dart`. Texts
come from the same `i18n/*.ftl` files as the console, through the library.

Work in progress. What works:

- Tabs, like a browser's: each holds one file with its own cursor,
  selection, undo history and scroll position. Ctrl+T, + or a double-click
  on the strip's empty space for a new tab, right after the active one,
  Ctrl+O to open, Ctrl+W or × to close (asking first if there are unsaved
  changes; the middle button closes too), Ctrl+Tab and Ctrl+Shift+Tab or a
  click to switch, Ctrl+1 to Ctrl+8 for that tab and Ctrl+9 for the last,
  and drag to reorder (a long press first on phones). A
  dot marks unsaved tabs; the strip scrolls when there are many: with a
  finger or touchpad, the mouse wheel (up and down move it sideways), or
  the scroll bar along its bottom (always there with a mouse; on touch
  screens it shows while the tabs move). Opening a file that is already
  open switches to its tab, and a file opened from an empty untitled tab
  takes its place. Closing the window, Ctrl+Q or Quit in the File menu
  asks first if anything is unsaved (iOS has no Quit: apps there don't
  close themselves).
- Unsaved changes: closing a tab, or quitting, asks about each unsaved
  tab in turn, showing it: "notes.txt has unsaved changes" with Cancel
  (also Esc or a tap outside), Discard and Save. Cancel closes nothing
  and stops there; Discard closes without saving; Save (the default, so
  Enter saves) saves first and then closes. An untitled tab goes through
  Save as, and the close goes on once it is saved there; leaving Save as
  without saving, or a save that fails, keeps the tab open.
- A double-click on a tab, or Rename… in its menu, renames it: an
  untitled tab takes the name (shown on the tab and offered by Save as),
  and a tab with a file has the file renamed in its folder, its unsaved
  changes still unsaved. A name already taken, or one with `/` or `\`,
  is refused; a locked tab isn't renamed.
- A right-click on a tab shows its menu, acting on that tab: Rename…, Close,
  Close others, Close tabs to the right or to the left (asking about each
  unsaved one; Cancel stops there), Move to start and Move to end, Open in
  other view; then First tab, Last tab and Go to tab… (a number from 1),
  which go to a tab whichever was clicked.
- Split views (groups), as VS Code and Notepad++ have: on a desktop,
  Ctrl+\\ or View ▸ Split right adds a view to the right, up to 5
  columns, and View ▸ Split down stacks one below the current view, up
  to 3 in a column; Unsplit goes back to one view, which gathers every
  tab. Each view has its own tab strip: new tabs and opened files go
  into the view being edited, and Ctrl+Tab, Ctrl+1 to Ctrl+9, Go to tab,
  the list of open files and a tab's menu (Close others, to the left or
  right, Move to start or end) work on that view's tabs. A new view
  shows the current tab from the same place: a file in two views is one
  document, with one undo history and a cursor, selection and scroll
  position in each; typing in one changes the other at once, which
  stays on its text. Closing a tab in one view leaves it open in the
  others (without asking, even if unsaved); the last copy asks about
  unsaved changes, and a view whose last tab closes goes. A tab's Open
  in other view shows it in the next view, splitting first if needed;
  its Move to… and Clone to… ask where (another view, by number and the
  file it shows, or a new view to the right or below) and move the tab
  there, out of its view, or show it there too. A tab dragged out of
  its strip and let go over another view moves there.
  A click or tap on another view edits there, the cursor where it was
  clicked; F6 or View ▸ Next view goes to the next view and Shift+F6 to
  the previous one; the strip of the view being edited marks its tab in
  the theme's color, the others in grey. The lines between views drag
  to resize them (a double click evens out the two beside it). A narrow
  view's strip keeps its + button, leaving Open, Save, Undo, Redo and
  the list (still in the menus) out. Phones split in two, one above the other
  (Ctrl+\\ again unsplits).
- Unsaved changes are kept, as in Notepad++: while View ▸ Keep unsaved
  changes is on (the default; saved as `keep_unsaved`), every few
  seconds, when the window loses focus or the app goes to the
  background, and on quitting, aued writes the text of each tab with
  unsaved changes beside the settings, so quitting doesn't ask about
  them and they come back next time, marked unsaved (an untitled tab
  with its name; undo goes back to the file's text). Only tabs it
  couldn't keep (a password tab when there is no key) are still asked
  about; closing a single tab still asks. With Reopen files at start
  off, only the tabs with changes come back. Files gone or changed on
  disk since are listed in a dialog. Turning the setting off asks, then
  deletes what was kept. See "Unsaved changes" in the main README.
- One aued at a time per screen or session, since tabs are how it holds
  several files. On Linux and Windows, launching aued again on the same
  screen (from a file manager's Open with, the menu or a terminal)
  hands its files to the aued already open, which comes to the front,
  and quits; without files, it only brings it forward. Each screen or
  session counts apart: the local screen, each `ssh -X` connection
  (Linux) and each remote desktop session (Windows). When aued is
  already open in another of yours, a new one asks first: Bring its
  tabs here (the default: the other one keeps its changes and closes,
  and its tabs, views and unsaved changes open here), Open another one
  here (each keeps its own tabs and changes), or Cancel. One with
  changes it can't keep (a password tab with no key) doesn't close,
  and says why on its screen. Android and iOS already keep one aued,
  and macOS does on its own; the console is not affected.
- The views come back next time as they were left: their columns and
  rows, their sizes, the one being edited and, while View ▸ Reopen files
  at start is on (saved as `reopen_files`), each view's files, in order,
  showing the one it showed. Untitled tabs and files with a password
  aren't kept; a file that can't be opened any more is left out, and the
  status line says how many were. Files named on the command line (or
  opened with aued from a file manager) open in the view being edited,
  shown. Everything is kept in the `layout` setting as it changes, so it
  holds even if aued doesn't close normally. Off, the views and sizes
  still come back, each on the tab aued starts with.
- Open and Save buttons at the end of the strip, before the list button
  and +: Open shows the file browser as Ctrl+O does, and Save saves as
  Ctrl+S does (asking for a name if the tab is untitled); Save is shown
  in the theme's color while the active tab has unsaved changes. After
  them, Undo and Redo buttons (as Ctrl+Z and Ctrl+Y), greyed out when
  there is nothing to undo or redo or the tab is locked; each view's
  strip undoes in its own tab. They show on every desktop, but on a
  phone or tablet only from 520 px wide (landscape, tablets), so a phone
  in portrait keeps its room for tabs and undoes with the key bar's ↶ or
  the edit panel. On touch screens these buttons, the list, + and ⋮ are
  narrower (40 px), to leave the tabs room.
- The list button beside + (with the number of tabs), or Open files… in
  the File menu, lists every tab with its number and folder, scrolled to
  the active one: tap one to switch, × to close it, a long press for the
  tab's menu. The field at its top filters the list by name or folder
  (ignoring case and accents) or by number, and Enter switches to the
  first tab shown; on a desktop it has the keys at once. On phones it is a sheet
  from the bottom, and the strip, its
  close buttons and the menus are sized for fingers (menus leave out the
  shortcut keys, and the status line the help hint; Help is in the menus).
- The edit panel, for fingers: a round button over the text opens, in its
  place, a panel of large buttons in three sections. Move: arrows, words,
  pages, line start, middle and end, document start and end, go to line.
  Select: mark start, column select, select word, line or all, copy word, line, the line
  above or below, line number, line #…. Edit: undo, redo, cut, copy, paste, delete
  ahead, duplicate line, delete line, find, replace, read-only. Arrows and delete repeat while held;
  the panel never takes the focus, so the keyboard stays up. Drag it by
  its handle, and the button too, anywhere over the text; it starts near
  the top left, 5 lines down and 120 px (about 3 cm on a desktop screen)
  from the left, and a double tap on the grip ⠿ takes it back there.
  Whether it is open and where it is are kept for next time
  (`edit_panel_open`, `edit_panel_pos`). Edit panel in the View menu turns
  it on or off (saved as `edit_panel`); it starts on for Windows over
  remote desktop (RDP) and off elsewhere: phones have the key bar, whose
  panel button opens it. On a
  desktop its keyboard button turns Keyboard space on and off, at the last
  size chosen (a third at first).
- The key bar, as SSH apps have: two rows of keys docked above a phone's
  keyboard (at the bottom when it is hidden): Esc, Ctrl, Alt, Shift,
  Home, ↑, End, PgUp; the edit panel, Undo, Paste, ←, ↓, →, PgDn and ⌨,
  which hides the keyboard or brings it back. A tap on Ctrl, Alt or
  Shift turns it on for the next key (lit), a long press until it is
  tapped again (filled); with Ctrl or Alt on, a letter typed on the
  phone's keyboard is a command (Ctrl then `s` saves, Ctrl then `b`
  starts a column selection), and the bar's own keys take them too
  (Shift with an arrow selects, Ctrl a word at a time, Alt+Shift draws a
  column). Arrows repeat while held, and the bar never takes the focus,
  so the keyboard stays up. Key bar in the View menu turns it on or off
  (saved as `key_bar`); it starts on for phones and off for desktops.
- Keyboard on tap in the View menu (phones): on at first, a tap on the
  text brings up the keyboard. Off (saved as `keyboard_on_tap`), a tap
  only moves the cursor and the app starts without it; it comes with the
  key bar's ⌨ or Show keyboard at the top of the long-press menu, and
  stays up while typing. A locked tab (Ctrl+L) never brings it up on a
  tap, whichever the setting; ⌨ still does. The long-press menu starts
  with Show keyboard (Hide keyboard while it is up) and Keyboard on tap,
  checked when on: the same setting as in the View menu.
- Keyboard space in the View menu (desktops only) leaves a band at the
  bottom of the window, Off or 25%, 33%, 40% or 50% of its height, for a
  phone's on-screen keyboard over remote desktop, which the app can't see.
  The text, status line and panel stay above it. It shows while typing in
  the text or the find bar, a tap on it hides it until a size is chosen
  again, and the size is saved as `keyboard_space`.
- Editing: typing, including Chinese through the system's input method;
  arrows, Home/End, PgUp/PgDn, Ctrl+arrows, Ctrl+Z/Y; click, drag and
  double-click; the wheel, and a finger drag scrolls.
- The input method (a phone's keyboard, pinyin) sees the cursor's line,
  up to 1000 characters each side, with the cursor or selection, as in
  a text box: what it does there is done to the document (typing,
  Backspace, a word replaced by a suggestion or a correction as one undo
  step, a sentence from voice, the cursor moved by a swipe on the space
  bar), and the editor's own moves and edits are passed back to it. Text
  being composed, as pinyin, is shown underlined at the cursor and
  reaches the document when chosen; a word already there that the
  keyboard marks for suggestions stays in the document.
- Keyboard suggestions in the View menu (phones): on at first, the
  keyboard shows suggestions, corrects words, checks spelling and
  grammar, and takes voice typing (Gboard refuses voice where it is told
  not to suggest). Off (saved as `keyboard_suggestions`), it is asked to
  leave what is typed alone, as for code. Desktops' input methods are
  left as they were.
- Ctrl+S saves (asking where for an untitled document) and Ctrl+Shift+S
  is Save as. Open and Save as use the console's file browser (shared
  through the library): type a name, ↑/↓ and Enter to go into folders,
  Backspace to go up. A name that doesn't exist yet opens as a new file,
  created by the first save. An existing file asks before it's replaced,
  in a dialog where y (s in Spanish) or Yes replaces and n, Esc, Enter or
  No goes back.
- View ▸ System file dialogs (Linux and Windows): Open and Save as use
  the system's own dialogs instead (on Linux GTK's, or the desktop's
  through its portal; on Windows Explorer's), starting in the current
  file's folder. Open takes several files at once, each in its own tab;
  Save as offers the tab's name, and the dialog itself asks before
  replacing a file. On at first, except over remote desktop, where the
  browser's large rows suit a finger; saved as `system_file_dialogs`. If
  the dialog can't be shown, the browser is used.
- A scroll bar at the right: dragging its thumb scrolls (showing the
  line it reaches, as "Line 550,000 of 1,117,000"), and pressing the
  track moves a screen, repeating while held; the cursor stays where it
  is. With a mouse it is always there; on touch screens it shows while
  scrolling and fades, with a finger-sized thumb. It counts lines, not
  pixels, so a big file needs no measuring. Its track marks the cursor's
  line, and while Find is open the lines with matches (the current one
  stronger), at most one mark per pixel so a million matches stay
  quick.
- Ctrl+F finds, highlighting every match while typing and ignoring case
  and accents, with a counter; Enter and Shift+Enter (or the arrows) go to
  the next and previous match, Esc closes. Ctrl+R adds a replace field:
  Tab switches fields, Enter replaces and goes on, Ctrl+A replaces all as
  one undo step. Each tab keeps its own search.
- Ctrl+G goes to a line.
- The cursor's line has a soft background across the text and a bold
  line number, fainter while typing elsewhere (as in the find bar); the
  selection and search highlights are drawn over it. View ▸ Highlight
  current line turns it off (saved as `line_highlight`).
- Selecting a word or other text on one line (2 characters or more, not
  only spaces) highlights the other places with it, with a soft
  background and marks on the scroll bar, ignoring case and accents as
  Find does; a moment after the selection stops changing, so a drag
  stays smooth. Not while the find bar shows its own matches, nor for a
  column selection; the other view of a split on the same tab shows them
  too. View ▸ Highlight selection matches turns it off (saved as
  `selection_matches`).
- Line numbers down the left; on a phone the column is narrower, its
  numbers a little smaller than the text. View ▸ Line numbers hides them
  (in both views of a split), the text then starting at the edge (saved
  as `line_numbers`).
- Word wrap: on at first, lines wrap at the window's width. Alt+Z or
  View ▸ Word wrap turns it off: each line is then one row, and the view
  scrolls sideways to follow the cursor, with Shift+wheel, a trackpad or
  a finger, or the scroll bar below the text (always there with a mouse,
  showing while scrolling on touch screens; drag its thumb, or press the
  track to move a screen). How far it scrolls comes from the widest line
  in view, so a big file stays fast. Saved as `word_wrap`.
- View ▸ Theme: System (the default: light or dark as the system is,
  changing with it), Light or Dark, applied at once and saved as
  `theme`. The text, line numbers, cursor line, selection and search
  highlights all follow it.
- Encrypted files: Save as with a name ending in `.age` asks how to
  encrypt the tab: with the post-quantum age key, made the first time in
  `key.txt` next to `settings` (the status line says where: keep a copy),
  or with a password, typed twice. Encrypted files open with the key or
  ask for their password (a wrong one asks again), show a key icon on
  their tab and stay encrypted. File ▸ Save encrypted… does the same
  without having to know the rule: Save as with `.age` already added to
  the name (`notas.txt` → `notas.txt.age`; added back if typed without
  it, asking before replacing a file of that name), and it always asks
  the key or a password, so it can also switch an encrypted tab from one
  to the other. The plain file a tab came from stays on disk, and the
  status line says so. File ▸ Encryption key has Back up key… (a copy
  encrypted with a password, wherever you choose), Restore key… (a
  backup or a plain key file; asks before replacing a different key,
  which is kept as `key-old.txt`) and Where is my key?; the first time
  a key is made, a dialog offers the backup. See "Encrypted files" and
  "Backing up your key" in the main README.
- View ▸ Language: English, Español or 中文, each name in its own
  language; the same choice as in help, applied at once and saved in
  `settings`.
- Zoom: Ctrl++ (or Ctrl+=, or Ctrl+Shift+0 where Shift+0 types "=", as on
  Spanish keyboards) and Ctrl+- make the text and line numbers
  bigger or smaller, from 50% to 300% in a browser's steps; Ctrl+0 goes
  back to the default zoom, Ctrl+wheel and a two-finger pinch (on touch screens,
  snapping to the nearest step) zoom too, and the View menu has Zoom in,
  Zoom out and Reset zoom (showing the zoom). Tabs, menus and the panel
  keep their size. Each tab has its own zoom: zooming changes only the
  tab being edited, and split views draw each tab at its size. The same
  file shown in two views has a zoom in each, and a tab moved or shown
  in another view (or split) starts there at the zoom it had. New tabs
  (and every tab after a restart) open at the default zoom, which View ▸
  Use this zoom for new tabs sets from the current tab (saved as
  `zoom`); Reset zoom goes back to it. A tab at another zoom shows it at
  the right of the status line (a click resets it).
- F8 or Ctrl+K marks where a copy starts (or cancels the mark); Ctrl+C
  copies from it, or a mouse or Shift selection, to the system clipboard;
  with neither, Ctrl+C (and Copy in the menus and the edit panel, so
  never greyed out) copies the cursor's word as Alt+W does, the status
  line saying which ("Copied word: hola"). The console's Ctrl+C does
  the same.
  Alt+W copies the current or next word, Alt+L the line, Alt+↑/↓ the
  previous or next line; Ctrl+V pastes. Alt+M goes to the middle of the
  line, Alt+B/F by words.
- Column selection: Ctrl+B (or Column select in the Edit menu, the
  right-click menu or the edit panel) starts a block at the cursor and the
  arrows, also the panel's, draw it; Alt+Shift+arrows, or Alt+drag with
  the mouse, draw one at once (a corner can go past the end of a short
  line). Typing, Backspace, Delete and Ctrl+V then act on every line (a
  block with no width shows a bar on each line where the text goes);
  Ctrl+C or Ctrl+X copy or cut its piece of each line; Esc, a click or
  Enter end it. See "Column selection" in the main README.
- Typing, Enter, Backspace, Delete or pasting replaces a selection made
  with the mouse, Shift, a long press or the menu, as one undo step. The
  F8 mark isn't a selection in this sense: it stays while editing.
- Ctrl+X cuts the selection (or from the mark) and Ctrl+A selects all.
  A right-click, or a long press on a touch screen (which selects the
  word under the finger first), shows Go to line (Ctrl+G), Undo, Redo,
  Cut, Copy, Copy line
  number (the cursor's, as `1234`, or a selection's lines, as
  `1234-1240`), Copy word (the word clicked or pressed), Copy line,
  Copy line #… (asks for a number, the cursor's line to start with, and
  copies that line without its break; the cursor and view stay put, as
  handy over RDP from a phone; also in the Edit menu and the panel),
  Paste, Duplicate line and Delete line (see below),
  Select all, Select word and Select line (with its line break, so Cut
  takes the whole line out), greyed where they can't act, as in a
  locked tab. From the keyboard, the Menu key or Shift+F10 opens it just
  below the cursor (at the text's top left if the cursor is out of
  sight), Copy word then taking the cursor's word; F10 alone is still
  help.
- Ctrl+D duplicates the cursor's line right below it, the cursor moving
  to the copy at the same column; Ctrl+E deletes the line with its line
  break, the cursor keeping its column on the line that moves up. With a
  selection or a column selection they act on every line it covers (a
  duplicated selection moves to the copy). Each is one undo step and
  keeps the file's own line breaks. Both are also in the Edit menu, the
  right-click menu and the edit panel's Edit section, work with the key
  bar's Ctrl, and are blocked in a locked tab.
- Ctrl+L locks the tab against edits (a lock on the tab, [READ-ONLY] in
  the status line); moving, finding, copying and saving still work.
  `-r` / `--read-only` on the command line locks the files it opens.
- Help ▸ About aued shows the version (the Rust library's, as in
  Cargo.toml), the author, the license, and the repository's address
  with a Copy link button; Licenses lists Flutter's and the packages'
  licenses, and those of the Rust crates built into the library (written
  to `crates/aued-ffi/licenses/third-party.txt` by `collect.py` there).
- F10 or Ctrl+H shows help: every key, and the language (English,
  Español, 中文). A new language applies at once and is saved in the same
  `settings` file the console uses.
- Menus, for when the keys aren't known or at hand: on a desktop a menu
  bar (File, Edit, Search, View, Window, Help) above the tabs, with each
  command's keys beside it; on a phone the same menus behind the ⋮
  button at the right of the tabs, as a panel from the bottom: File,
  Edit… as large rows, and one tapped shows its entries in their place
  (a submenu, such as Theme, likewise), with ‹ at the top (or Back, or
  Esc) to go up a level. The panel takes at most half the screen, so the
  text it acts on stays in view: as it opens, the cursor's line scrolls
  into the half above it if the panel would cover it, and the panel's
  top shows that line's number and the start of its text ("Line 12 ·
  hola mundo"). Its shade over the text is light, so the text can be
  read. It stays within the screen's safe area, above the navigation bar
  and clear of the notch and the iPhone's home indicator, and a menu
  longer than the panel scrolls inside it. File has New tab, Open, Open recent,
  Open files, Save, Save as, Close tab and Quit; Edit has undo, the
  clipboard, selecting, the mark, the copy commands, Duplicate line, Delete line and Read-only; Search
  has Find, Replace and Go to line; View has Line numbers, Highlight selection matches, Split right, Split down,
  Unsplit, Next view, Reopen files at start, Edit panel, Key bar, System file dialogs (desktops), Keyboard on tap and Keyboard suggestions (phones),
  Keyboard space and Full screen; Window sizes the window, has First tab, Last tab and
  Go to tab…, and lists the tabs to switch to. Open recent lists the last 10 files opened or saved (also from the
  command line), newest first; they're kept in a `recent` file next to
  `settings`, one path a line, and a file that is gone is taken out of the
  list.
- On the desktop the Window menu also sizes the window, for when its
  borders can't be dragged (as over RDP): Maximized, Full screen (also
  F11; Esc leaves it), Larger and Smaller window (a tenth of the screen at
  a time, keeping it on the screen), Fit window to screen, Center window
  (same size, in the middle of the screen) and Move window…, a small pad
  with large ↑ ↓ ← → buttons (or the arrow keys) that move the window a
  twentieth of the screen each time, keeping it on the screen, plus
  Center; it stays open until Done or Esc. The window
  opens at its last size, made to fit if the screen is smaller now, and
  maximized if it was; both are saved in `settings` (`window = 1280x720`,
  `window-maximized = yes`).
- On Android the back button closes the file browser or the search
  first, and then quits, asking first if anything is unsaved. Open,
  Save as and Save encrypted… use the system's picker, which needs no
  permission: the app gets only the documents picked (on the phone,
  Google Drive, a USB stick…), several at once for Open. Ctrl+S writes
  a picked document back in place; a tab shows the name the system
  gives it, and Copy path copies that name (the system doesn't tell
  the folder). A Save as that is cancelled, or fails, takes away the
  empty document the picker made.
- Picked documents, and those other apps open in aued with lasting
  access, are in File ▸ Open recent (by name) and come back at the next
  start like files: in their views, and with their unsaved changes,
  saying so if one changed elsewhere meanwhile (aued compares a
  fingerprint of its bytes). At start, aued reads them again first; one
  gone, or no longer allowed, is not reopened, and its unsaved changes
  come back in an untitled tab under its name. Android keeps access to
  a limited number of documents, so aued gives back the access to those
  no longer open or recent.
- Other apps open documents in aued too: "Open with aued" from a file
  manager, Drive or a mail attachment (text, JSON, XML, scripts and
  `.age` files), and Share (one or more documents, or text, which goes
  to a new untitled tab). There is one aued: if it is running, the
  document comes as a new tab, after the ones restored at start. When
  the sending app allows reading only (as mail attachments often do),
  the tab opens locked and says so, and Ctrl+S makes a copy with Save
  as, even if unlocked. The key's backup and restore still
  use the app's own file browser, in the shared storage
  (`/storage/emulated/0`) after asking once for "All files access", or
  else in the app's folder. The settings live in the app's folder.

The look is Material 3, light or dark as chosen in View ▸ Theme. The
top bar and the key bar share one color, a thin line under the top bar
marks where the text starts, and the active tab is a tone between the
bar and the page. Linux and
Windows desktops and Android are set up; the touch layout for phones
comes next.

## Run (Linux)

```sh
cd app
flutter run -d linux                 # an empty untitled document
flutter run -d linux -a a.txt -a b.txt # open files, each in a tab
flutter run -d linux -a -r -a a.txt    # locked against edits
```

`flutter run` makes a debug build, with the Rust library unoptimized:
several times slower on big files (a search through a million lines
takes seconds). To judge speed, use `flutter run --profile` (no hot
reload) or `--release`.

The Linux build runs `cargo build -p aued-ffi` itself (debug or release,
matching the app) and puts `libaued_ffi.so` in the bundle's `lib/` folder.

## Run and build (Windows)

These steps are for Windows 11 x64.

### Tools (once)

1. Visual Studio 2022 (Community is enough; VS Code is not) with the
   **Desktop development with C++** workload, keeping its defaults (MSVC,
   the Windows 11 SDK and CMake).
2. Rust from <https://rustup.rs>, with the default
   `stable-x86_64-pc-windows-msvc` toolchain.
3. Git for Windows.
4. The Flutter SDK, the same version as on the other machines (3.47 or
   later, which `material_ui` needs), with its `bin` folder in `PATH`.

In a new terminal, check them; `flutter doctor` must show a ✓ for
"Visual Studio - develop Windows apps":

```powershell
rustc --version
flutter --version
flutter doctor
```

### Build

A short path without spaces, such as `C:\src\aued`, keeps CMake happy.

```powershell
git clone https://github.com/enrique2a/aued.git C:\src\aued
cd C:\src\aued
cargo build --release -p aued-tui    # the console: target\release\aued.exe

cd app
flutter pub get
flutter run -d windows               # try it (a debug build, slower)
flutter build windows --release      # build\windows\x64\runner\Release\
```

The Windows build runs `cargo build -p aued-ffi` itself (debug or release,
matching the app) and puts `aued_ffi.dll` next to `aued.exe`. The
translations are built into both programs, so there is no `i18n` folder
to copy. The window code is in `windows/runner/flutter_window.cpp`
(`aued/window`), and in `linux/runner/my_application.cc` for Linux; the
system file dialogs (`aued/dialogs`) are in
`windows/runner/file_dialogs.cpp` and that same Linux file, and reading
an image from the clipboard (`aued/clipboard`, for Ctrl+V with a
screenshot) is in `windows/runner/clipboard_image.cpp`, that Linux file
and Android's `MainActivity.kt`.

### What to copy

The app is the whole `build\windows\x64\runner\Release\` folder; copy it
as it is, for example to `C:\Program Files\aued\`:

```
Release\
├── aued.exe              the app
├── aued_ffi.dll          the Rust core
├── flutter_windows.dll   the Flutter engine
└── data\
    ├── app.so            the compiled Dart code
    ├── icudtl.dat
    └── flutter_assets\   fonts, icons and other assets
```

The console is the single file `target\release\aued.exe`. Both programs
are named `aued.exe`, so keep them in different folders, or rename the
console one (for example to `aued-console.exe`); the name doesn't matter
to it.

Both need the **Microsoft Visual C++ Redistributable x64 (2015–2022)**.
A machine with Visual Studio has it; on another, install
`vc_redist.x64.exe` from Microsoft once, or copy `msvcp140.dll`,
`vcruntime140.dll` and `vcruntime140_1.dll` from `C:\Windows\System32\`
of the build machine next to each `aued.exe`.

Settings are not copied: each user's live in `%APPDATA%\aued\settings`,
made on first use and shared by the app and the console.

### Run

```powershell
aued.exe                    # the app, an empty untitled document
aued.exe notes.txt          # opens a file
aued.exe -r notes.txt       # locked against edits
```

The console runs best in Windows Terminal. To open `.txt` files with the
app from Explorer: right-click a file ▸ Open with ▸ Choose another app,
and pick its `aued.exe`.

### Update

`git pull`, build both again as above, and copy the whole `Release`
folder again, overwriting everything. An old `aued_ffi.dll` left next to
a new `aued.exe` stops the app at start-up with "aued library version N,
but this app needs M".

### Troubleshooting

- `cargo` not found while `flutter build windows` runs: open a new
  terminal after installing Rust, or run `rustup default stable-msvc`.
- `flutter doctor` complains about Visual Studio: in the Visual Studio
  Installer, Modify ▸ tick "Desktop development with C++".
- The app closes at once without a message: the Visual C++
  Redistributable is missing, or the copied folder lacks `data\` or a DLL.

## Run (Android)

Needs the Android SDK and NDK (Android Studio installs both), the Rust
Android targets and `cargo-ndk`:

```sh
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk
```

Then, with a phone connected (USB debugging on) or an emulator running:

```sh
cd app
flutter devices                      # the device id
flutter run -d <device id>           # r reloads, R restarts, q quits
flutter build apk --release          # build/app/outputs/flutter-apk/app-release.apk
```

The release APK holds the library for all three ABIs (arm64, 32-bit arm,
x86_64). For smaller files, one per ABI (most phones want
`app-arm64-v8a-release.apk`):

```sh
flutter build apk --release --split-per-abi
```

To put a built APK on a phone, use `flutter install -d <device id>`, or
`adb install build/app/outputs/flutter-apk/app-release.apk`, or copy the
file to the phone and open it there (Android asks to allow installs from
that app). The release build is still signed with the debug key
(`android/app/build.gradle.kts`): fine for your own devices, but Google
Play needs your own key.

The Gradle build runs `cargo ndk` itself for each ABI (only the device's
one with `flutter run`) and packs `libaued_ffi.so` into the APK. Hot
reload only applies Dart changes: after a change in Rust, the
translations or the Kotlin code, quit and run again. The Android code
is in `android/app/src/main/kotlin/net/aurlen/aued/MainActivity.kt`
(`aued/storage`): the picker (`ACTION_OPEN_DOCUMENT`,
`ACTION_CREATE_DOCUMENT`, keeping access with
`takePersistableUriPermission`) and reading and writing documents through
`ContentResolver`; the core decodes and makes their bytes. What other
apps send (`ACTION_VIEW`, `ACTION_EDIT`, `ACTION_SEND` and
`ACTION_SEND_MULTIPLE`, with the intent filters in
`AndroidManifest.xml`) is read there too and handed to Dart; the
activity is `singleTask`, so it is always the same aued. At start it
reads again the documents the last run left (`readDocuments`) and gives
back the access to unused ones (`tidyAccess`).

## Test

The tests call the real library, so build it first:

```sh
cargo build -p aued-ffi   # in the repository root
cd app && flutter test
```

To use another copy of the library, set `AUED_FFI_LIB` to its path.

## Dependencies

- `material_ui` (BSD-3-Clause, by the Flutter team): the Material widgets,
  which moved out of the framework in Flutter 3.47. It brings
  `cupertino_ui` and `intl` (both BSD-3-Clause) and the SDK's
  `flutter_localizations`, which translates Material's own texts
  (tooltips such as "Close") into Spanish and Chinese.
- The Material Icons font from the SDK (Apache-2.0), through
  `uses-material-design`.
- `flutter_lints` (BSD-3-Clause), for development.

The editing area is the app's own widget over the Rust library, not a
Material text field. No packages are used for the Rust bridge or memory:
the library exports its own `aued_buf_new` / `aued_buf_free`.
