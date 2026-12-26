# English (default language). Every key must exist here first.
# Syntax: see README.md in this folder.

## Help screen (F10 / Ctrl+H)

help-text =
    Ctrl+S          Save (untitled: pick a folder and type a name)
    Alt+S           Save encrypted: the name gets .age; 1 = my key,
                    2 = a password (also switches between them)
    Alt+K           Encryption key: 1 = back up (with a password),
                    2 = restore, 3 = where it is (copies the path)
    Alt+P           Copy path: 1 = the file's full path, 2 = its folder
    Ctrl+O          Open a file: browse with arrows, Enter opens, Backspace
                    goes up, typing filters (asks first if unsaved)
    Ctrl+Z          Undo (a word at a time when typing)
    Ctrl+Y          Redo
    Ctrl+Q          Quit. With unsaved changes it asks: S (or Y) saves
                    first, D discards them, Esc cancels; Ctrl+O asks the same
    Ctrl+G          Go to line
    Arrows          Move cursor (↑/↓ by screen row, keeping the column)
    PgUp / PgDn     Move a screen up / down
    Home / End      Start / end of line
    Ctrl+Home / End Start / end of document
    Ctrl+Shift+Home Select from the cursor to the start of the document
                    (Ctrl+Shift+End: to the end); without these keys,
                    Ctrl+K then Ctrl+Home or Ctrl+End
    Ctrl+← / →      Previous / next word (also Alt+B / Alt+F)
    Alt+M           Middle of line
    F8 / Ctrl+K     Mark start / cancel mark
    Ctrl+B          Column selection (also Alt+Shift+arrows): arrows
                    grow it; typing, Ctrl+V, Backspace and Delete act
                    on every line; Ctrl+C copies, Esc ends it
    Ctrl+C          Copy from mark to cursor (no mark: the word)
    Ctrl+V          Paste
    Encodings       A file in Windows-1252 or UTF-16 opens and is saved back in it (shown in the status bar); if it can't hold a character, saving asks to save as UTF-8 instead
    Ctrl+X          Cut from mark to cursor
    Backspace / Del Delete the selection (none: a character)
    Alt+W           Copy current/next word
    Alt+L           Copy current line
    Alt+Up / Down   Copy previous / next line
    Ctrl+D          Duplicate the line (or the selected lines)
    Ctrl+E          Delete the line (or the selected lines)
    Ctrl+F          Find (highlights matches, ignores case/accents)
    Ctrl+R          Find and replace (Tab switches field, Enter replaces
                    and advances, Ctrl+A replaces all as one undo step)
    Ctrl+L          Toggle read-only mode
    F10 / Ctrl+H    This help

    Mouse           Click moves the cursor, drag selects, double-click
                    selects a word, wheel scrolls. In the file browser,
                    click selects and a second click opens. Hold Shift for the
                    terminal's own selection, or start with --no-mouse.

    Esc to close this help
help-close-hint = ↑↓ PgUp/PgDn scroll  Tab language  Esc close
help-language = Language: { $name } — Tab to change
language-save-failed = Language changed, but it couldn't be saved: { $error }
settings-no-folder = no settings folder (HOME is not set)

## Status bar

status-untitled = [Untitled]
status-read-only-tag = [READ-ONLY]
status-encrypted-tag = [ENCRYPTED]
status-encoding-tag = [{ $encoding }]
status-help-hint = F10/Ctrl+H help
status-mark = -- MARK --  Ctrl+C copy  F8/Ctrl+K cancel
status-block = -- COLUMNS --  type on every line  Ctrl+C copy  Esc cancel

## Questions. The answer key for "yes" is y (and also s in Spanish).

confirm-quit = Unsaved changes. Save before quitting? S save, D discard, Esc cancel
confirm-discard = Unsaved changes. Save before opening? S save, D discard, Esc cancel
tab-new = New tab (Ctrl+T)
tab-open = Open… (Ctrl+O)
tab-save = Save (Ctrl+S)
tab-undo = Undo (Ctrl+Z)
tab-redo = Redo (Ctrl+Y)
tab-close = Close tab (Ctrl+W)
confirm-overwrite = { $file } exists. Overwrite? (y/n)
save-utf8-question = This file is saved as { $encoding }, which can't hold “{ $char }”. Save it as UTF-8 instead? Other programs then read it as UTF-8.
save-utf8-question-console = { $encoding } can't hold “{ $char }”. Save the file as UTF-8 instead? (y/n)
button-yes = Yes
button-no = No
button-cancel = Cancel
button-discard = Discard
button-save = Save
save-changes-title = { $file } has unsaved changes
save-changes-question = Do you want to save them before closing?

## Prompts and the find bar

goto-prompt = Go to line:
find-label = Find:
replace-label = Replace:
find-no-matches = No matches
find-hint = [Enter next, Esc cancel]
replace-hint = [Tab switch, Enter replace+next, Ctrl+A all, Esc cancel]
replace-none = No matches to replace
replaced-count = Replaced: { $count }
find-previous = Previous match (Shift+Enter)
find-next = Next match (Enter)
replace-one = Replace
replace-all = Replace all (Ctrl+A)
tab-search-label = Find in all tabs
tab-search-find = Find (Enter)
tab-search-summary = Matches: { $count } · Tabs: { $tabs } of { $total }
tab-search-summary-more = The first { $count } matches · Tabs: { $tabs } of { $total }
find-all-tabs = All tabs
goto-range = Line 1 to { $last }
goto-tab-prompt = Go to tab:
goto-tab-range = Tab 1 to { $last }

## Files

saved = Saved
saved-as = Saved as { $file }
save-failed = Save failed: { $error }
not-saved = Not saved
opened = Opened { $file }
new-file = New file { $file }
kept-current-file = Kept the current file
is-folder = { $name } is a folder
open-not-text = Can't open { $file }: it isn't a text file (it holds binary data)
crypt-no-key = there is no key at { $path }
crypt-no-key-place = there is no settings folder to keep a key in
crypt-wrong-key = it was encrypted to another key
crypt-bad-key = the key file { $path } holds no usable key
crypt-damaged = the encrypted file is damaged
crypt-not-utf8 = the decrypted text is not UTF-8
crypt-unsupported = this build of aued can't open encrypted files
key-created = Saved encrypted as { $file }. New key made at { $path }: keep a copy of it; without it the file can't be opened
crypt-needs-password = it needs its password
crypt-wrong-password = wrong password
encrypt-choice = Encrypt { $file } with: 1 = my key, 2 = a password (Esc cancels)
password-open = Password for { $file }:
password-new = New password for { $file } (if you lose it, the file can't be opened):
password-again = Type the same password again:
password-empty = Type a password first.
password-mismatch = The passwords don't match; start again.
password-wrong = Wrong password; try again.
password-wrong-kept = Wrong password. Type to replace it, or Backspace to fix its end.
saved-with-password = Saved { $file } encrypted with a password
saved-encrypted-plain-left = Saved encrypted as { $file }; { $plain } is still on disk, unencrypted
not-opened = Not opened
encrypt-title = Encrypt { $file }
encrypt-how = Open it later with your key (kept in key.txt), or with a password you type.
encrypt-with-key = My key
encrypt-with-password = A password
password-title-new = New password for { $file }
password-title-open = Password for { $file }
password-label = Password
password-label-again = Same password again
password-lost-warning = If you lose the password, the file can't be opened. A long one (five or six words) is safest.
password-no-match = The passwords don't match
password-show = Show password
password-hide = Hide password
password-strong = Strong
password-fair = Acceptable
password-weak-short = Weak: too short (10 characters or more)
password-weak-common = Weak: one of the most used passwords
password-weak-predictable = Weak: too many repeats or sequences
password-weak-simple = Weak: make it longer or mix kinds of characters
password-weak-ask = This password is weak and could be guessed by trying many. Use it anyway?
password-weak-ask-console = { $reason }. It could be guessed: use it anyway? (y/n)
open-failed = Can't open { $file }: { $error }
picker-read-failed = Couldn't read the document: { $error }
picker-new-name = untitled.txt
opened-read-only = Opened { $file } read-only: the app that sent it doesn't allow changes. Save as… keeps a copy.
received-text = Received text
other-session-title = aued is already open in another session
other-session-text = It is open in another session or on another screen, with its tabs and unsaved changes. Bring its tabs here closes it there, keeping its changes, and opens them here.
other-session-bring = Bring its tabs here
other-session-another = Open another one here
other-session-closing = Closing aued in the other session…
other-session-refused = The other aued couldn't close: it has changes it can't keep. Close it there.
other-session-no-answer = The other aued didn't answer. Close it there, or open another one here.
quit-request-refused = Another session asked aued to close, but some changes here can't be kept. Save or close them, then ask again.
menu-where = Line { $line } · { $text }
menu-where-line = Line { $line }

## Editing

read-only-hint = Read-only — Ctrl+L to unlock
read-only-on = Read-only mode
read-only-off = Editing enabled
nothing-to-undo = Nothing to undo
nothing-to-redo = Nothing to redo

## Copying

nothing-marked = Nothing marked (press F8/Ctrl+K to mark)
copied = Copied
copied-word = Copied word
copied-word-is = Copied word: { $word }
copied-line = Copied line
copied-previous-line = Copied previous line
copied-next-line = Copied next line
no-word = No word to copy
no-previous-line = No previous line
no-next-line = No next line
copied-aued-only = { $label } in aued only — install wl-clipboard or xclip
copy-osc52-failed = { $label } (OSC 52 failed: { $error })

## File browser

browser-title-open = Open — { $dir }
browser-title-save = Save in — { $dir }
browser-title-save-encrypted = Save encrypted in — { $dir }
browser-hint-open = ↑↓ move  Enter open  Backspace up  type to filter  Esc cancel
browser-hint-save = Type a name  ↑↓ move  Enter save/open folder  Backspace up  Esc cancel
browser-new-file = New file: { $name }
browser-save-here = Save here as: { $name }
browser-go-to = Go to: { $path }
browser-save-as = Save as: { $path }
browser-open-path = Open: { $path }
browser-empty = (empty folder)
folder-open-failed = Can't open folder { $dir }: { $error }
no-such-folder = No such folder: { $path }

## Command line

cli-unknown-lang = unknown language "{ $lang }" (use en, es or zh-CN)
cli-missing-lang = --lang needs a language: en, es or zh-CN

## App: help (F10 / Ctrl+H) and menu. In help-text-app, each line is one
## entry: the keys, two or more spaces, then what they do.

help-title = Help
help-language-label = Language
help-text-app =
    Ctrl+T          New tab
    Ctrl+O          Open a file in a tab: type to filter, Enter opens, Backspace goes up
    Ctrl+W          Close the tab (asks if it has unsaved changes)
    Ctrl+Tab        Next tab (Ctrl+Shift+Tab: previous); drag a tab to move it
    Ctrl+1…8        Go to tab 1 to 8 (Ctrl+9: the last tab); a tab's right-click menu also goes to the first, the last or a numbered tab
    Ctrl+\          A new view to the right, up to 5 columns (on a phone: split in two, again to unsplit); View ▸ Split down stacks up to 3 in a column and Unsplit gathers every tab back into one; each view has its own tabs (a file in two views is one document, with a cursor in each; closing it in one view leaves the other); a tab's right-click menu opens it in the next view; F6 / Shift+F6 or a click goes to the next or previous view, and the lines between them drag to resize; a tab's menu moves it (Move to…) or shows it too (Clone to…) in another view (named by where it is, such as Left view) or a new one, and a tab dragged onto another view moves there
    Ctrl+S          Save (untitled: pick a folder and type a name)
    Ctrl+Shift+S    Save as
    Ctrl+Z          Undo (a word at a time when typing)
    Ctrl+Y          Redo
    Ctrl+G          Go to line
    Ctrl++ / Ctrl+-  Zoom this tab's text in / out (also Ctrl+=; Ctrl+0: back to the default; also Ctrl+wheel)
    Ctrl+F          Find (highlights matches, ignores case and accents)
    Ctrl+Shift+F    Find in all tabs (also Search ▸ Find in all tabs… and All tabs in the find bar): the selected text, or type and Enter; the matches are listed by file, a click or ↑/↓ and Enter goes to one, F4 / Shift+F4 to the next / previous; Esc in the list closes it
    Ctrl+R          Find and replace (Tab switches field, Enter replaces and goes on, Ctrl+A replaces all)
    Arrows          Move the cursor (↑/↓ keep the column)
    PgUp / PgDn     Move a screen up / down
    Home / End      Start / end of line
    Ctrl+Home / End  Start / end of document
    Ctrl+← / →      Previous / next word (also Alt+B / Alt+F)
    Alt+M           Middle of line
    Alt+Z           Word wrap on or off (off: long lines scroll sideways, with Shift+wheel or a finger)
    F8 / Ctrl+K     Mark start / cancel mark
    Ctrl+B          Column selection (also Alt+Shift+arrows, or Alt+drag with the mouse): arrows grow it; typing, Ctrl+V, Backspace and Delete act on every line; Ctrl+C / Ctrl+X copy or cut it; Esc ends it
    Ctrl+C          Copy from the mark (or the selection) to the cursor; with neither, the cursor's word
    Ctrl+V          Paste
    Encodings       A file in Windows-1252 or UTF-16 opens and is saved back in it (shown in the status bar); File ▸ Save as UTF-8 changes it, and saving asks first if it can't hold a character
    Images          Ctrl+V with a screenshot on the clipboard, or Edit ▸ Insert image…: saved in a folder beside the file (notes.images for notes.txt) and shown below its line ![](notes.images/…); in an encrypted file, encrypted the same way (shot.png.age)
    Copy image      Right-click an image (or its line), or Edit ▸ Copy image: the image itself on the clipboard, to paste in other programs; Save image as… writes it to a file of its own; from an encrypted file, decrypted
    Export          File ▸ Export as HTML…: one file with the text and its images inside, to share or keep; open it in a browser, and Print ▸ Save as PDF makes a PDF
    Ctrl+X          Cut the selection (or from the mark to the cursor)
    Ctrl+A          Select all
    Ctrl+Shift+Home / End  Select from the cursor to the start / end of the document (also in the Edit and right-click menus)
    Alt+W           Copy the current or next word
    Alt+L           Copy the current line
    Alt+↑ / ↓       Copy the previous / next line
    Ctrl+D          Duplicate the line (or the selected lines) below it
    Ctrl+E          Delete the line (or the selected lines)
    Ctrl+L          Read-only on or off for this tab
    F10 / Ctrl+H    This help
    Menu / Shift+F10  The right-click menu, at the cursor (Copy word takes its word)
    Alt+P           Path: copy the file's full path or its folder's, or open its folder (also in File ▸ Path and the tab's right-click menu)
    Ctrl+Q          Quit (asks if there are unsaved changes)
    F11             Full screen on or off; the Window menu also maximizes, enlarges, shrinks or fits the window to the screen
    View menu       Line numbers: show or hide them; Highlight selection matches: other places with the selected text (one line, 2 characters or more, ignoring case and accents) get a soft background and marks on the scroll bar; Keyboard suggestions (phones): the keyboard suggests and corrects words, checks spelling and grammar, and takes voice; off, it leaves what is typed alone; Keyboard on tap (phones): off, a tap only moves the cursor and the keyboard comes with ⌨ or a long press; Key bar: Esc, Ctrl, Alt, Shift, arrows and more above a phone's keyboard (tap Ctrl, Alt or Shift for the next key, hold to keep it on; ⌨ hides or shows the keyboard); Edit panel: buttons to move, select and edit with a finger; Keyboard space: room at the bottom for a phone's keyboard over remote desktop; System file dialogs (desktops): Open and Save as use the system's own dialogs; off, the app's file browser; Reopen files at start: each view's files open again in it next time (off, the views and their sizes still come back)
    Mouse           Click moves the cursor, drag selects, double-click selects a word, the wheel scrolls; a middle click closes a tab; a right-click (a long press on touch) shows Undo, Cut, Copy, Paste…
context-show-keyboard = Show keyboard
context-hide-keyboard = Hide keyboard
context-undo = Undo
context-redo = Redo
context-cut = Cut
context-copy = Copy
context-paste = Paste
context-select-all = Select all
context-select-word = Select word
context-select-line = Select line
context-select-to-start = Select to start
context-select-to-end = Select to end
menu-insert-image = Insert image…
dialog-image-title = Insert image
image-added = Image added
image-not-a-file = Images need the document saved as a file on this device, to keep them in a folder beside it.
image-save-first = Save the document first: its images go in a folder beside it.
image-not-supported = { $file } is not a PNG, JPEG, GIF, WebP or BMP image.
image-failed = Couldn't add the image: { $error }
context-copy-image = Copy image
context-save-image = Save image as…
dialog-save-image-title = Save image as
image-copied = Copied the image
image-not-copied = The clipboard didn't take the image
image-copy-failed = Couldn't copy the image: { $error }
image-not-encrypted = The saved image is not encrypted: anyone who gets { $file } can see it. Save it anyway?
image-saving = Saving { $file }…
image-saved = Saved the image to { $file }
image-not-saved = Image not saved
image-save-failed = Couldn't save the image: { $error }
dialog-export-title = Export as HTML
export-not-encrypted = The export is not encrypted: anyone who gets { $file } can read it and see its images. Export anyway?
exporting = Exporting { $file }…
exported = Exported to { $file }. Open it in a browser; Print ▸ Save as PDF makes a PDF.
not-exported = Not exported
export-failed = Couldn't export: { $error }
context-column-select = Column select
context-copy-line-number = Copy line number
copied-line-number = Copied line number { $number }
context-copy-line-at = Copy line #…
copy-line-prompt = Copy line:
copied-line-at = Copied line { $number }
context-duplicate-line = Duplicate line
context-delete-line = Delete line
scroll-line = Line { $line } of { $total }
cut-done = Cut
menu-group-file = File
menu-group-edit = Edit
menu-group-search = Search
menu-group-view = View
menu-group-window = Window
menu-group-help = Help
menu-new-tab = New tab
menu-open = Open…
menu-open-recent = Open recent
menu-open-files = Open files…
menu-save = Save
menu-save-as = Save as…
menu-save-encrypted = Save encrypted…
menu-save-utf8 = Save as UTF-8
encoding-now-utf8 = { $file } is saved as UTF-8 now
menu-export-html = Export as HTML…
menu-key = Encryption key
menu-key-back-up = Back up key…
menu-key-restore = Restore key…
menu-key-where = Where is my key?
key-created-title = Your encryption key was created
key-created-text = It's in { $path }. Without it, the files encrypted with it can't be opened, also after formatting or on another computer. Save a backup copy now, protected by a password?
key-created-later = Later
key-created-back-up = Back up now…
dialog-key-backup-title = Back up the key
dialog-key-restore-title = Restore a key
key-none-yet = There's no key yet: it's made the first time you save a file with My key.
key-backed-up = Key backed up to { $file }. Keep it, and its password, somewhere other than this computer.
key-restored = Key restored: the files encrypted with it open again.
key-same = That is already your key.
key-replace-question = You already have a different key, and the files encrypted with it will need it. Replace it? The current one is kept as key-old.txt next to it.
key-replaced = Key restored. The previous one was kept as { $file }.
key-not-a-key = { $file } is not a key or a key backup.
key-not-restored = Key not restored.
key-restore-failed = Couldn't restore the key: { $error }
key-choice = Encryption key: 1 = back up, 2 = restore, 3 = where is it (Esc cancels)
key-backup-now = New key made at { $path }. Without it the encrypted files can't be opened. Back it up now? (y/n)
key-replace-question-console = You already have a different key, and the files encrypted with it will need it. Replace it? The current one is kept as key-old.txt. (y/n)
key-where-console = Your key is { $path }
key-where-none-console = There's no key yet. It will be made here the first time you save a file with My key: { $path }
password-key-backup = Password for the key backup { $file } (needed to restore it):
browser-title-key-backup = Back up the key in — { $dir }
browser-title-key-restore = Restore a key from — { $dir }
key-where-title = Your encryption key
key-where-none = There's no key yet. It will be made here the first time you save a file with My key:
key-where-copy = Copy path
menu-settings-folder = Settings folder…
settings-folder-title = Settings folder
settings-folder-text = Your settings, your encryption key (key.txt) and your unsaved changes (unsaved) are kept here. To move to another computer, quit aued on both and copy this whole folder to the same place on the other one. It holds your key: keep the copy safe.
settings-folder-open = Open folder
settings-folder-failed = Couldn't open the folder: { $error }
menu-path = Path
path-copy-full = Copy full path
path-copy-folder = Copy folder path
path-open-folder = Open containing folder
path-copied = Copied: { $path }
path-not-saved = This tab hasn't been saved yet
path-choice = Copy path: 1 = full path, 2 = folder (Esc cancels)
path-not-saved-console = This file hasn't been saved yet
menu-close-tab = Close tab
recent-none = No recent files yet.
recent-missing = { $file } is no longer there; taken out of the list.
open-files-title = Open files
open-files-filter = Filter by name, folder or number
open-files-none = No tab matches
tab-menu-close = Close
tab-menu-close-others = Close others
tab-menu-close-right = Close tabs to the right
tab-menu-close-left = Close tabs to the left
tab-menu-move-start = Move to start
tab-menu-move-end = Move to end
tab-menu-first = First tab
tab-menu-last = Last tab
tab-menu-goto = Go to tab…
tab-menu-other-view = Open in other view
tab-menu-move-to = Move to…
tab-menu-clone-to = Clone to…
group-choice-move = Move to
group-choice-clone = Clone to
group-choice-view = { $side }: { $name }
group-choice-view-numbered = { $side } { $number }: { $name }
group-side-left = Left view
group-side-right = Right view
group-side-above = View above
group-side-below = View below
group-choice-right = New view to the right
group-choice-below = New view below
tab-menu-rename = Rename…
rename-title = Rename
rename-label = Name
renamed = Renamed to { $name }
rename-exists = { $name } already exists
rename-invalid = A name can't be empty or contain / or \
rename-failed = Couldn't rename: { $error }
menu-zoom-in = Zoom in
menu-zoom-out = Zoom out
menu-zoom-reset = Reset zoom ({ $percent }%)
zoom-level = Zoom { $percent }%
menu-zoom-default = Use this zoom for new tabs
zoom-default-set = New tabs will open at { $percent }%
zoom-indicator-tip = This tab's zoom; click to reset it
menu-word-wrap = Word wrap
menu-line-highlight = Highlight current line
menu-selection-matches = Highlight selection matches
menu-line-numbers = Line numbers
menu-split-right = Split right
menu-split-down = Split down
menu-unsplit = Unsplit
menu-other-view = Next view
menu-theme = Theme
menu-language = Language
theme-system = System
theme-light = Light
theme-dark = Dark
menu-edit-panel = Edit panel
menu-key-bar = Key bar
menu-system-file-dialogs = System file dialogs
menu-reopen-files = Reopen files at start
reopen-failed = Could not reopen { $count } of the last session's files
menu-keep-unsaved = Keep unsaved changes
unsaved-restored = Unsaved changes from last time are back ({ $count } tabs)
unsaved-report-title = Back from last time
unsaved-not-found = Not found (its text is in an untitled tab):
unsaved-changed = Changed on disk since (saving will replace that change):
unsaved-password = Had a password (its text is in an untitled tab; save it again):
unsaved-lost = Couldn't be recovered (no key, or damaged):
unsaved-failed = Couldn't be opened:
unsaved-keep-failed = Couldn't keep unsaved changes: { $error }
unsaved-open-failed = Unsaved changes can't be kept: { $error }
unsaved-off-question = Unsaved changes will no longer be kept, and the ones kept now will be deleted. Quitting will ask about each unsaved tab again. Turn it off?
dialog-open-title = Open
dialog-save-title = Save as
dialog-save-encrypted-title = Save encrypted
dialog-all-files = All files
menu-keyboard-on-tap = Keyboard on tap
menu-keyboard-suggestions = Keyboard suggestions
keybar-esc = Esc
keybar-ctrl = Ctrl
keybar-alt = Alt
keybar-shift = Shift
keybar-home = Home
keybar-end = End
keybar-pgup = PgUp
keybar-pgdn = PgDn
keybar-up = Up
keybar-down = Down
keybar-left = Left
keybar-right = Right
keybar-keyboard = Show or hide the keyboard
menu-keyboard-space = Keyboard space…
keyboard-space-title = Keyboard space
keyboard-space-off = Off
keyboard-space-percent = { $percent }% of the window
keyboard-space-band = Keyboard space — tap to hide
panel-move = Move
panel-select = Select
panel-edit = Edit
panel-left = Left
panel-right = Right
panel-up = Up
panel-down = Down
panel-word-left = Previous word
panel-word-right = Next word
panel-page-up = Page up
panel-page-down = Page down
panel-line-start = Line start
panel-line-middle = Line middle
panel-line-end = Line end
panel-goto = Go to line
panel-document-start = Document start
panel-document-end = Document end
panel-mark = Mark start
panel-copy-word = Copy word
panel-copy-line = Copy line
panel-copy-previous-line = Copy line above
panel-copy-next-line = Copy line below
panel-delete = Delete ahead
menu-find = Find
menu-find-tabs = Find in all tabs…
menu-replace = Replace
menu-goto = Go to line
menu-read-only = Read-only
menu-help = Help
menu-quit = Quit
menu-about = About aued
about-title = aued — Aurlen Editor
about-version = Version { $version }
about-description = A simple and very lightweight text editor.
about-copyright = Copyright 2026 Enrique Israel Aguilar Avila
about-license = Licensed under the Apache License, Version 2.0.
about-copy-link = Copy link
about-link-copied = Link copied
about-licenses = Licenses
menu-maximized = Maximized
menu-full-screen = Full screen (F11)
menu-larger = Larger window
menu-smaller = Smaller window
menu-fit-screen = Fit window to screen
menu-center-window = Center window
menu-move-window = Move window…
move-title = Move window
move-up = Up
move-down = Down
move-left = Left
move-right = Right
move-center = Center
move-done = Done

## Android: files in the shared storage

storage-access-question = To open and save files outside its own folder, aued needs "All files access". Allow it in the next screen?
storage-app-folder-only = Without "All files access", only aued's own folder is shown
