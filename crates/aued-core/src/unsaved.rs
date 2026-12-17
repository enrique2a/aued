//! Unsaved changes kept on disk, so they survive closing aued (or a crash,
//! or turning the computer off) and come back at the next start, as
//! Notepad++'s session snapshot does.
//!
//! They live beside the settings, in `unsaved/`, one numbered folder per
//! running aued: its `lock` file stays locked while that aued runs (the
//! system frees it when the program ends, even by a crash), so two at
//! once never write over each other, and a folder nobody holds is the
//! last session, to restore. In each folder, `session` lists the tabs in
//! order (`key = value` lines, a `[tab]` line before each), and each tab
//! with unsaved changes has a copy of its text: `N.txt`, or `N.age`
//! encrypted to the key. An encrypted tab never gets a plain copy: one
//! with a password is copied encrypted to the key, and without a key it
//! isn't copied at all ([`Unsaved::all_kept`] then says so, for the app
//! to ask before quitting). Every file is written whole or not at all.

use std::collections::HashMap;
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::buffer::{digest, write_replacing};
use crate::crypt::{self, Encryption};
use crate::Workspace;

const SESSION: &str = "session";
const LOCK: &str = "lock";
/// Left by another aued asking the one holding the folder to close.
const QUIT: &str = "quit";
/// Left by the one asked, when it can't close without losing changes.
const REFUSED: &str = "refused";
const HEADER: &str = "# aued unsaved tabs, version 1";

/// How an aued asked to close with [`Unsaved::ask_to_quit`] is doing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QuitState {
    /// Still running (it may not have seen the request yet).
    Running,
    /// Closed: its folder is free, its changes kept there.
    Closed,
    /// It has changes it can't keep, so it stays open.
    Refused,
}

/// The numbered folders under `root`, in order.
fn numbers(root: &Path) -> io::Result<Vec<u64>> {
    let mut numbers: Vec<u64> = fs::read_dir(root)?
        .filter_map(Result::ok)
        .filter(|e| e.path().is_dir())
        .filter_map(|e| e.file_name().to_str()?.parse().ok())
        .collect();
    numbers.sort_unstable();
    Ok(numbers)
}

/// One tab as the last session left it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SessionTab {
    /// Its file, if it has one.
    pub path: Option<PathBuf>,
    /// The name given to an untitled tab.
    pub name: Option<String>,
    pub cursor: usize,
    /// The copy of its unsaved text, in the session's folder.
    pub copy: Option<String>,
    /// Its file's modified time (ms) and size when the copy was made.
    pub file: Option<(u128, u64)>,
    /// Its file is encrypted with a password.
    pub password: bool,
    /// For a document the system handed out, its name; `path` is then its
    /// address (see [`crate::Buffer::open_document`]).
    pub document: Option<String>,
    /// The document's fingerprint when it was opened or last saved, to
    /// tell whether it changed elsewhere.
    pub digest: Option<u64>,
}

impl SessionTab {
    /// The document's address, for a document.
    fn address(&self) -> Option<String> {
        self.document.as_ref()?;
        Some(self.path.as_ref()?.to_string_lossy().into_owned())
    }

    /// How the tab is named in a [`Restored`] report: its file, or a
    /// document's name (its address is no path).
    fn shown(&self, path: &Path) -> PathBuf {
        match &self.document {
            Some(name) => PathBuf::from(name),
            None => path.to_path_buf(),
        }
    }

    /// The name for an untitled tab holding its text: the file's, or the
    /// document's.
    fn untitled_name(&self, path: &Path) -> Option<String> {
        self.document.clone().or_else(|| file_name(path))
    }
}

impl Session {
    /// The addresses of the documents whose bytes [`Unsaved::restore`]
    /// needs (see [`Unsaved::add_document`]): all but those with a
    /// password, which come back untitled anyway.
    pub fn document_addresses(&self) -> Vec<String> {
        self.tabs
            .iter()
            .filter(|t| !t.password)
            .filter_map(SessionTab::address)
            .collect()
    }
}

/// The tabs the last session left, read from its folder.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Session {
    pub tabs: Vec<SessionTab>,
}

/// What [`Unsaved::restore`] did.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Restored {
    /// Tabs reopened.
    pub tabs: usize,
    /// Files no longer there: their unsaved text is in an untitled tab
    /// named after them.
    pub not_found: Vec<PathBuf>,
    /// Files changed on disk since their unsaved text was copied: the
    /// copy is in the tab, and saving would replace the change.
    pub changed_on_disk: Vec<PathBuf>,
    /// Files encrypted with a password: their unsaved text, if any, is in
    /// an untitled tab named after them, to be saved again; one without
    /// changes isn't opened (it needs its password).
    pub needs_password: Vec<PathBuf>,
    /// Copies that couldn't be read (no key for an encrypted one, or
    /// damaged), by the tab's file or name; their files open as on disk.
    pub lost: Vec<String>,
    /// Files without unsaved changes that couldn't be opened.
    pub failed: Vec<PathBuf>,
}

/// What was last written for a tab.
struct Kept {
    revision: u64,
    dirty: bool,
    /// The copy's file name, while it has changes.
    copy: Option<String>,
    /// Its changes are safe on disk (false for a password tab without a
    /// key, or a failed write).
    ok: bool,
}

/// This aued's folder of unsaved changes.
pub struct Unsaved {
    dir: PathBuf,
    /// Held locked while this aued runs.
    _lock: File,
    /// By tab id.
    kept: HashMap<u64, Kept>,
    next_copy: u64,
    last_session: Option<String>,
    /// The bytes of documents read for [`Unsaved::restore`], by address.
    documents: HashMap<String, Vec<u8>>,
}

impl Unsaved {
    /// Takes a folder under `base/unsaved` (`base` being the settings'
    /// folder): the last session's, if no running aued holds it, with what
    /// it left; else a new one, with nothing.
    pub fn open(base: &Path) -> io::Result<(Self, Session)> {
        let root = base.join("unsaved");
        fs::create_dir_all(&root)?;
        private(&root);
        let numbers = numbers(&root)?;
        // Free folders, the ones with tabs first.
        let mut free = Vec::new();
        for &n in &numbers {
            let dir = root.join(n.to_string());
            if let Some(lock) = try_lock(&dir)? {
                let session = read_session(&dir);
                free.push((session.tabs.is_empty(), n, dir, lock, session));
            }
        }
        free.sort_by_key(|(empty, n, ..)| (*empty, *n));
        let (dir, lock, session) = match free.into_iter().next() {
            Some((_, _, dir, lock, session)) => (dir, lock, session),
            None => {
                let n = numbers.last().map_or(1, |n| n + 1);
                let dir = root.join(n.to_string());
                fs::create_dir_all(&dir)?;
                let lock = try_lock(&dir)?.ok_or(io::ErrorKind::WouldBlock)?;
                (dir, lock, Session::default())
            }
        };
        let next_copy = copies_in(&dir).filter_map(|(n, _)| n).max().unwrap_or(0) + 1;
        Ok((
            Self {
                dir,
                _lock: lock,
                kept: HashMap::new(),
                next_copy,
                last_session: None,
                documents: HashMap::new(),
            },
            session,
        ))
    }

    /// The folder this aued keeps its unsaved changes in.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Writes what changed since the last time: a copy of each tab whose
    /// text changed and still has unsaved changes, then the list of tabs;
    /// then deletes the copies no tab needs (saved or closed). With
    /// `encrypt_all`, plain tabs are copied encrypted to the key too (and
    /// not at all without one). Cheap when nothing changed. Tries every
    /// tab; the first failure is returned.
    pub fn keep(&mut self, ws: &mut Workspace, encrypt_all: bool) -> io::Result<()> {
        let mut first_error = None;
        let mut tabs = Vec::new();
        let mut live = HashMap::new();
        for index in 0..ws.len() {
            let id = ws.id(index).expect("a tab");
            let name = ws.tab_name(index).map(str::to_string);
            let (revision, dirty) = {
                let b = ws.get(index).expect("a tab");
                (b.revision(), b.is_dirty())
            };
            let mut kept = self.kept.remove(&id).unwrap_or(Kept {
                revision: u64::MAX,
                dirty: false,
                copy: None,
                ok: false,
            });
            let changed = kept.revision != revision || kept.dirty != dirty || !kept.ok;
            if !dirty {
                kept = Kept {
                    revision,
                    dirty,
                    copy: None,
                    ok: true,
                };
            } else if changed {
                match self.write_copy(ws, index, kept.copy.take(), encrypt_all) {
                    Ok(copy) => {
                        kept = Kept {
                            revision,
                            dirty,
                            ok: copy.is_some(),
                            copy,
                        }
                    }
                    Err(e) => {
                        first_error.get_or_insert(e);
                        kept = Kept {
                            revision,
                            dirty,
                            copy: None,
                            ok: false,
                        };
                    }
                }
            }
            let buffer = ws.get(index).expect("a tab");
            tabs.push(SessionTab {
                path: buffer.path().map(Path::to_path_buf),
                name,
                document: buffer.document_name().map(str::to_string),
                digest: buffer.document_digest(),
                cursor: buffer.cursor(),
                file: kept
                    .copy
                    .as_ref()
                    .filter(|_| buffer.document_name().is_none())
                    .and_then(|_| buffer.path().and_then(file_stamp)),
                password: buffer.has_password(),
                copy: kept.copy.clone(),
            });
            live.insert(id, kept);
        }
        self.kept = live;
        let text = session_text(&Session { tabs });
        if self.last_session.as_deref() != Some(text.as_str()) {
            match write_replacing(&self.dir.join(SESSION), text.as_bytes()) {
                Ok(()) => self.last_session = Some(text),
                Err(e) => {
                    // Nothing counts as kept until a session names it, and
                    // the old copies the old session names stay.
                    for kept in self.kept.values_mut() {
                        kept.ok = false;
                    }
                    return Err(first_error.unwrap_or(e));
                }
            }
        }
        self.delete_unused();
        first_error.map_or(Ok(()), Err)
    }

    /// Writes the copy of the tab at `index`, under `name` if it had one
    /// of the same kind; its file name, or `None` if it can't be kept (it
    /// must be encrypted and there is no key).
    fn write_copy(
        &mut self,
        ws: &mut Workspace,
        index: usize,
        name: Option<String>,
        encrypt_all: bool,
    ) -> io::Result<Option<String>> {
        let buffer = ws.get(index).expect("a tab");
        let encrypted = buffer.is_encrypted() || encrypt_all;
        let text = buffer.text();
        let bytes = if encrypted {
            let Some(recipients) = copy_recipients(ws, index) else {
                return Ok(None);
            };
            encrypt_to(&text, &recipients)?
        } else {
            text.into_bytes()
        };
        let extension = if encrypted { "age" } else { "txt" };
        let name = name
            .filter(|n| n.ends_with(&format!(".{extension}")))
            .unwrap_or_else(|| {
                let n = self.next_copy;
                self.next_copy += 1;
                format!("{n}.{extension}")
            });
        write_replacing(&self.dir.join(&name), &bytes)?;
        Ok(Some(name))
    }

    /// Deletes the copies no tab names (and temporary files left behind).
    fn delete_unused(&self) {
        let used: Vec<&str> = self
            .kept
            .values()
            .filter_map(|k| k.copy.as_deref())
            .collect();
        for (_, name) in copies_in(&self.dir) {
            if !used.contains(&name.as_str()) {
                let _ = fs::remove_file(self.dir.join(&name));
            }
        }
    }

    /// Whether the tab at `index` has its changes safe on disk (or none):
    /// true after [`Unsaved::keep`] wrote them, until it changes again.
    pub fn is_kept(&self, ws: &Workspace, index: usize) -> bool {
        let (Some(id), Some(buffer)) = (ws.id(index), ws.get(index)) else {
            return false;
        };
        if !buffer.is_dirty() {
            return true;
        }
        self.kept
            .get(&id)
            .is_some_and(|k| k.ok && k.revision == buffer.revision() && k.dirty)
    }

    /// Whether every tab's changes are safe on disk, so quitting without
    /// asking loses nothing.
    pub fn all_kept(&self, ws: &Workspace) -> bool {
        (0..ws.len()).all(|i| self.is_kept(ws, i))
    }

    /// The bytes of the document at `address`, read for
    /// [`Unsaved::restore`]: one not given counts as not found.
    pub fn add_document(&mut self, address: &str, bytes: Vec<u8>) {
        self.documents.insert(address.to_string(), bytes);
    }

    /// The folders under `base/unsaved` held by other running auds (in
    /// other sessions or on other screens), by number.
    pub fn others(base: &Path) -> io::Result<Vec<u64>> {
        let root = base.join("unsaved");
        if !root.is_dir() {
            return Ok(Vec::new());
        }
        let mut held = Vec::new();
        for n in numbers(&root)? {
            if try_lock(&root.join(n.to_string()))?.is_none() {
                held.push(n);
            }
        }
        Ok(held)
    }

    /// Asks the aued holding folder `n` under `base/unsaved` to keep its
    /// changes and close (it looks every few seconds, see
    /// [`Unsaved::quit_requested`]); [`Unsaved::quit_state`] tells how it
    /// went.
    pub fn ask_to_quit(base: &Path, n: u64) -> io::Result<()> {
        let dir = base.join("unsaved").join(n.to_string());
        match fs::remove_file(dir.join(REFUSED)) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
        fs::write(dir.join(QUIT), b"")
    }

    /// How the aued asked to close folder `n` is doing.
    pub fn quit_state(base: &Path, n: u64) -> io::Result<QuitState> {
        let dir = base.join("unsaved").join(n.to_string());
        if dir.join(REFUSED).exists() {
            let _ = fs::remove_file(dir.join(REFUSED));
            return Ok(QuitState::Refused);
        }
        Ok(match try_lock(&dir)? {
            Some(_) => {
                let _ = fs::remove_file(dir.join(QUIT));
                QuitState::Closed
            }
            None => QuitState::Running,
        })
    }

    /// Whether another aued asked this one to close.
    pub fn quit_requested(&self) -> bool {
        self.dir.join(QUIT).exists()
    }

    /// Answers a request to close: `closing` (the changes are kept, and
    /// the store is about to be dropped) or not, as some changes can't be
    /// kept.
    pub fn answer_quit(&self, closing: bool) -> io::Result<()> {
        if !closing {
            fs::write(self.dir.join(REFUSED), b"")?;
        }
        match fs::remove_file(self.dir.join(QUIT)) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        }
    }

    /// Takes into this store the tabs of every other free folder (as left
    /// by auds that closed when asked), adding them to `session` for
    /// [`Unsaved::restore`]; their folders are emptied. Returns how many
    /// folders it took.
    pub fn adopt_free(&mut self, session: &mut Session) -> io::Result<usize> {
        let Some(root) = self.dir.parent().map(Path::to_path_buf) else {
            return Ok(0);
        };
        let mut adopted = 0;
        for n in numbers(&root)? {
            let dir = root.join(n.to_string());
            if dir == self.dir {
                continue;
            }
            let Some(_lock) = try_lock(&dir)? else {
                continue;
            };
            let other = read_session(&dir);
            if other.tabs.is_empty() {
                continue;
            }
            // Their copies are copied in first, then listed in this
            // folder's session, and only then deleted there: nothing is
            // lost if this stops halfway.
            let mut moved = Vec::new();
            for mut tab in other.tabs {
                if let Some(copy) = tab.copy.take() {
                    let extension = if copy.ends_with(".age") { "age" } else { "txt" };
                    let name = format!("{}.{extension}", self.next_copy);
                    self.next_copy += 1;
                    if fs::copy(dir.join(&copy), self.dir.join(&name)).is_ok() {
                        moved.push(copy);
                        tab.copy = Some(name);
                    }
                }
                session.tabs.push(tab);
            }
            write_replacing(&self.dir.join(SESSION), session_text(session).as_bytes())?;
            fs::remove_file(dir.join(SESSION))?;
            for copy in moved {
                let _ = fs::remove_file(dir.join(copy));
            }
            adopted += 1;
        }
        Ok(adopted)
    }

    /// Deletes everything kept (for when keeping is turned off).
    pub fn clear(&mut self) -> io::Result<()> {
        self.kept.clear();
        self.last_session = None;
        for (_, name) in copies_in(&self.dir) {
            let _ = fs::remove_file(self.dir.join(name));
        }
        match fs::remove_file(self.dir.join(SESSION)) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        }
    }

    /// Reopens the tabs of `session` (from [`Unsaved::open`]) in `ws`,
    /// after any already open, each with its unsaved text marked as
    /// unsaved (one undo step back to the file) and its cursor. Without
    /// `all`, only the tabs with unsaved changes, and named untitled ones.
    pub fn restore(&self, ws: &mut Workspace, session: &Session, all: bool) -> Restored {
        let mut report = Restored::default();
        for tab in &session.tabs {
            if !all && tab.copy.is_none() && !(tab.path.is_none() && tab.name.is_some()) {
                continue;
            }
            let label = || {
                tab.path
                    .as_ref()
                    .map(|p| p.display().to_string())
                    .or_else(|| tab.name.clone())
                    .unwrap_or_default()
            };
            let copy = match &tab.copy {
                Some(name) => match self.read_copy(ws, name) {
                    Ok(text) => Some(text),
                    Err(_) => {
                        report.lost.push(label());
                        None
                    }
                },
                None => None,
            };
            let index = match (&tab.path, copy) {
                (Some(path), copy) if tab.password => {
                    report.needs_password.push(tab.shown(path));
                    let Some(text) = copy else { continue };
                    untitled(ws, tab.untitled_name(path), &text)
                }
                // A document: from the bytes the app read, if it could.
                (Some(path), copy) if tab.document.is_some() => {
                    let name = tab.document.clone().unwrap_or_default();
                    let address = path.to_string_lossy();
                    match self.documents.get(address.as_ref()) {
                        None => {
                            report.not_found.push(tab.shown(path));
                            let Some(text) = copy else { continue };
                            untitled(ws, Some(name), &text)
                        }
                        Some(bytes) => match ws.open_document(&address, &name, bytes.clone()) {
                            Ok(index) => {
                                if let Some(text) = copy {
                                    let buffer = ws.get_mut(index).expect("just opened");
                                    let len = buffer.len_chars();
                                    if buffer.text() != text {
                                        buffer.replace_range(0, len, &text);
                                    }
                                    if tab.digest.is_some_and(|d| d != digest(bytes)) {
                                        report.changed_on_disk.push(tab.shown(path));
                                    }
                                }
                                index
                            }
                            Err(_) => {
                                report.failed.push(tab.shown(path));
                                let Some(text) = copy else { continue };
                                untitled(ws, Some(name), &text)
                            }
                        },
                    }
                }
                (Some(path), copy) if !path.exists() => {
                    report.not_found.push(path.clone());
                    let Some(text) = copy else { continue };
                    untitled(ws, file_name(path), &text)
                }
                (Some(path), copy) => match ws.open(path) {
                    Ok(index) => {
                        if let Some(text) = copy {
                            let buffer = ws.get_mut(index).expect("just opened");
                            let len = buffer.len_chars();
                            if buffer.text() != text {
                                buffer.replace_range(0, len, &text);
                            }
                            if tab.file.is_some() && file_stamp(path) != tab.file {
                                report.changed_on_disk.push(path.clone());
                            }
                        }
                        index
                    }
                    Err(_) => match copy {
                        Some(text) => {
                            report.failed.push(path.clone());
                            untitled(ws, file_name(path), &text)
                        }
                        None => {
                            report.failed.push(path.clone());
                            continue;
                        }
                    },
                },
                (None, Some(text)) => untitled(ws, tab.name.clone(), &text),
                (None, None) => match &tab.name {
                    Some(name) => untitled(ws, Some(name.clone()), ""),
                    None => continue,
                },
            };
            let buffer = ws.get_mut(index).expect("a tab");
            buffer.set_cursor(tab.cursor.min(buffer.len_chars()));
            report.tabs += 1;
        }
        report
    }

    /// The text of the copy `name` in this folder.
    fn read_copy(&self, ws: &mut Workspace, name: &str) -> io::Result<String> {
        let bytes = fs::read(self.dir.join(name))?;
        if crypt::is_age(&bytes) {
            decrypt_with_key(ws, &bytes)
        } else {
            String::from_utf8(bytes).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))
        }
    }
}

/// A new untitled tab named `name` holding `text`, as unsaved. An empty
/// untitled active tab, as a workspace starts with, is used instead, as
/// opening a file does.
fn untitled(ws: &mut Workspace, name: Option<String>, text: &str) -> usize {
    let active = ws.active_index();
    let empty = ws.tab_name(active).is_none()
        && ws
            .get(active)
            .is_some_and(|b| b.path().is_none() && !b.is_dirty() && b.len_chars() == 0);
    let index = if empty { active } else { ws.new_tab() };
    if let Some(name) = name {
        let _ = ws.rename(index, &name);
    }
    ws.get_mut(index).expect("just made").insert(text);
    index
}

fn file_name(path: &Path) -> Option<String> {
    path.file_name().map(|n| n.to_string_lossy().into_owned())
}

/// The public keys a copy of the tab at `index` is encrypted to: the
/// file's own for a tab encrypted to a key, else the workspace's key
/// (never made here). `None` without one.
fn copy_recipients(ws: &mut Workspace, index: usize) -> Option<Vec<String>> {
    if let Some(Encryption::Keys(keys)) = ws.get(index)?.encryption() {
        return Some(keys.clone());
    }
    own_public(ws)
}

#[cfg(feature = "encryption")]
fn own_public(ws: &mut Workspace) -> Option<Vec<String>> {
    ws.keys_mut().key().ok().map(|k| vec![k.public()])
}

#[cfg(not(feature = "encryption"))]
fn own_public(_ws: &mut Workspace) -> Option<Vec<String>> {
    None
}

#[cfg(feature = "encryption")]
fn encrypt_to(text: &str, recipients: &[String]) -> io::Result<Vec<u8>> {
    crypt::encrypt(text, recipients)
}

#[cfg(not(feature = "encryption"))]
fn encrypt_to(_text: &str, _recipients: &[String]) -> io::Result<Vec<u8>> {
    Err(crypt::CryptError::Unsupported.into())
}

#[cfg(feature = "encryption")]
fn decrypt_with_key(ws: &mut Workspace, bytes: &[u8]) -> io::Result<String> {
    let key = ws.keys_mut().key()?;
    crypt::decrypt(bytes, key)
}

#[cfg(not(feature = "encryption"))]
fn decrypt_with_key(_ws: &mut Workspace, _bytes: &[u8]) -> io::Result<String> {
    Err(crypt::CryptError::Unsupported.into())
}

/// A file's modified time (ms since 1970) and size.
fn file_stamp(path: &Path) -> Option<(u128, u64)> {
    let meta = fs::metadata(path).ok()?;
    let time = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some((time.as_millis(), meta.len()))
}

/// The copies (and temporary files) in `dir`: their number, if named
/// `N.txt` or `N.age`, and file name.
fn copies_in(dir: &Path) -> impl Iterator<Item = (Option<u64>, String)> {
    fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|name| ![SESSION, LOCK, QUIT, REFUSED].contains(&name.as_str()))
        .map(|name| {
            let number = name
                .strip_suffix(".txt")
                .or_else(|| name.strip_suffix(".age"))
                .and_then(|n| n.parse().ok());
            (number, name)
        })
}

/// Locks `dir/lock`: the open file while held, `None` if another aued
/// holds it. Where the system can't lock files, it counts as free.
fn try_lock(dir: &Path) -> io::Result<Option<File>> {
    let file = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(dir.join(LOCK))?;
    match file.try_lock() {
        Ok(()) => Ok(Some(file)),
        Err(fs::TryLockError::WouldBlock) => Ok(None),
        Err(fs::TryLockError::Error(e)) if e.kind() == io::ErrorKind::Unsupported => Ok(Some(file)),
        Err(fs::TryLockError::Error(e)) => Err(e),
    }
}

/// Makes `dir` readable only by its owner, where the system has modes.
fn private(dir: &Path) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
    }
    #[cfg(not(unix))]
    let _ = dir;
}

/// The session in `dir`; a missing or damaged file gives what could be
/// read, never an error.
fn read_session(dir: &Path) -> Session {
    fs::read_to_string(dir.join(SESSION))
        .map(|text| parse_session(&text))
        .unwrap_or_default()
}

fn parse_session(text: &str) -> Session {
    let mut tabs = Vec::new();
    let mut tab: Option<SessionTab> = None;
    for line in text.lines() {
        let line = line.trim_end_matches('\r');
        if line.trim() == "[tab]" {
            tabs.extend(tab.take());
            tab = Some(SessionTab::default());
            continue;
        }
        let (Some(t), Some((key, value))) = (tab.as_mut(), line.split_once('=')) else {
            continue;
        };
        let value = value.trim();
        match key.trim() {
            "path" if !value.is_empty() => t.path = Some(PathBuf::from(value)),
            "name" if !value.is_empty() => t.name = Some(value.to_string()),
            "cursor" => t.cursor = value.parse().unwrap_or(0),
            // Only a plain name in this folder.
            "copy" if !value.contains(['/', '\\']) && !value.starts_with('.') => {
                t.copy = Some(value.to_string());
            }
            "file" => {
                t.file = value
                    .split_once(' ')
                    .and_then(|(ms, len)| Some((ms.parse().ok()?, len.parse().ok()?)));
            }
            "password" => t.password = value == "yes",
            "document" if !value.is_empty() => t.document = Some(value.to_string()),
            "digest" => t.digest = u64::from_str_radix(value, 16).ok(),
            _ => {}
        }
    }
    tabs.extend(tab);
    Session { tabs }
}

fn session_text(session: &Session) -> String {
    let mut out = format!("{HEADER}\n");
    for tab in &session.tabs {
        out.push_str("[tab]\n");
        let mut field = |key: &str, value: &str| {
            // A line break would break the file: such a value is left out.
            if !value.contains(['\n', '\r']) {
                out.push_str(&format!("{key} = {value}\n"));
            }
        };
        if let Some(path) = &tab.path {
            field("path", &path.display().to_string());
        }
        if let Some(name) = &tab.name {
            field("name", name);
        }
        field("cursor", &tab.cursor.to_string());
        if let Some(copy) = &tab.copy {
            field("copy", copy);
        }
        if let Some((ms, len)) = tab.file {
            field("file", &format!("{ms} {len}"));
        }
        if tab.password {
            field("password", "yes");
        }
        if let Some(name) = &tab.document {
            field("document", name);
        }
        if let Some(sum) = tab.digest {
            field("digest", &format!("{sum:016x}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::SaveHow;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aued-unsaved-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// A workspace using the key in `base`, as the app sets one up.
    fn workspace(base: &Path) -> Workspace {
        let mut ws = Workspace::new();
        ws.use_key_file(base.join("key.txt"));
        ws
    }

    fn texts(ws: &Workspace) -> Vec<String> {
        (0..ws.len()).map(|i| ws.get(i).unwrap().text()).collect()
    }

    #[test]
    fn documents_come_back_from_the_bytes_the_app_reads() {
        let base = temp_dir("documents");
        let mut ws = workspace(&base);
        let (mut store, _) = Unsaved::open(&base).unwrap();
        let changed = ws
            .open_document("content://d/1", "notas.txt", b"uno".to_vec())
            .unwrap();
        ws.get_mut(changed).unwrap().insert("nuevo ");
        ws.new_tab();
        ws.open_document("content://d/2", "igual.txt", b"dos".to_vec())
            .unwrap();
        ws.new_tab();
        let gone = ws
            .open_document("content://d/3", "ido.txt", b"tres".to_vec())
            .unwrap();
        ws.get_mut(gone).unwrap().insert("x");
        store.keep(&mut ws, false).unwrap();
        assert!(store.all_kept(&ws));
        drop(store);

        let (mut store, last) = Unsaved::open(&base).unwrap();
        assert_eq!(
            last.document_addresses(),
            ["content://d/1", "content://d/2", "content://d/3"]
        );
        // The first changed elsewhere since; the third can't be read.
        store.add_document("content://d/1", b"UNO".to_vec());
        store.add_document("content://d/2", b"dos".to_vec());
        let mut again = workspace(&base);
        let report = store.restore(&mut again, &last, true);
        assert_eq!(
            report,
            Restored {
                tabs: 3,
                not_found: vec![PathBuf::from("ido.txt")],
                changed_on_disk: vec![PathBuf::from("notas.txt")],
                ..Restored::default()
            }
        );
        assert_eq!(texts(&again), ["nuevo uno", "dos", "xtres"]);
        // Documents again, the changes one undo away.
        assert!(again.is_document(0));
        assert_eq!(again.display_name(0).as_deref(), Some("notas.txt"));
        assert!(again.get(0).unwrap().is_dirty());
        again.get_mut(0).unwrap().undo();
        assert_eq!(again.get(0).unwrap().text(), "UNO");
        assert!(again.is_document(1));
        assert!(!again.get(1).unwrap().is_dirty());
        // The one not read: its text, untitled under its name.
        assert!(!again.is_document(2));
        assert_eq!(again.tab_name(2), Some("ido.txt"));

        // Without `all`, the clean one stays closed.
        let mut changed_only = workspace(&base);
        let report = store.restore(&mut changed_only, &last, false);
        assert_eq!(report.tabs, 2);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn a_saved_document_is_not_changed_elsewhere() {
        let base = temp_dir("documents_saved");
        let mut ws = workspace(&base);
        let (mut store, _) = Unsaved::open(&base).unwrap();
        let i = ws
            .open_document("content://d/1", "a.txt", b"uno".to_vec())
            .unwrap();
        ws.get_mut(i).unwrap().insert("1");
        let (token, bytes, _) = ws.prepare_save(None, SaveHow::Auto).unwrap();
        ws.finish_save(token);
        ws.get_mut(i).unwrap().insert("2");
        store.keep(&mut ws, false).unwrap();
        drop(store);

        let (mut store, last) = Unsaved::open(&base).unwrap();
        store.add_document("content://d/1", bytes);
        let mut again = workspace(&base);
        let report = store.restore(&mut again, &last, true);
        assert_eq!(report.changed_on_disk, Vec::<PathBuf>::new());
        assert_eq!(texts(&again), ["12uno"]);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn an_old_session_without_documents_still_reads() {
        let session =
            parse_session("# aued unsaved tabs, version 1\n[tab]\npath = /a.txt\ncursor = 2\n");
        assert_eq!(session.tabs[0].document, None);
        assert_eq!(session.tabs[0].digest, None);
        assert!(session.document_addresses().is_empty());
        let round = parse_session(&session_text(&Session {
            tabs: vec![SessionTab {
                path: Some(PathBuf::from("content://x")),
                document: Some("n.txt".into()),
                digest: Some(0xabc),
                ..SessionTab::default()
            }],
        }));
        assert_eq!(round.tabs[0].document.as_deref(), Some("n.txt"));
        assert_eq!(round.tabs[0].digest, Some(0xabc));
    }

    #[test]
    fn another_session_is_asked_to_close_and_its_tabs_come_here() {
        let base = temp_dir("bring_here");
        let mut ws = workspace(&base);
        assert_eq!(Unsaved::others(&base).unwrap(), Vec::<u64>::new());
        let (mut there, _) = Unsaved::open(&base).unwrap();
        ws.get_mut(0).unwrap().insert("allá");
        there.keep(&mut ws, false).unwrap();
        assert_eq!(Unsaved::others(&base).unwrap(), [1]);

        Unsaved::ask_to_quit(&base, 1).unwrap();
        assert!(there.quit_requested());
        assert_eq!(Unsaved::quit_state(&base, 1).unwrap(), QuitState::Running);
        // No copy is taken for the request.
        there.keep(&mut ws, false).unwrap();
        assert!(there.quit_requested());
        there.answer_quit(true).unwrap();
        drop(there);
        assert_eq!(Unsaved::quit_state(&base, 1).unwrap(), QuitState::Closed);
        assert_eq!(Unsaved::others(&base).unwrap(), Vec::<u64>::new());

        let (store, last) = Unsaved::open(&base).unwrap();
        let mut here = workspace(&base);
        assert_eq!(store.restore(&mut here, &last, true).tabs, 1);
        assert_eq!(texts(&here), ["allá"]);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn one_that_cant_keep_its_changes_refuses() {
        let base = temp_dir("refuse");
        let (there, _) = Unsaved::open(&base).unwrap();
        Unsaved::ask_to_quit(&base, 1).unwrap();
        there.answer_quit(false).unwrap();
        assert!(!there.quit_requested());
        assert_eq!(Unsaved::quit_state(&base, 1).unwrap(), QuitState::Refused);
        assert_eq!(Unsaved::quit_state(&base, 1).unwrap(), QuitState::Running);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn the_tabs_of_several_closed_ones_are_taken_together() {
        let base = temp_dir("adopt");
        let mut one = workspace(&base);
        let mut two = workspace(&base);
        let (mut a, _) = Unsaved::open(&base).unwrap();
        let (mut b, _) = Unsaved::open(&base).unwrap();
        one.get_mut(0).unwrap().insert("uno");
        two.get_mut(0).unwrap().insert("dos");
        a.keep(&mut one, false).unwrap();
        b.keep(&mut two, false).unwrap();
        drop(a);
        drop(b);

        let (mut store, mut last) = Unsaved::open(&base).unwrap();
        assert_eq!(store.adopt_free(&mut last).unwrap(), 1);
        assert_eq!(store.adopt_free(&mut last).unwrap(), 0, "once");
        let mut here = workspace(&base);
        assert_eq!(store.restore(&mut here, &last, true).tabs, 2);
        let mut got = texts(&here);
        got.sort();
        assert_eq!(got, ["dos", "uno"]);
        // Kept again, they are this folder's only.
        store.keep(&mut here, false).unwrap();
        drop(store);
        let (_store, again) = Unsaved::open(&base).unwrap();
        assert_eq!(again.tabs.len(), 2);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn unsaved_tabs_come_back_after_a_restart() {
        let base = temp_dir("round_trip");
        let files = temp_dir("round_trip_files");
        let (a, b) = (files.join("a.txt"), files.join("b.txt"));
        fs::write(&a, "uno").unwrap();
        fs::write(&b, "dos").unwrap();
        let mut ws = workspace(&base);
        let (mut store, last) = Unsaved::open(&base).unwrap();
        assert_eq!(last, Session::default(), "nothing yet");

        let i = ws.open(&a).unwrap();
        ws.get_mut(i).unwrap().set_cursor(3);
        ws.get_mut(i).unwrap().insert(" más");
        ws.open(&b).unwrap();
        let plain = ws.new_tab();
        ws.get_mut(plain).unwrap().insert("una nota");
        let named = ws.new_tab();
        ws.rename(named, "Ideas").unwrap();
        ws.get_mut(named).unwrap().insert("idea");
        ws.get_mut(named).unwrap().set_cursor(2);
        assert!(!store.all_kept(&ws));
        store.keep(&mut ws, false).unwrap();
        assert!(store.all_kept(&ws));
        drop(store);

        let (store, last) = Unsaved::open(&base).unwrap();
        assert_eq!(last.tabs.len(), 4);
        let mut again = workspace(&base);
        let report = store.restore(&mut again, &last, true);
        assert_eq!(report.tabs, 4);
        assert_eq!(
            report,
            Restored {
                tabs: 4,
                ..Restored::default()
            }
        );
        assert_eq!(texts(&again), ["uno más", "dos", "una nota", "idea"]);
        let dirty: Vec<bool> = (0..4).map(|i| again.get(i).unwrap().is_dirty()).collect();
        assert_eq!(dirty, [true, false, true, true]);
        assert_eq!(again.get(0).unwrap().path(), Some(a.as_path()));
        assert_eq!(again.tab_name(3), Some("Ideas"));
        assert_eq!(again.get(3).unwrap().cursor(), 2);
        // One undo step back to the file.
        again.get_mut(0).unwrap().undo();
        assert_eq!(again.get(0).unwrap().text(), "uno");

        // Only the tabs with changes (and named untitled ones).
        let mut changed = workspace(&base);
        assert_eq!(store.restore(&mut changed, &last, false).tabs, 3);
        assert_eq!(texts(&changed), ["uno más", "una nota", "idea"]);
        let _ = fs::remove_dir_all(&base);
        let _ = fs::remove_dir_all(&files);
    }

    #[cfg(feature = "encryption")]
    #[test]
    fn encrypted_tabs_never_get_a_plain_copy() {
        let base = temp_dir("encrypted");
        let mut ws = workspace(&base);
        let (mut store, _) = Unsaved::open(&base).unwrap();
        ws.active_mut().insert("secreto");
        ws.save_active_with_password(base.join("p.age"), "pw")
            .unwrap();
        ws.active_mut().insert(" nuevo");

        // A password, and no key: not kept, and it says so.
        store.keep(&mut ws, false).unwrap();
        assert!(!store.all_kept(&ws));
        assert!(!base.join("key.txt").exists(), "no key made for it");

        // With a key: copied, encrypted to it.
        let keyed = ws.new_tab();
        ws.get_mut(keyed).unwrap().insert("clave");
        ws.save_active_with_key(base.join("k.age")).unwrap();
        ws.get_mut(keyed).unwrap().insert(" más");
        store.keep(&mut ws, false).unwrap();
        assert!(store.all_kept(&ws));
        for entry in fs::read_dir(store.dir()).unwrap() {
            let bytes = fs::read(entry.unwrap().path()).unwrap();
            let text = String::from_utf8_lossy(&bytes);
            assert!(
                !text.contains("secreto") && !text.contains("clave"),
                "{text}"
            );
        }
        // Plain tabs too, when asked.
        let plain = ws.new_tab();
        ws.get_mut(plain).unwrap().insert("simple");
        store.keep(&mut ws, true).unwrap();
        let names: Vec<String> = copies_in(store.dir()).map(|(_, n)| n).collect();
        assert!(names.iter().all(|n| n.ends_with(".age")), "{names:?}");
        drop(store);

        let (store, last) = Unsaved::open(&base).unwrap();
        let mut again = workspace(&base);
        let report = store.restore(&mut again, &last, true);
        assert_eq!(report.needs_password, [base.join("p.age")]);
        assert_eq!(
            texts(&again),
            ["secreto nuevo", "clave más", "simple"],
            "a password tab as an untitled copy"
        );
        assert_eq!(again.tab_name(0), Some("p.age"));
        assert_eq!(again.get(0).unwrap().path(), None, "never saved as plain");
        assert!(again.get(1).unwrap().is_encrypted());

        // Without the key, the encrypted copies are lost; files open as on disk.
        let mut no_key = Workspace::new();
        let report = store.restore(&mut no_key, &last, true);
        assert_eq!(report.lost.len(), 3, "{report:?}");
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn only_what_changed_is_written_and_saved_or_closed_tabs_lose_their_copy() {
        let base = temp_dir("changes");
        let mut ws = workspace(&base);
        let (mut store, _) = Unsaved::open(&base).unwrap();
        ws.active_mut().insert("a");
        let other = ws.new_tab();
        ws.get_mut(other).unwrap().insert("b");
        store.keep(&mut ws, false).unwrap();
        let dir = store.dir().to_path_buf();
        let copies = || copies_in(&dir).count();
        assert_eq!(copies(), 2);

        // Nothing changed: nothing written (a copy deleted by hand stays
        // gone).
        let (_, first) = copies_in(&dir).next().unwrap();
        fs::remove_file(dir.join(&first)).unwrap();
        store.keep(&mut ws, false).unwrap();
        assert_eq!(copies(), 1);

        // Saved: its copy goes. Closed: so does the other's.
        let path = base.join("saved.txt");
        ws.switch_to(0);
        ws.save_active_as(&path).unwrap();
        ws.get_mut(1).unwrap().insert("c");
        store.keep(&mut ws, false).unwrap();
        assert!(store.is_kept(&ws, 0) && store.is_kept(&ws, 1));
        ws.close(1);
        store.keep(&mut ws, false).unwrap();
        assert_eq!(copies(), 0);
        assert!(store.all_kept(&ws));

        ws.active_mut().insert("d");
        assert!(!store.is_kept(&ws, 0), "changed since");
        store.keep(&mut ws, false).unwrap();
        store.clear().unwrap();
        assert_eq!(copies(), 0);
        assert!(!dir.join(SESSION).exists());
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn files_gone_or_changed_are_reported() {
        let base = temp_dir("gone");
        let files = temp_dir("gone_files");
        let (gone, changed) = (files.join("gone.txt"), files.join("changed.txt"));
        fs::write(&gone, "x").unwrap();
        fs::write(&changed, "y").unwrap();
        let mut ws = workspace(&base);
        let (mut store, _) = Unsaved::open(&base).unwrap();
        for path in [&gone, &changed] {
            let i = ws.open(path).unwrap();
            ws.get_mut(i).unwrap().insert("nuevo ");
        }
        store.keep(&mut ws, false).unwrap();
        drop(store);
        fs::remove_file(&gone).unwrap();
        fs::write(&changed, "changed by someone else").unwrap();

        let (store, last) = Unsaved::open(&base).unwrap();
        let mut again = workspace(&base);
        let report = store.restore(&mut again, &last, true);
        assert_eq!(report.not_found, std::slice::from_ref(&gone));
        assert_eq!(report.changed_on_disk, std::slice::from_ref(&changed));
        assert_eq!(texts(&again), ["nuevo x", "nuevo y"]);
        assert_eq!(again.tab_name(0), Some("gone.txt"));
        assert_eq!(again.get(0).unwrap().path(), None);
        let _ = fs::remove_dir_all(&base);
        let _ = fs::remove_dir_all(&files);
    }

    #[test]
    fn two_running_at_once_keep_apart() {
        let base = temp_dir("two");
        let (mut first, _) = Unsaved::open(&base).unwrap();
        let (second, last) = Unsaved::open(&base).unwrap();
        assert_ne!(first.dir(), second.dir(), "the first holds its folder");
        assert_eq!(last, Session::default());
        let mut ws = workspace(&base);
        ws.active_mut().insert("del primero");
        first.keep(&mut ws, false).unwrap();
        let first_dir = first.dir().to_path_buf();
        drop(first);

        // The next start takes the free one with tabs.
        let (third, last) = Unsaved::open(&base).unwrap();
        assert_eq!(third.dir(), first_dir);
        assert_eq!(last.tabs.len(), 1);
        drop(second);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn a_damaged_session_never_stops_a_start() {
        let session = parse_session(
            "garbage\ncursor = 4\n[tab]\npath = /a b=c.txt\ncursor = x\ncopy = ../escape.txt\n\
             file = nope\n[tab]\nname = Notas\ncopy = 3.txt\nfile = 12 34\npassword = yes\n",
        );
        assert_eq!(
            session.tabs,
            [
                SessionTab {
                    path: Some(PathBuf::from("/a b=c.txt")),
                    ..SessionTab::default()
                },
                SessionTab {
                    name: Some("Notas".into()),
                    copy: Some("3.txt".into()),
                    file: Some((12, 34)),
                    password: true,
                    ..SessionTab::default()
                },
            ]
        );
        assert_eq!(
            parse_session(&session_text(&session)),
            session,
            "round trip"
        );
        let base = temp_dir("damaged");
        let dir = base.join("unsaved/1");
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join(SESSION), [0xff, 0xfe, 0x00]).unwrap();
        let (_store, last) = Unsaved::open(&base).unwrap();
        assert_eq!(last, Session::default());
        let _ = fs::remove_dir_all(&base);
    }

    #[cfg(unix)]
    #[test]
    fn a_failed_write_keeps_the_last_session_whole() {
        let base = temp_dir("failed");
        let mut ws = workspace(&base);
        let (mut store, _) = Unsaved::open(&base).unwrap();
        ws.active_mut().insert("uno");
        store.keep(&mut ws, false).unwrap();
        let copies: Vec<String> = copies_in(store.dir()).map(|(_, n)| n).collect();

        // The session can't be replaced: the old one and its copies stay.
        fs::remove_file(store.dir().join(SESSION)).unwrap();
        fs::create_dir(store.dir().join(SESSION)).unwrap();
        ws.active_mut().insert(" dos");
        assert!(store.keep(&mut ws, false).is_err());
        let after: Vec<String> = copies_in(store.dir()).map(|(_, n)| n).collect();
        assert!(copies.iter().all(|c| after.contains(c)), "{after:?}");
        assert!(!store.all_kept(&ws), "not kept without a session");
        // Once it can be written again, it is.
        fs::remove_dir(store.dir().join(SESSION)).unwrap();
        store.keep(&mut ws, false).unwrap();
        assert!(store.all_kept(&ws));
        let _ = fs::remove_dir_all(&base);
    }
}
