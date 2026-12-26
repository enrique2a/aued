//! A C-style API over `aued-core`, for the Flutter app through `dart:ffi`.
//!
//! The editing logic stays in `aued-core`; this crate only passes calls
//! through. The functions follow a few rules, so the Dart side can bind
//! them by hand.
//!
//! - **Handles.** [`aued_workspace_new`] returns an opaque handle to a
//!   workspace (the open tabs), freed with [`aued_workspace_free`]. Every
//!   other function takes it first. A null handle makes a function do
//!   nothing and return its default (0, false, an empty string).
//! - **Text in.** Strings are passed as a pointer and a byte length of
//!   UTF-8, not NUL-terminated, so text may contain any character. A null
//!   pointer with length 0 is the empty string. Invalid UTF-8 is rejected:
//!   the function changes nothing and returns false or an error status.
//! - **Text out.** Strings come back as an [`AuedStr`] owned by the caller,
//!   who must give it back with [`aued_str_free`]. Ranges come back as an
//!   [`AuedRanges`], freed with [`aued_ranges_free`].
//! - **Positions** are char indices (Unicode scalar values) into the
//!   document, as in `aued-core`; lines and columns are 0-based. Dart
//!   strings count UTF-16 units, so the app converts where they differ
//!   (characters outside the BMP, such as most emoji).
//! - **Errors.** File functions return an [`AuedStatus`] code; the
//!   message for the last error on this thread is [`aued_last_error`].
//! - **No crash.** Inputs are checked, and a panic inside a call is caught
//!   and turned into the default return value, so a bug can't take the
//!   app (and its unsaved tabs) down with it.
//! - **Memory for arguments.** [`aued_buf_new`] allocates zeroed memory,
//!   aligned for any argument type, for text going in and for out values;
//!   [`aued_buf_free`] gives it back. This saves the app a dependency on
//!   an allocator package.
//! - **Threads.** A workspace must be used from one thread at a time.
//!
//! # Safety
//!
//! Every function is `unsafe` because it trusts its pointers: a handle
//! must come from [`aued_workspace_new`] and not be freed yet; a text
//! pointer must point to `len` readable bytes; an out pointer must be null
//! or writable; and an [`AuedStr`] or [`AuedRanges`] must be freed once,
//! exactly as it was returned.

// The safety rules are shared by every function and documented above.
#![allow(clippy::missing_safety_doc)]

use std::cell::RefCell;
use std::io;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::ptr;

use aued_core::browser::{self, Browser, BrowserError, Row};
use aued_core::crypt::{self, CryptError, Restored};
use aued_core::encoding::{Encoding, Unencodable};
use aued_core::export::HtmlExport;
use aued_core::files::{self, PathKind};
use aued_core::i18n::{self, Lang, Translations};
use aued_core::images::{ImageReader, NoImages};
use aued_core::recent;
use aued_core::settings::{self, Settings};
use aued_core::strength::{self, Strength, Weakness};
use aued_core::unsaved::{QuitState, Session, Unsaved};
use aued_core::BlockMove;
use aued_core::{Buffer, GroupSide, SaveHow, TabMatches, Workspace, MAX_COLUMNS, MAX_ROWS};

/// The version of this API. The app checks it at start-up and refuses a
/// library with a different one. Bump it on any incompatible change.
pub const API_VERSION: u32 = 20;

/// A UTF-8 string owned by the caller; give it back with
/// [`aued_str_free`]. The empty string has a null `ptr`.
#[repr(C)]
#[derive(Debug)]
pub struct AuedStr {
    pub ptr: *mut u8,
    pub len: usize,
}

/// Char ranges `[start, end)` owned by the caller, stored flat as
/// `start0, end0, start1, end1, …`; `count` is the number of ranges. Give
/// it back with [`aued_ranges_free`].
#[repr(C)]
#[derive(Debug)]
pub struct AuedRanges {
    pub ptr: *mut usize,
    pub count: usize,
}

/// The result of a file operation.
#[repr(i32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuedStatus {
    Ok = 0,
    NotFound = 1,
    PermissionDenied = 2,
    /// The file isn't text: it holds binary data.
    NotUtf8 = 3,
    IsFolder = 4,
    /// A null handle, invalid UTF-8, or saving an untitled tab.
    InvalidArgument = 5,
    Other = 6,
    /// Another file has the name asked for.
    AlreadyExists = 7,
    /// An encrypted file, and no key file to open it with.
    NoKey = 8,
    /// An encrypted file made for another key.
    WrongKey = 9,
    /// An encrypted file that is damaged or cut short.
    Damaged = 10,
    /// This build has no encryption.
    NoEncryption = 11,
    /// The key file holds no usable key.
    BadKey = 12,
    /// An encrypted file whose text isn't UTF-8.
    DecryptedNotUtf8 = 13,
    /// A file encrypted with a password, opened without one.
    NeedsPassword = 14,
    /// The password does not open the file.
    WrongPassword = 15,
    /// The tab isn't a file on this device yet (untitled, or handed out
    /// by the system), so it has no folder for its images.
    NotAFile = 16,
    /// A tab to be encrypted when first saved (an `.age` name), not saved
    /// yet: its images can't be encrypted until it is.
    NotSaved = 17,
    /// The text holds a character the file's encoding can't (such as
    /// Chinese in a Windows-1252 file): nothing was written. The last
    /// error is that character.
    Unencodable = 18,
}

/// How a file's text is stored, for [`aued_tab_encoding`].
#[repr(i32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuedEncoding {
    Utf8 = 0,
    Windows1252 = 1,
    Utf16Le = 2,
    Utf16Be = 3,
}

impl From<Encoding> for AuedEncoding {
    fn from(encoding: Encoding) -> Self {
        match encoding {
            Encoding::Utf8 => Self::Utf8,
            Encoding::Windows1252 => Self::Windows1252,
            Encoding::Utf16Le => Self::Utf16Le,
            Encoding::Utf16Be => Self::Utf16Be,
        }
    }
}

/// A cursor movement for [`aued_doc_move`].
#[repr(i32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AuedMotion {
    Left = 0,
    Right = 1,
    /// Up and down move by text line; moving by wrapped screen row is the
    /// app's job, as only it knows the layout.
    Up = 2,
    Down = 3,
    LineStart = 4,
    LineEnd = 5,
    LineMiddle = 6,
    DocumentStart = 7,
    DocumentEnd = 8,
    WordLeft = 9,
    WordRight = 10,
}

impl AuedMotion {
    fn from_i32(value: i32) -> Option<Self> {
        use AuedMotion::*;
        [
            Left,
            Right,
            Up,
            Down,
            LineStart,
            LineEnd,
            LineMiddle,
            DocumentStart,
            DocumentEnd,
            WordLeft,
            WordRight,
        ]
        .into_iter()
        .find(|m| *m as i32 == value)
    }
}

thread_local! {
    static LAST_ERROR: RefCell<String> = const { RefCell::new(String::new()) };
}

fn set_error(message: impl Into<String>) {
    LAST_ERROR.with(|e| *e.borrow_mut() = message.into());
}

fn status_of(error: &io::Error) -> AuedStatus {
    if let Some(unencodable) = Unencodable::of(error) {
        set_error(unencodable.ch.to_string());
        return AuedStatus::Unencodable;
    }
    set_error(error.to_string());
    if let Some(reason) = CryptError::of(error) {
        return match reason {
            CryptError::NoKey => AuedStatus::NoKey,
            CryptError::WrongKey => AuedStatus::WrongKey,
            CryptError::NeedsPassword => AuedStatus::NeedsPassword,
            CryptError::WrongPassword => AuedStatus::WrongPassword,
            CryptError::Damaged => AuedStatus::Damaged,
            CryptError::NotUtf8 => AuedStatus::DecryptedNotUtf8,
            CryptError::Unsupported => AuedStatus::NoEncryption,
            CryptError::BadKey => AuedStatus::BadKey,
            CryptError::BadRecipient => AuedStatus::Other,
        };
    }
    match error.kind() {
        io::ErrorKind::NotFound => AuedStatus::NotFound,
        io::ErrorKind::PermissionDenied => AuedStatus::PermissionDenied,
        io::ErrorKind::InvalidData => AuedStatus::NotUtf8,
        io::ErrorKind::IsADirectory => AuedStatus::IsFolder,
        io::ErrorKind::AlreadyExists => AuedStatus::AlreadyExists,
        io::ErrorKind::InvalidInput => AuedStatus::InvalidArgument,
        _ => AuedStatus::Other,
    }
}

fn invalid(message: &str) -> AuedStatus {
    set_error(message);
    AuedStatus::InvalidArgument
}

fn out_str(text: String) -> AuedStr {
    if text.is_empty() {
        return AuedStr {
            ptr: ptr::null_mut(),
            len: 0,
        };
    }
    let bytes = text.into_bytes().into_boxed_slice();
    let len = bytes.len();
    AuedStr {
        ptr: Box::into_raw(bytes) as *mut u8,
        len,
    }
}

/// The text at `ptr`/`len`, or `None` if it isn't UTF-8.
unsafe fn in_str<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    if ptr.is_null() {
        return (len == 0).then_some("");
    }
    std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).ok()
}

/// Hands `ranges` to the caller; none have a null `ptr`.
fn out_ranges(ranges: Vec<(usize, usize)>) -> AuedRanges {
    if ranges.is_empty() {
        return AuedRanges {
            ptr: ptr::null_mut(),
            count: 0,
        };
    }
    let count = ranges.len();
    let flat: Box<[usize]> = ranges.into_iter().flat_map(|(s, e)| [s, e]).collect();
    AuedRanges {
        ptr: Box::into_raw(flat) as *mut usize,
        count,
    }
}

unsafe fn write<T>(out: *mut T, value: T) {
    if !out.is_null() {
        out.write(value);
    }
}

/// Runs `f` on the workspace, or returns `default` for a null handle or
/// a panic.
unsafe fn with_ws<T>(ws: *mut Workspace, default: T, f: impl FnOnce(&mut Workspace) -> T) -> T {
    match ws.as_mut() {
        None => default,
        Some(ws) => catch_unwind(AssertUnwindSafe(|| f(ws))).unwrap_or(default),
    }
}

/// Runs `f` on the active tab's document.
unsafe fn with_doc<T>(ws: *mut Workspace, default: T, f: impl FnOnce(&mut Buffer) -> T) -> T {
    with_ws(ws, default, |ws| f(ws.active_mut()))
}

/// Like [`with_ws`] for functions returning a status.
unsafe fn file_op(ws: *mut Workspace, f: impl FnOnce(&mut Workspace) -> AuedStatus) -> AuedStatus {
    if ws.is_null() {
        return invalid("no workspace");
    }
    with_ws(ws, AuedStatus::Other, f)
}

/// The bytes at `ptr`/`len`, copied (none for a null pointer).
unsafe fn in_bytes(ptr: *const u8, len: usize) -> Vec<u8> {
    if ptr.is_null() || len == 0 {
        return Vec::new();
    }
    std::slice::from_raw_parts(ptr, len).to_vec()
}

/// `bytes` handed out as an [`AuedStr`], freed with `aued_str_free`.
fn out_bytes(bytes: Vec<u8>) -> AuedStr {
    if bytes.is_empty() {
        return AuedStr {
            ptr: ptr::null_mut(),
            len: 0,
        };
    }
    let bytes = bytes.into_boxed_slice();
    let len = bytes.len();
    AuedStr {
        ptr: Box::into_raw(bytes) as *mut u8,
        len,
    }
}

unsafe fn in_path(ptr: *const u8, len: usize) -> Option<PathBuf> {
    in_str(ptr, len)
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
}

// ---------------------------------------------------------------- general

#[no_mangle]
pub extern "C" fn aued_api_version() -> u32 {
    API_VERSION
}

#[no_mangle]
pub unsafe extern "C" fn aued_str_free(s: AuedStr) {
    if !s.ptr.is_null() {
        drop(Box::from_raw(ptr::slice_from_raw_parts_mut(s.ptr, s.len)));
    }
}

#[no_mangle]
pub unsafe extern "C" fn aued_ranges_free(r: AuedRanges) {
    if !r.ptr.is_null() {
        drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
            r.ptr,
            r.count * 2,
        )));
    }
}

/// The message for the last failed file operation on this thread.
#[no_mangle]
pub extern "C" fn aued_last_error() -> AuedStr {
    out_str(LAST_ERROR.with(|e| e.borrow().clone()))
}

/// Allocates `len` zeroed bytes (at least one), aligned to 8 bytes, for
/// the caller's arguments and out values. Free with [`aued_buf_free`] and
/// the same `len`.
#[no_mangle]
pub extern "C" fn aued_buf_new(len: usize) -> *mut u8 {
    let words = len.max(1).div_ceil(8);
    Box::into_raw(vec![0u64; words].into_boxed_slice()) as *mut u8
}

#[no_mangle]
pub unsafe extern "C" fn aued_buf_free(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        let words = len.max(1).div_ceil(8);
        drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
            ptr as *mut u64,
            words,
        )));
    }
}

// ---------------------------------------------------------------- language

thread_local! {
    // Parsed once per language, not on every call.
    static TRANSLATIONS: RefCell<Option<Translations>> = const { RefCell::new(None) };
}

/// The language to start in, as a code (`en`, `es`, `zh-CN`): the one
/// saved in the settings file (shared with the console), else the
/// system's from the environment (desktop), else `locale` (the app's
/// platform locale, such as `es_MX` on a phone), else English.
#[no_mangle]
pub unsafe extern "C" fn aued_lang_startup(locale: *const u8, len: usize) -> AuedStr {
    let locale = in_str(locale, len).unwrap_or("");
    let lang = catch_unwind(|| {
        let env = |name: &str| std::env::var(name).ok();
        settings::settings_path(env, std::env::consts::OS)
            .and_then(|path| Settings::load(&path).get("lang").and_then(Lang::from_code))
            .or_else(|| i18n::detect_system_lang(env))
            .or_else(|| Lang::from_code(locale))
            .unwrap_or(Lang::En)
    })
    .unwrap_or(Lang::En);
    out_str(lang.code().to_string())
}

/// The languages, as `code\0name\0code\0name…`, each name in its own
/// language ("Español"), for a language picker.
#[no_mangle]
pub unsafe extern "C" fn aued_lang_list() -> AuedStr {
    let list: Vec<&str> = Lang::ALL
        .iter()
        .flat_map(|l| [l.code(), l.native_name()])
        .collect();
    out_str(list.join("\0"))
}

/// Where the settings file is (shared with the console); empty if there
/// is no folder for it, such as without HOME.
#[no_mangle]
pub unsafe extern "C" fn aued_settings_path() -> AuedStr {
    let path = catch_unwind(|| {
        let env = |name: &str| std::env::var(name).ok();
        settings::settings_path(env, std::env::consts::OS)
    })
    .ok()
    .flatten();
    out_str(path.map(|p| p.display().to_string()).unwrap_or_default())
}

/// aued's version, as in its Cargo.toml (`0.1.0`), for About.
#[no_mangle]
pub extern "C" fn aued_version() -> AuedStr {
    out_str(env!("CARGO_PKG_VERSION").to_string())
}

/// The licenses of the crates built into this library, one entry per
/// crate, written by `licenses/collect.py` (run it after a dependency
/// changes): a line `@@ name version: license`, then its text, where
/// `=apache` stands for [`APACHE`].
const THIRD_PARTY: &str = include_str!("../licenses/third-party.txt");
const APACHE: &str = include_str!("../licenses/apache-2.0.txt");

/// (crate name, license text) for every crate in [`THIRD_PARTY`]; the
/// file's first lines, before the first entry, are comments.
fn licenses() -> Vec<(&'static str, &'static str)> {
    THIRD_PARTY
        .split("\n@@ ")
        .skip(1)
        .map(|entry| {
            let (header, text) = entry.split_once('\n').unwrap_or((entry, ""));
            let name = header.split(' ').next().unwrap_or(header);
            let text = text.trim();
            (name, if text == "=apache" { APACHE } else { text })
        })
        .collect()
}

/// The licenses as `name\0text\0name\0text…`, for the app's license
/// page.
#[no_mangle]
pub extern "C" fn aued_licenses() -> AuedStr {
    let parts: Vec<&str> = licenses().into_iter().flat_map(|(n, t)| [n, t]).collect();
    out_str(parts.join("\0"))
}

/// Whether the app runs in a remote desktop session (on Windows, as
/// over RDP), where a phone's keyboard may cover the window: the app
/// then starts with its edit panel. Always false elsewhere.
#[no_mangle]
pub extern "C" fn aued_remote_session() -> bool {
    remote_session()
}

#[cfg(windows)]
fn remote_session() -> bool {
    // From user32, which every Windows app links.
    #[link(name = "user32")]
    extern "system" {
        fn GetSystemMetrics(index: i32) -> i32;
    }
    const SM_REMOTESESSION: i32 = 0x1000;
    // SAFETY: GetSystemMetrics takes a plain index and has no
    // preconditions.
    unsafe { GetSystemMetrics(SM_REMOTESESSION) != 0 }
}

#[cfg(not(windows))]
fn remote_session() -> bool {
    false
}

/// Saves `lang` (a code) as the language in the settings file at `path`,
/// keeping its other lines. An unknown code is an invalid argument.
#[no_mangle]
pub unsafe extern "C" fn aued_lang_save(
    lang: *const u8,
    lang_len: usize,
    path: *const u8,
    path_len: usize,
) -> AuedStatus {
    let Some(lang) = in_str(lang, lang_len).and_then(Lang::from_code) else {
        return invalid("unknown language");
    };
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    match catch_unwind(|| Settings::update(&path, "lang", lang.code())) {
        Ok(Ok(())) => AuedStatus::Ok,
        Ok(Err(e)) => {
            set_error(e.to_string());
            status_of(&e)
        }
        Err(_) => {
            set_error("internal error".to_string());
            AuedStatus::Other
        }
    }
}

/// The value of `key` in the settings file at `path`; empty when the file
/// or the key is missing.
#[no_mangle]
pub unsafe extern "C" fn aued_setting_get(
    path: *const u8,
    path_len: usize,
    key: *const u8,
    key_len: usize,
) -> AuedStr {
    let (Some(path), Some(key)) = (in_path(path, path_len), in_str(key, key_len)) else {
        return out_str(String::new());
    };
    let value = catch_unwind(|| Settings::load(&path).get(key).map(str::to_string));
    out_str(value.ok().flatten().unwrap_or_default())
}

/// Sets `key` to `value` in the settings file at `path`, keeping its
/// other lines. A key must be a plain name (letters, digits, `-`, `_`)
/// and a value one line.
#[no_mangle]
pub unsafe extern "C" fn aued_setting_set(
    path: *const u8,
    path_len: usize,
    key: *const u8,
    key_len: usize,
    value: *const u8,
    value_len: usize,
) -> AuedStatus {
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    let plain = |k: &str| {
        !k.is_empty()
            && k.chars()
                .all(|c| c.is_alphanumeric() || c == '-' || c == '_')
    };
    let Some(key) = in_str(key, key_len).filter(|k| plain(k)) else {
        return invalid("the key is not a plain name");
    };
    let Some(value) = in_str(value, value_len).filter(|v| !v.contains(['\n', '\r'])) else {
        return invalid("the value is not one line of UTF-8");
    };
    match catch_unwind(|| Settings::update(&path, key, value)) {
        Ok(Ok(())) => AuedStatus::Ok,
        Ok(Err(e)) => {
            set_error(e.to_string());
            status_of(&e)
        }
        Err(_) => {
            set_error("internal error".to_string());
            AuedStatus::Other
        }
    }
}

/// The recently used files, newest first, from the `recent` file next to
/// the settings file at `settings`: paths separated by NUL bytes, empty
/// if there are none.
#[no_mangle]
pub unsafe extern "C" fn aued_recent_list(settings: *const u8, settings_len: usize) -> AuedStr {
    let Some(settings) = in_path(settings, settings_len) else {
        return out_str(String::new());
    };
    let list = catch_unwind(|| recent::load(&recent::recent_path(&settings)));
    out_str(list.unwrap_or_default().join("\0"))
}

/// Puts `file` first in the recent files next to the settings file at
/// `settings`, if `add`; else takes it out of them.
#[no_mangle]
pub unsafe extern "C" fn aued_recent_change(
    settings: *const u8,
    settings_len: usize,
    file: *const u8,
    file_len: usize,
    add: bool,
) -> AuedStatus {
    let Some(settings) = in_path(settings, settings_len) else {
        return invalid("the settings path is empty or not UTF-8");
    };
    let Some(file) = in_str(file, file_len).filter(|f| !f.contains(['\n', '\r', '\0'])) else {
        return invalid("the file is not one line of UTF-8");
    };
    let path = recent::recent_path(&settings);
    let result = catch_unwind(|| {
        if add {
            recent::add(&path, file)
        } else {
            recent::remove(&path, file)
        }
    });
    match result {
        Ok(Ok(())) => AuedStatus::Ok,
        Ok(Err(e)) => {
            set_error(e.to_string());
            status_of(&e)
        }
        Err(_) => {
            set_error("internal error".to_string());
            AuedStatus::Other
        }
    }
}

/// The text for `key` in language `lang` (a code; unknown means English),
/// with its variables filled from `args`: names and values separated by
/// NUL bytes, `name\0value\0name\0value`. File names can't contain NUL,
/// so any value fits. A missing text falls back to English, then to the
/// key itself.
#[no_mangle]
pub unsafe extern "C" fn aued_translate(
    lang: *const u8,
    lang_len: usize,
    key: *const u8,
    key_len: usize,
    args: *const u8,
    args_len: usize,
) -> AuedStr {
    let (Some(lang), Some(key), Some(args)) = (
        in_str(lang, lang_len),
        in_str(key, key_len),
        in_str(args, args_len),
    ) else {
        return out_str(String::new());
    };
    let lang = Lang::from_code(lang).unwrap_or(Lang::En);
    let pairs: Vec<&str> = if args.is_empty() {
        Vec::new()
    } else {
        args.split('\0').collect()
    };
    let args: Vec<(&str, &str)> = pairs
        .as_chunks::<2>()
        .0
        .iter()
        .map(|[name, value]| (*name, *value))
        .collect();
    let text = catch_unwind(AssertUnwindSafe(|| {
        TRANSLATIONS.with(|cache| {
            let mut cache = cache.borrow_mut();
            if cache.as_ref().is_none_or(|t| t.lang() != lang) {
                *cache = Some(Translations::new(lang));
            }
            cache
                .as_ref()
                .map(|t| t.format(key, &args))
                .unwrap_or_default()
        })
    }))
    .unwrap_or_else(|_| key.to_string());
    out_str(text)
}

// ---------------------------------------------------------------- tabs

/// A new workspace with one empty, untitled tab.
#[no_mangle]
pub extern "C" fn aued_workspace_new() -> *mut Workspace {
    Box::into_raw(Box::new(Workspace::new()))
}

#[no_mangle]
pub unsafe extern "C" fn aued_workspace_free(ws: *mut Workspace) {
    if !ws.is_null() {
        drop(Box::from_raw(ws));
    }
}

#[no_mangle]
pub unsafe extern "C" fn aued_tab_count(ws: *mut Workspace) -> usize {
    with_ws(ws, 0, |ws| ws.len())
}

#[no_mangle]
pub unsafe extern "C" fn aued_tab_active(ws: *mut Workspace) -> usize {
    with_ws(ws, 0, |ws| ws.active_index())
}

#[no_mangle]
pub unsafe extern "C" fn aued_tab_switch(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.switch_to(index))
}

/// Adds an empty tab right after the active one, makes it active and
/// returns its index.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_new(ws: *mut Workspace) -> usize {
    with_ws(ws, 0, |ws| ws.new_tab())
}

/// Opens a file in a new tab, or switches to its tab if it is already
/// open; the tab's index goes to `out_index`. An empty untitled active
/// tab is replaced instead of kept.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_open(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    out_index: *mut usize,
) -> AuedStatus {
    open_with(ws, path, path_len, out_index, |ws, p| ws.open(p))
}

/// Like `aued_tab_open`, for a file encrypted with a password (which
/// later saves use again); `aued_tab_open` says `NeedsPassword` for one.
/// A wrong password gives `WrongPassword`; a plain file opens as usual.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_open_with_password(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    password: *const u8,
    password_len: usize,
    out_index: *mut usize,
) -> AuedStatus {
    let Some(password) = in_str(password, password_len).filter(|p| !p.is_empty()) else {
        return invalid("the password is empty or not UTF-8");
    };
    open_with(ws, path, path_len, out_index, |ws, p| {
        ws.open_with_password(p, password)
    })
}

/// Like `aued_tab_open`, but a path with nothing there yet opens an empty
/// tab for it, which the first save creates.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_open_or_new(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    out_index: *mut usize,
) -> AuedStatus {
    open_with(ws, path, path_len, out_index, |ws, p| ws.open_or_new(p))
}

unsafe fn open_with(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    out_index: *mut usize,
    open: impl FnOnce(&mut Workspace, &Path) -> io::Result<usize>,
) -> AuedStatus {
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    file_op(ws, |ws| {
        // Checked first: on some systems reading a folder gives a vague
        // error, or none until the first read.
        if path.is_dir() {
            set_error(format!("{} is a folder", path.display()));
            return AuedStatus::IsFolder;
        }
        match open(ws, &path) {
            Ok(index) => {
                write(out_index, index);
                AuedStatus::Ok
            }
            Err(e) => status_of(&e),
        }
    })
}

/// The tab's permanent id, which follows it when tabs move and is never
/// given to another tab; -1 for an index out of range.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_id(ws: *mut Workspace, index: usize) -> i64 {
    with_ws(ws, -1, |ws| ws.id(index).map_or(-1, |id| id as i64))
}

/// Whether the tab is locked against edits (Ctrl+L, `--read-only`). The
/// library only remembers it: the app blocks the edits.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_read_only(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.is_read_only(index))
}

/// Locks or unlocks a tab; false if there is no such tab.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_set_read_only(
    ws: *mut Workspace,
    index: usize,
    read_only: bool,
) -> bool {
    with_ws(ws, false, |ws| ws.set_read_only(index, read_only))
}

/// Where the tab with `id` is now; -1 if it was closed.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_index_of(ws: *mut Workspace, id: i64) -> i64 {
    with_ws(ws, -1, |ws| {
        u64::try_from(id)
            .ok()
            .and_then(|id| ws.index_of(id))
            .map_or(-1, |i| i as i64)
    })
}

/// Closes a tab without asking: the app asks first if it has unsaved
/// changes. Closing the last tab leaves one empty tab.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_close(ws: *mut Workspace, index: usize) {
    with_ws(ws, (), |ws| ws.close(index))
}

#[no_mangle]
pub unsafe extern "C" fn aued_tab_move(ws: *mut Workspace, from: usize, to: usize) -> bool {
    with_ws(ws, false, |ws| ws.move_tab(from, to))
}

/// The tab's file path; empty for an untitled tab or an index out of range.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_path(ws: *mut Workspace, index: usize) -> AuedStr {
    with_ws(ws, out_str(String::new()), |ws| {
        let path = ws.get(index).and_then(Buffer::path);
        out_str(path.map(|p| p.display().to_string()).unwrap_or_default())
    })
}

/// The name given to an untitled tab; empty if it has none.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_name(ws: *mut Workspace, index: usize) -> AuedStr {
    with_ws(ws, out_str(String::new()), |ws| {
        out_str(ws.tab_name(index).unwrap_or_default().to_string())
    })
}

/// Renames the tab at `index`: an untitled one takes the name, one with
/// a file has the file renamed in its folder. `InvalidArgument` for a bad
/// name or index, `AlreadyExists` if the name is another file's.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_rename(
    ws: *mut Workspace,
    index: usize,
    name: *const u8,
    name_len: usize,
) -> AuedStatus {
    let Some(name) = in_str(name, name_len) else {
        return invalid("the name is not UTF-8");
    };
    file_op(ws, |ws| match ws.rename(index, name) {
        Ok(()) => AuedStatus::Ok,
        Err(e) => status_of(&e),
    })
}

/// Whether the tab at `index` is saved encrypted.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_is_encrypted(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.is_encrypted(index))
}

/// How the tab at `index` is saved (see `aued_core::encoding`): an
/// `AuedEncoding`; UTF-8 for an encrypted one, or no such tab.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_encoding(ws: *mut Workspace, index: usize) -> i32 {
    with_ws(ws, AuedEncoding::Utf8 as i32, |ws| {
        ws.get(index)
            .map_or(AuedEncoding::Utf8, |b| AuedEncoding::from(b.encoding())) as i32
    })
}

/// Saves the active tab as UTF-8 from its next save on (File ▸ Save as
/// UTF-8); until then it is unsaved, if it was another encoding.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_use_utf8(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.set_encoding(Encoding::Utf8));
}

/// Whether the tab at `index` is saved encrypted with a password.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_has_password(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.has_password(index))
}

/// Uses the key next to the settings file at `settings` for encrypted
/// files (made by the first save to a `.age` name). Until then, encrypted
/// files can't be opened or made. False for a bad handle or path.
#[no_mangle]
pub unsafe extern "C" fn aued_workspace_use_key(
    ws: *mut Workspace,
    settings: *const u8,
    settings_len: usize,
) -> bool {
    let Some(settings) = in_path(settings, settings_len) else {
        return false;
    };
    with_ws(ws, false, |ws| {
        ws.use_key_file(crypt::key_path(&settings));
        true
    })
}

/// The key file in use, empty if none.
#[no_mangle]
pub unsafe extern "C" fn aued_workspace_key_path(ws: *mut Workspace) -> AuedStr {
    let path = with_ws(ws, None, |ws| {
        ws.key_path().map(|p| p.display().to_string())
    });
    out_str(path.unwrap_or_default())
}

/// Whether there is a key (made the first time a file is saved with it,
/// or restored). False for a bad handle.
#[no_mangle]
pub unsafe extern "C" fn aued_key_exists(ws: *mut Workspace) -> bool {
    with_ws(ws, false, Workspace::has_key)
}

/// Writes a backup of the key to `path`, encrypted with `password` (age's
/// password mode). `NoKey` if there is none yet; an empty password is
/// `InvalidArgument`.
#[no_mangle]
pub unsafe extern "C" fn aued_key_back_up(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    password: *const u8,
    password_len: usize,
) -> AuedStatus {
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    let Some(password) = in_str(password, password_len).filter(|p| !p.is_empty()) else {
        return invalid("the password is empty or not UTF-8");
    };
    file_op(ws, |ws| match ws.back_up_key(&path, password) {
        Ok(()) => AuedStatus::Ok,
        Err(e) => status_of(&e),
    })
}

/// Makes the key in the file at `path` this one: a backup (opened with
/// `password`; none, `password_len` 0, gives `NeedsPassword`, a wrong one
/// `WrongPassword`) or a plain key file. Not a key: `BadKey`. A different
/// key already in use: `AlreadyExists`, unless `replace`, which keeps it
/// as `key-old.txt` beside it. On success `out_result` is 0 installed
/// (there was none), 1 the same key, 2 replaced, with `out_kept` the
/// path the old one was kept at (else empty).
#[no_mangle]
pub unsafe extern "C" fn aued_key_restore(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    password: *const u8,
    password_len: usize,
    replace: bool,
    out_result: *mut i32,
    out_kept: *mut AuedStr,
) -> AuedStatus {
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    let password = if password_len == 0 {
        None
    } else {
        match in_str(password, password_len) {
            Some(p) => Some(p),
            None => return invalid("the password is not UTF-8"),
        }
    };
    file_op(ws, |ws| match ws.restore_key(&path, password, replace) {
        Ok(restored) => {
            let (result, kept) = match restored {
                Restored::Installed => (0, String::new()),
                Restored::Same => (1, String::new()),
                Restored::Replaced(old) => (2, old.display().to_string()),
            };
            write(out_result, result);
            write(out_kept, out_str(kept));
            AuedStatus::Ok
        }
        Err(e) => status_of(&e),
    })
}

#[no_mangle]
pub unsafe extern "C" fn aued_tab_is_dirty(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.get(index).is_some_and(Buffer::is_dirty))
}

/// Whether the tab at `index` has an edit to undo; false if out of range.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_can_undo(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.get(index).is_some_and(Buffer::can_undo))
}

/// Whether the tab at `index` has an undone edit to redo; false if out of
/// range.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_can_redo(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.get(index).is_some_and(Buffer::can_redo))
}

// ---------------------------------------------------------------- views
//
// The window may show several views (groups), each on a tab, the same or
// not, each with its own cursor and selection. The focused view's tab is
// the active tab, so every aued_doc_* function works on it; the
// aued_view_* and the aued_tab_* reading functions below draw the others.
// The aued_group_* functions further down arrange them.

/// How many views (groups) the window is split into.
#[no_mangle]
pub unsafe extern "C" fn aued_view_count(ws: *mut Workspace) -> usize {
    with_ws(ws, 1, |ws| ws.view_count())
}

/// The view being edited, whose tab is the active tab.
#[no_mangle]
pub unsafe extern "C" fn aued_view_focused(ws: *mut Workspace) -> usize {
    with_ws(ws, 0, |ws| ws.focused_view())
}

/// The index of the tab `view` shows, or -1 if there is no such view.
#[no_mangle]
pub unsafe extern "C" fn aued_view_tab(ws: *mut Workspace, view: usize) -> i64 {
    with_ws(ws, -1, |ws| ws.view_tab(view).map_or(-1, |i| i as i64))
}

/// Splits the window: a second view shows the active tab from the same
/// place and is focused. False if there are two already.
#[no_mangle]
pub unsafe extern "C" fn aued_view_split(ws: *mut Workspace) -> bool {
    with_ws(ws, false, |ws| ws.split())
}

/// Back to one view, the focused one.
#[no_mangle]
pub unsafe extern "C" fn aued_view_unsplit(ws: *mut Workspace) {
    with_ws(ws, (), |ws| ws.unsplit())
}

/// Edits in `view` from now on: its tab becomes the active tab, with its
/// cursor. False if there is no such view.
#[no_mangle]
pub unsafe extern "C" fn aued_view_focus(ws: *mut Workspace, view: usize) -> bool {
    with_ws(ws, false, |ws| ws.focus_view(view))
}

/// Shows the tab at `index` in the other view, splitting first if the
/// window isn't, and focuses it. False if there is no such tab.
#[no_mangle]
pub unsafe extern "C" fn aued_view_show_in_other(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.show_in_other_view(index))
}

/// Where `view` has its cursor and mark (-1 for none) in its tab. False,
/// with nothing written, if there is no such view.
#[no_mangle]
pub unsafe extern "C" fn aued_view_caret(
    ws: *mut Workspace,
    view: usize,
    out_cursor: *mut usize,
    out_mark: *mut i64,
) -> bool {
    match with_ws(ws, None, |ws| ws.view_caret(view)) {
        Some(caret) => {
            write(out_cursor, caret.cursor);
            write(out_mark, caret.mark.map_or(-1, |m| m as i64));
            true
        }
        None => false,
    }
}

/// `view`'s column selection's char range on `line` of its tab. False if
/// it has none there.
#[no_mangle]
pub unsafe extern "C" fn aued_view_block_range(
    ws: *mut Workspace,
    view: usize,
    line: usize,
    out_start: *mut usize,
    out_end: *mut usize,
) -> bool {
    let range = with_ws(ws, None, |ws| {
        let block = ws.view_caret(view)?.block?;
        ws.get(ws.view_tab(view)?)?.range_in_block(block, line)
    });
    match range {
        Some((start, end)) => {
            write(out_start, start);
            write(out_end, end);
            true
        }
        None => false,
    }
}

// --------------------------------------------------------------- groups
//
// Views are groups, as in VS Code: columns side by side, each with groups
// one above the other, numbered column by column, top to bottom. Each
// group holds tabs of its own; a tab in several groups (a clone) is one
// document with a cursor in each.

fn side(below: bool) -> GroupSide {
    if below {
        GroupSide::Below
    } else {
        GroupSide::Right
    }
}

/// The most columns of groups.
#[no_mangle]
pub extern "C" fn aued_group_max_columns() -> usize {
    MAX_COLUMNS
}

/// The most groups in a column.
#[no_mangle]
pub extern "C" fn aued_group_max_rows() -> usize {
    MAX_ROWS
}

/// How many columns of groups there are.
#[no_mangle]
pub unsafe extern "C" fn aued_group_columns(ws: *mut Workspace) -> usize {
    with_ws(ws, 1, |ws| ws.columns().len())
}

/// How many groups `column` has, 0 if there is no such column.
#[no_mangle]
pub unsafe extern "C" fn aued_group_column_rows(ws: *mut Workspace, column: usize) -> usize {
    with_ws(ws, 0, |ws| ws.columns().get(column).copied().unwrap_or(0))
}

/// The column and row of group `view`. False, with nothing written, if
/// there is no such group.
#[no_mangle]
pub unsafe extern "C" fn aued_group_place(
    ws: *mut Workspace,
    view: usize,
    out_column: *mut usize,
    out_row: *mut usize,
) -> bool {
    match with_ws(ws, None, |ws| ws.group_place(view)) {
        Some((column, row)) => {
            write(out_column, column);
            write(out_row, row);
            true
        }
        None => false,
    }
}

/// The permanent id of group `view`, never reused; -1 if there is no
/// such group.
#[no_mangle]
pub unsafe extern "C" fn aued_group_id(ws: *mut Workspace, view: usize) -> i64 {
    with_ws(ws, -1, |ws| ws.view_id(view).map_or(-1, i64::from))
}

/// How many tabs group `view` holds (0 if there is no such group).
#[no_mangle]
pub unsafe extern "C" fn aued_group_tab_count(ws: *mut Workspace, view: usize) -> usize {
    with_ws(ws, 0, |ws| ws.group_tabs(view).len())
}

/// The index of group `view`'s `nth` tab, in the tab order; -1 if there
/// is none.
#[no_mangle]
pub unsafe extern "C" fn aued_group_tab_at(ws: *mut Workspace, view: usize, nth: usize) -> i64 {
    with_ws(ws, -1, |ws| {
        ws.group_tabs(view).get(nth).map_or(-1, |&i| i as i64)
    })
}

/// How many groups hold the tab at `index`: more than 1 for a clone.
#[no_mangle]
pub unsafe extern "C" fn aued_group_holders(ws: *mut Workspace, index: usize) -> usize {
    with_ws(ws, 0, |ws| ws.groups_holding(index))
}

/// A new group showing the active tab, to the right of the focused one
/// (in a new column) or below it, and focused. False if there is no room.
#[no_mangle]
pub unsafe extern "C" fn aued_group_split(ws: *mut Workspace, below: bool) -> bool {
    with_ws(ws, false, |ws| {
        ws.clone_to_new_group(ws.active_index(), side(below))
    })
}

/// The tab at `index` also in group `to`, which shows it and is focused.
#[no_mangle]
pub unsafe extern "C" fn aued_group_clone(ws: *mut Workspace, index: usize, to: usize) -> bool {
    with_ws(ws, false, |ws| ws.clone_to_group(index, to))
}

/// The tab at `index` also in a new group, right of the focused one or
/// below it, focused. False if there is no room or no such tab.
#[no_mangle]
pub unsafe extern "C" fn aued_group_clone_new(
    ws: *mut Workspace,
    index: usize,
    below: bool,
) -> bool {
    with_ws(ws, false, |ws| ws.clone_to_new_group(index, side(below)))
}

/// Moves the tab at `index` out of group `from` into group `to`, focused.
/// `from` shows its next tab, or goes if that was its last. False if
/// `from` doesn't hold it, or `to` is `from` or no group.
#[no_mangle]
pub unsafe extern "C" fn aued_group_move(
    ws: *mut Workspace,
    from: usize,
    index: usize,
    to: usize,
) -> bool {
    with_ws(ws, false, |ws| ws.move_to_group(from, index, to))
}

/// Moves the tab at `index` out of group `from` into a new group, right
/// of `from` or below it, focused.
#[no_mangle]
pub unsafe extern "C" fn aued_group_move_new(
    ws: *mut Workspace,
    from: usize,
    index: usize,
    below: bool,
) -> bool {
    with_ws(ws, false, |ws| {
        ws.move_to_new_group(from, index, side(below))
    })
}

/// Closes the tab at `index` in group `view`: a clone only leaves the
/// group; otherwise the document closes. True if the document closed.
#[no_mangle]
pub unsafe extern "C" fn aued_group_close(ws: *mut Workspace, view: usize, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.close_in_group(view, index))
}

/// The number of chars in the tab at `index`; 0 if there is none.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_len_chars(ws: *mut Workspace, index: usize) -> usize {
    with_ws(ws, 0, |ws| ws.get(index).map_or(0, Buffer::len_chars))
}

/// The number of lines in the tab at `index`, as
/// [`aued_doc_line_count`]; 1 if there is no such tab.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_line_count(ws: *mut Workspace, index: usize) -> usize {
    with_ws(ws, 1, |ws| ws.get(index).map_or(1, Buffer::len_lines))
}

/// The text of `line` in the tab at `index`, without its line break;
/// empty if out of range.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_line_text(
    ws: *mut Workspace,
    index: usize,
    line: usize,
) -> AuedStr {
    let text = with_ws(ws, None, |ws| {
        let doc = ws.get(index)?;
        (line < doc.len_lines()).then(|| doc.line_text(line))
    });
    out_str(text.unwrap_or_default())
}

/// The char index where `line` starts in the tab at `index`; its length
/// if out of range.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_line_start(
    ws: *mut Workspace,
    index: usize,
    line: usize,
) -> usize {
    with_ws(ws, 0, |ws| {
        ws.get(index).map_or(0, |doc| {
            if line < doc.len_lines() {
                doc.line_start_char(line)
            } else {
                doc.len_chars()
            }
        })
    })
}

/// The line that char `pos` (clamped) is on in the tab at `index`.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_line_of(ws: *mut Workspace, index: usize, pos: usize) -> usize {
    with_ws(ws, 0, |ws| {
        ws.get(index).map_or(0, |doc| doc.screen_line_col(pos).0)
    })
}

// ---------------------------------------------------------------- documents

/// Opens a document handed out by the system (Android's picker) from its
/// `bytes`: its `address` (a `content://` URI) identifies it, and `name`
/// is shown and decides whether it is an age file. A `password` (or an
/// empty one for none) opens one encrypted with it. One already open just
/// becomes the active tab. Statuses as for `aued_tab_open`.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_open_document(
    ws: *mut Workspace,
    address: *const u8,
    address_len: usize,
    name: *const u8,
    name_len: usize,
    bytes: *const u8,
    bytes_len: usize,
    password: *const u8,
    password_len: usize,
    out_index: *mut usize,
) -> AuedStatus {
    let (Some(address), Some(name)) = (
        in_str(address, address_len).filter(|a| !a.is_empty()),
        in_str(name, name_len).filter(|n| !n.is_empty()),
    ) else {
        return invalid("the address or name is empty or not UTF-8");
    };
    let Some(password) = in_str(password, password_len) else {
        return invalid("the password is not UTF-8");
    };
    let bytes = in_bytes(bytes, bytes_len);
    file_op(ws, |ws| {
        let opened = if password.is_empty() {
            ws.open_document(address, name, bytes)
        } else {
            ws.open_document_with_password(address, name, bytes, password)
        };
        match opened {
            Ok(index) => {
                write(out_index, index);
                AuedStatus::Ok
            }
            Err(e) => status_of(&e),
        }
    })
}

/// Makes the bytes to save the active tab as a document, for the app to
/// write: to its own address, or (Save as) to `address`, named `name`
/// (both empty for its own). `how`: 0 as before (an `.age` name to the
/// key), 1 encrypted to the key, 2 with `password`. Gives a token for
/// `aued_doc_finish_save` once written (or `aued_doc_drop_save` if not),
/// the bytes (freed with `aued_str_free`) and whether the key was just
/// made. A tab that is no document with no `address` is
/// `InvalidArgument`.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_prepare_save(
    ws: *mut Workspace,
    address: *const u8,
    address_len: usize,
    name: *const u8,
    name_len: usize,
    how: i32,
    password: *const u8,
    password_len: usize,
    out_token: *mut u64,
    out_bytes: *mut AuedStr,
    out_key_made: *mut bool,
) -> AuedStatus {
    write(out_token, 0);
    write(out_bytes, out_str(String::new()));
    write(out_key_made, false);
    let (Some(address), Some(name)) = (in_str(address, address_len), in_str(name, name_len)) else {
        return invalid("the address or name is not UTF-8");
    };
    let to = match (address.is_empty(), name.is_empty()) {
        (true, true) => None,
        (false, false) => Some((address, name)),
        _ => return invalid("give both the address and the name, or neither"),
    };
    let how = match how {
        0 => SaveHow::Auto,
        1 => SaveHow::Key,
        2 => match in_str(password, password_len).filter(|p| !p.is_empty()) {
            Some(p) => SaveHow::Password(p.to_string()),
            None => return invalid("the password is empty or not UTF-8"),
        },
        _ => return invalid("no such way to save"),
    };
    file_op(ws, |ws| match ws.prepare_save(to, how) {
        Ok((token, bytes, made)) => {
            write(out_token, token);
            write(out_bytes, self::out_bytes(bytes));
            write(out_key_made, made);
            AuedStatus::Ok
        }
        Err(e) => status_of(&e),
    })
}

/// The bytes of the save `token` were written: its tab is saved (unless
/// it changed meanwhile). False if there is no such save or tab.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_finish_save(ws: *mut Workspace, token: u64) -> bool {
    with_ws(ws, false, |ws| ws.finish_save(token))
}

/// The bytes of the save `token` could not be written: it is forgotten.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_drop_save(ws: *mut Workspace, token: u64) {
    with_ws(ws, (), |ws| ws.drop_save(token))
}

/// The name to show for the tab at `index`: its document's, its file's,
/// or the one given to it while untitled (empty for none).
#[no_mangle]
pub unsafe extern "C" fn aued_tab_display_name(ws: *mut Workspace, index: usize) -> AuedStr {
    with_ws(ws, out_str(String::new()), |ws| {
        out_str(ws.display_name(index).unwrap_or_default())
    })
}

/// Whether the tab at `index` is a document handed out by the system
/// rather than a file.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_is_document(ws: *mut Workspace, index: usize) -> bool {
    with_ws(ws, false, |ws| ws.is_document(index))
}

// ---------------------------------------------------------------- files

/// Saves the active tab to its file. An untitled tab gives
/// `InvalidArgument`: the app asks for a name and uses
/// [`aued_doc_save_as`].
#[no_mangle]
pub unsafe extern "C" fn aued_doc_save(ws: *mut Workspace) -> AuedStatus {
    file_op(ws, |ws| {
        let doc = ws.active_mut();
        if doc.path().is_none() {
            return invalid("the tab has no file name yet");
        }
        match doc.save() {
            Ok(()) => AuedStatus::Ok,
            Err(e) => status_of(&e),
        }
    })
}

/// Saves the active tab to `path`, which becomes its file. Overwrites an
/// existing file: the app asks first. A name ending in `.age` saves it
/// encrypted, and an encrypted tab stays encrypted; `out_key_made` is set
/// to whether the key file was just made, so the user can be told to
/// keep a copy.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_save_as(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    out_key_made: *mut bool,
) -> AuedStatus {
    write(out_key_made, false);
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    file_op(ws, |ws| {
        if Path::new(&path).is_dir() {
            set_error(format!("{} is a folder", path.display()));
            return AuedStatus::IsFolder;
        }
        match ws.save_active_as(&path) {
            Ok(made) => {
                write(out_key_made, made);
                AuedStatus::Ok
            }
            Err(e) => status_of(&e),
        }
    })
}

/// Like `aued_doc_save_as`, but encrypted to the key, whatever the name
/// and however the tab was encrypted before (a tab with a password
/// switches to the key); later saves use it again. `out_key_made` as in
/// `aued_doc_save_as`.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_save_as_with_key(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    out_key_made: *mut bool,
) -> AuedStatus {
    write(out_key_made, false);
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    file_op(ws, |ws| {
        if Path::new(&path).is_dir() {
            set_error(format!("{} is a folder", path.display()));
            return AuedStatus::IsFolder;
        }
        match ws.save_active_with_key(&path) {
            Ok(made) => {
                write(out_key_made, made);
                AuedStatus::Ok
            }
            Err(e) => status_of(&e),
        }
    })
}

/// Like `aued_doc_save_as`, but encrypted with `password`, whatever the
/// name; later saves use it again. A tab encrypted to the key switches to
/// the password. An empty password is `InvalidArgument`.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_save_as_with_password(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    password: *const u8,
    password_len: usize,
) -> AuedStatus {
    let Some(path) = in_path(path, path_len) else {
        return invalid("the path is empty or not UTF-8");
    };
    let Some(password) = in_str(password, password_len).filter(|p| !p.is_empty()) else {
        return invalid("the password is empty or not UTF-8");
    };
    file_op(ws, |ws| {
        if Path::new(&path).is_dir() {
            set_error(format!("{} is a folder", path.display()));
            return AuedStatus::IsFolder;
        }
        match ws.save_active_with_password(&path, password) {
            Ok(()) => AuedStatus::Ok,
            Err(e) => status_of(&e),
        }
    })
}

/// Whether saving the active tab to `path` should first ask: the key or
/// a password? True for a `.age` name, unless the tab already has a
/// password, or `own_path` (Ctrl+S to its file) and it is encrypted to
/// the key. False for a bad handle or path.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_asks_how_to_encrypt(
    ws: *mut Workspace,
    path: *const u8,
    path_len: usize,
    own_path: bool,
) -> bool {
    let Some(path) = in_path(path, path_len) else {
        return false;
    };
    with_doc(ws, false, |doc| doc.asks_how_to_encrypt(&path, own_path))
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_is_dirty(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.is_dirty())
}

// ---------------------------------------------------------------- reading

#[no_mangle]
pub unsafe extern "C" fn aued_doc_len_chars(ws: *mut Workspace) -> usize {
    with_doc(ws, 0, |doc| doc.len_chars())
}

/// The number of lines; an empty document, or one ending in a line
/// break, has an empty last line.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_line_count(ws: *mut Workspace) -> usize {
    with_doc(ws, 0, |doc| doc.len_lines())
}

/// The text of `line` without its line break; empty if out of range.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_line_text(ws: *mut Workspace, line: usize) -> AuedStr {
    with_doc(ws, out_str(String::new()), |doc| {
        out_str(if line < doc.len_lines() {
            doc.line_text(line)
        } else {
            String::new()
        })
    })
}

/// The char index where `line` starts; the document's length if out of
/// range.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_line_start(ws: *mut Workspace, line: usize) -> usize {
    with_doc(ws, 0, |doc| {
        if line < doc.len_lines() {
            doc.line_start_char(line)
        } else {
            doc.len_chars()
        }
    })
}

/// The whole document. For drawing, [`aued_doc_line_text`] on the visible
/// lines is cheaper.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_text(ws: *mut Workspace) -> AuedStr {
    with_doc(ws, out_str(String::new()), |doc| out_str(doc.text()))
}

// ---------------------------------------------------------------- cursor

#[no_mangle]
pub unsafe extern "C" fn aued_doc_cursor(ws: *mut Workspace) -> usize {
    with_doc(ws, 0, |doc| doc.cursor())
}

/// Moves the cursor to `pos`, clamped to the document.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_set_cursor(ws: *mut Workspace, pos: usize) {
    with_doc(ws, (), |doc| doc.set_cursor(pos))
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_cursor_line_col(
    ws: *mut Workspace,
    out_line: *mut usize,
    out_col: *mut usize,
) {
    let (line, col) = with_doc(ws, (0, 0), |doc| doc.cursor_line_col());
    write(out_line, line);
    write(out_col, col);
}

/// Moves the cursor; `motion` is an [`AuedMotion`]. False for an unknown
/// motion.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_move(ws: *mut Workspace, motion: i32) -> bool {
    let Some(motion) = AuedMotion::from_i32(motion) else {
        return false;
    };
    with_doc(ws, false, |doc| {
        match motion {
            AuedMotion::Left => doc.move_left(1),
            AuedMotion::Right => doc.move_right(1),
            AuedMotion::Up => doc.move_up(),
            AuedMotion::Down => doc.move_down(),
            AuedMotion::LineStart => doc.move_line_start(),
            AuedMotion::LineEnd => doc.move_line_end(),
            AuedMotion::LineMiddle => doc.move_line_middle(),
            AuedMotion::DocumentStart => doc.move_document_start(),
            AuedMotion::DocumentEnd => doc.move_document_end(),
            AuedMotion::WordLeft => doc.move_word_left(),
            AuedMotion::WordRight => doc.move_word_right(),
        }
        true
    })
}

/// Moves to the start of `line` (0-based), clamped to the last line.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_goto_line(ws: *mut Workspace, line: usize) {
    with_doc(ws, (), |doc| doc.goto_line(line))
}

// ---------------------------------------------------------------- editing

/// Types or pastes `text` at the cursor. False if it isn't UTF-8.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_insert(ws: *mut Workspace, text: *const u8, len: usize) -> bool {
    let Some(text) = in_str(text, len) else {
        return false;
    };
    with_doc(ws, false, |doc| {
        doc.insert(text);
        true
    })
}

/// Deletes `count` chars before the cursor (Backspace).
#[no_mangle]
pub unsafe extern "C" fn aued_doc_delete_backward(ws: *mut Workspace, count: usize) {
    with_doc(ws, (), |doc| doc.delete_backward(count))
}

/// Deletes `count` chars after the cursor (Delete).
#[no_mangle]
pub unsafe extern "C" fn aued_doc_delete_forward(ws: *mut Workspace, count: usize) {
    with_doc(ws, (), |doc| doc.delete_forward(count))
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_undo(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.undo())
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_redo(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.redo())
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_can_undo(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.can_undo())
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_can_redo(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.can_redo())
}

// ---------------------------------------------------------------- mark and copy

/// The mark's position, or -1 if there is no mark.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_mark(ws: *mut Workspace) -> i64 {
    with_doc(ws, -1, |doc| doc.mark().map_or(-1, |m| m as i64))
}

/// Sets the mark at the cursor, or clears it if set (F8 / Ctrl+K).
#[no_mangle]
pub unsafe extern "C" fn aued_doc_toggle_mark(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.toggle_mark())
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_clear_mark(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.clear_mark())
}

/// Sets the mark at `pos`, clamped to the document (e.g. where a drag
/// started).
#[no_mangle]
pub unsafe extern "C" fn aued_doc_set_mark(ws: *mut Workspace, pos: usize) {
    with_doc(ws, (), |doc| doc.set_mark(pos))
}

/// Selects the whole document: the mark at its start, the cursor at its
/// end.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_select_all(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.select_all())
}

/// Replaces the text between the mark and the cursor with `text` (UTF-8;
/// empty deletes it) as one undo step and clears the mark. False, changing
/// nothing, if nothing is selected or `text` isn't UTF-8.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_replace_selection(
    ws: *mut Workspace,
    text: *const u8,
    text_len: usize,
) -> bool {
    let Some(text) = in_str(text, text_len) else {
        return false;
    };
    with_doc(ws, false, |doc| doc.replace_selection(text))
}

/// Selects from the cursor to the start of the document, the cursor
/// staying. False with the cursor already at the start.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_select_to_start(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.select_to_start())
}

/// Selects from the cursor to the end of the document, the cursor
/// staying. False with the cursor already at the end.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_select_to_end(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.select_to_end())
}

// ---------------------------------------------------------------- images

/// Where the image that `line` (UTF-8) of the tab at `index` shows is
/// (see `aued_core::images`): empty if it isn't an image line, or the
/// tab isn't a file on this device. Freed with `aued_str_free`.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_image_path(
    ws: *mut Workspace,
    index: usize,
    line: *const u8,
    line_len: usize,
) -> AuedStr {
    let Some(line) = in_str(line, line_len) else {
        return out_str(String::new());
    };
    with_ws(ws, out_str(String::new()), |ws| {
        let path = ws.image_path(index, line);
        out_str(path.map(|p| p.display().to_string()).unwrap_or_default())
    })
}

/// Saves an image (`bytes`) beside the active tab's file as `name` (UTF-8,
/// such as `screenshot.png`; `-2`, `-3`… added if taken), and inserts
/// the line that shows it at the cursor, as one undo step. `NotAFile`
/// for a tab not saved as a file, `NotSaved` for one with an `.age`
/// name not saved encrypted yet. An encrypted tab's image is encrypted
/// the same way, and `.age` added to its name.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_add_image(
    ws: *mut Workspace,
    bytes: *const u8,
    bytes_len: usize,
    name: *const u8,
    name_len: usize,
) -> AuedStatus {
    let Some(name) = in_str(name, name_len) else {
        return invalid("the name is not UTF-8");
    };
    let bytes = in_bytes(bytes, bytes_len);
    file_op(ws, |ws| match ws.add_image(&bytes, name) {
        Ok(()) => AuedStatus::Ok,
        Err(e) => match e.get_ref().and_then(|e| e.downcast_ref::<NoImages>()) {
            Some(&no) => {
                set_error(no.to_string());
                no_images_status(no)
            }
            None => status_of(&e),
        },
    })
}

fn no_images_status(no: NoImages) -> AuedStatus {
    match no {
        NoImages::NotAFile => AuedStatus::NotAFile,
        NoImages::NotSaved => AuedStatus::NotSaved,
    }
}

/// Whether the tab at `index` can take images: `Ok`, or `NotAFile` or
/// `NotSaved` as for `aued_doc_add_image`.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_images_refused(ws: *mut Workspace, index: usize) -> AuedStatus {
    with_ws(ws, AuedStatus::InvalidArgument, |ws| {
        ws.images_refused(index)
            .map_or(AuedStatus::Ok, no_images_status)
    })
}

/// What reads the image that `line` (UTF-8) of the tab at `index` shows,
/// decrypting it if needed (with the key, or the tab's password): null
/// if it isn't an image line, or the tab isn't a file on this device.
/// It holds what it needs, so `aued_image_reader_read` may run on any
/// thread, the workspace in use or freed meanwhile. Freed with
/// `aued_image_reader_free`.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_image_reader(
    ws: *mut Workspace,
    index: usize,
    line: *const u8,
    line_len: usize,
) -> *mut ImageReader {
    let Some(line) = in_str(line, line_len) else {
        return ptr::null_mut();
    };
    with_ws(ws, ptr::null_mut(), |ws| {
        ws.image_reader(index, line)
            .map_or(ptr::null_mut(), |r| Box::into_raw(Box::new(r)))
    })
}

/// Reads the image of `reader` into `out_bytes` (freed with
/// `aued_str_free`; empty on failure). An encrypted one that doesn't
/// open gives `NoKey`, `WrongKey`, `NeedsPassword`, `WrongPassword` or
/// `Damaged`.
#[no_mangle]
pub unsafe extern "C" fn aued_image_reader_read(
    reader: *const ImageReader,
    out_bytes: *mut AuedStr,
) -> AuedStatus {
    write(out_bytes, out_str(String::new()));
    let Some(reader) = reader.as_ref() else {
        return invalid("no image reader");
    };
    match reader.read() {
        Ok(bytes) => {
            write(out_bytes, self::out_bytes(bytes));
            AuedStatus::Ok
        }
        Err(e) => status_of(&e),
    }
}

/// Frees a reader from `aued_tab_image_reader`, wiping the password it
/// held. Null is ignored.
#[no_mangle]
pub unsafe extern "C" fn aued_image_reader_free(reader: *mut ImageReader) {
    if !reader.is_null() {
        drop(Box::from_raw(reader));
    }
}

// ---------------------------------------------------------------- export

/// The tab at `index` as an HTML page titled `title` (UTF-8), its images
/// inside and decrypted (see `aued_core::export`), to render with
/// `aued_html_export_render` on any thread, as `aued_image_reader_read`.
/// Null for no such tab. Freed with `aued_html_export_free`.
#[no_mangle]
pub unsafe extern "C" fn aued_tab_html_export(
    ws: *mut Workspace,
    index: usize,
    title: *const u8,
    title_len: usize,
) -> *mut HtmlExport {
    let Some(title) = in_str(title, title_len) else {
        return ptr::null_mut();
    };
    with_ws(ws, ptr::null_mut(), |ws| {
        ws.html_export(index, title)
            .map_or(ptr::null_mut(), |e| Box::into_raw(Box::new(e)))
    })
}

/// The page of `export`, as UTF-8 bytes (freed with `aued_str_free`):
/// empty for a null one.
#[no_mangle]
pub unsafe extern "C" fn aued_html_export_render(export: *const HtmlExport) -> AuedStr {
    match export.as_ref() {
        Some(export) => out_bytes(export.render()),
        None => out_str(String::new()),
    }
}

/// Frees an export from `aued_tab_html_export`. Null is ignored.
#[no_mangle]
pub unsafe extern "C" fn aued_html_export_free(export: *mut HtmlExport) {
    if !export.is_null() {
        drop(Box::from_raw(export));
    }
}

/// Selects the word at the cursor. False on spaces or punctuation.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_select_word(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.select_word())
}

/// Selects the cursor's line with its line break. False if it is empty.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_select_line(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.select_line())
}

/// Duplicates the cursor's line, or the lines a selection or column
/// selection covers, right below them, as one undo step; the cursor and
/// the selection move to the copy.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_duplicate_lines(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.duplicate_lines())
}

/// Deletes the cursor's line with its line break, or the lines a
/// selection or column selection covers, as one undo step; the cursor
/// keeps its column. False (and nothing changed) if the document is empty.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_delete_lines(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.delete_lines())
}

/// Deletes the text between the mark and the cursor as one undo step and
/// gives it in `out`. False (and nothing changed) if nothing is selected.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_cut(ws: *mut Workspace, out: *mut AuedStr) -> bool {
    optional_str(ws, out, |doc| doc.cut())
}

/// The text between the mark and the cursor. False (and `out` untouched)
/// if there is no mark.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_selected_text(ws: *mut Workspace, out: *mut AuedStr) -> bool {
    optional_str(ws, out, |doc| doc.selected_text())
}

/// The current or next word (Alt+W). False if there is none.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_copy_word(ws: *mut Workspace, out: *mut AuedStr) -> bool {
    optional_str(ws, out, |doc| doc.copy_word())
}

/// The line at `offset` from the cursor's (0 current, -1 previous,
/// 1 next), without its line break. False if there is no such line.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_copy_line(
    ws: *mut Workspace,
    offset: i32,
    out: *mut AuedStr,
) -> bool {
    optional_str(ws, out, |doc| doc.copy_line(offset))
}

unsafe fn optional_str(
    ws: *mut Workspace,
    out: *mut AuedStr,
    f: impl FnOnce(&mut Buffer) -> Option<String>,
) -> bool {
    match with_doc(ws, None, |doc| f(doc)) {
        Some(text) => {
            if out.is_null() {
                return true;
            }
            write(out, out_str(text));
            true
        }
        None => false,
    }
}

/// The word at `pos` (for a double click). False on spaces or punctuation.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_word_range_at(
    ws: *mut Workspace,
    pos: usize,
    out_start: *mut usize,
    out_end: *mut usize,
) -> bool {
    match with_doc(ws, None, |doc| doc.word_range_at(pos)) {
        Some((start, end)) => {
            write(out_start, start);
            write(out_end, end);
            true
        }
        None => false,
    }
}

// ---------------------------------------------------------- column selection

/// Starts a column selection at the cursor, or ends the one there is
/// (Ctrl+B). Starting one clears the mark.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_toggle(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.toggle_block())
}

#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_clear(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.clear_block())
}

/// Starts a column selection at (line, screen column), as Alt+drag does.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_start_at(ws: *mut Workspace, line: usize, col: usize) {
    with_doc(ws, (), |doc| doc.start_block_at(line, col))
}

/// Moves the block's moving corner to (line, screen column), starting a
/// block at the cursor if there is none.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_set_head(ws: *mut Workspace, line: usize, col: usize) {
    with_doc(ws, (), |doc| doc.set_block_head(line, col))
}

/// Grows or shrinks the block: `dir` 0 up, 1 down, 2 left, 3 right
/// (Alt+Shift+arrows), starting one at the cursor if there is none.
/// False for an unknown direction.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_move(ws: *mut Workspace, dir: i32) -> bool {
    let dir = match dir {
        0 => BlockMove::Up,
        1 => BlockMove::Down,
        2 => BlockMove::Left,
        3 => BlockMove::Right,
        _ => return false,
    };
    with_doc(ws, (), |doc| doc.move_block_head(dir));
    true
}

/// Moves the block's moving corner to the cursor, after Home, End or a
/// page move.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_follow_cursor(ws: *mut Workspace) {
    with_doc(ws, (), |doc| doc.block_follow_cursor())
}

/// The block's top and bottom lines and left and right screen columns
/// (the right one not included). False, with nothing written, if there
/// is no block.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_bounds(
    ws: *mut Workspace,
    out_top: *mut usize,
    out_bottom: *mut usize,
    out_left: *mut usize,
    out_right: *mut usize,
) -> bool {
    match with_doc(ws, None, |doc| doc.block_bounds()) {
        Some((top, bottom, left, right)) => {
            write(out_top, top);
            write(out_bottom, bottom);
            write(out_left, left);
            write(out_right, right);
            true
        }
        None => false,
    }
}

/// The block's char range on `line`, to highlight. False if the block
/// doesn't cover that line.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_range(
    ws: *mut Workspace,
    line: usize,
    out_start: *mut usize,
    out_end: *mut usize,
) -> bool {
    match with_doc(ws, None, |doc| doc.block_range(line)) {
        Some((start, end)) => {
            write(out_start, start);
            write(out_end, end);
            true
        }
        None => false,
    }
}

/// The (line, screen column) of document position `pos`, as column
/// selection counts columns.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_screen_line_col(
    ws: *mut Workspace,
    pos: usize,
    out_line: *mut usize,
    out_col: *mut usize,
) {
    let (line, col) = with_doc(ws, (0, 0), |doc| doc.screen_line_col(pos));
    write(out_line, line);
    write(out_col, col);
}

/// The block's text, its piece of each line one per line. False if there
/// is no block.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_text(ws: *mut Workspace, out: *mut AuedStr) -> bool {
    optional_str(ws, out, |doc| doc.block_text())
}

/// The block's text, removed from every line as one undo step. False if
/// there is no block.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_cut(ws: *mut Workspace, out: *mut AuedStr) -> bool {
    optional_str(ws, out, |doc| doc.block_cut())
}

/// Puts `text` on every line of the block (one line of text), or one
/// line on each (as many lines as the block), as one undo step. False,
/// changing nothing, for other text, no block, or text that isn't UTF-8.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_insert(
    ws: *mut Workspace,
    text: *const u8,
    text_len: usize,
) -> bool {
    let Some(text) = in_str(text, text_len) else {
        return false;
    };
    with_doc(ws, false, |doc| doc.block_insert(text))
}

/// Backspace on the block: deletes it, or with no width the character
/// before it on every line. False if nothing changed.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_backspace(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.block_backspace())
}

/// Delete on the block: deletes it, or with no width the character after
/// it on every line. False if nothing changed.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_block_delete_forward(ws: *mut Workspace) -> bool {
    with_doc(ws, false, |doc| doc.block_delete_forward())
}

// ---------------------------------------------------------------- search

/// Every match of `query`, ignoring case and accents. No ranges for an
/// empty query or one that isn't UTF-8.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_find_all(
    ws: *mut Workspace,
    query: *const u8,
    len: usize,
) -> AuedRanges {
    out_ranges(match in_str(query, len) {
        Some(query) => with_doc(ws, Vec::new(), |doc| doc.find_all(query)),
        None => Vec::new(),
    })
}

/// Every match of `query` in every tab (see `Workspace::find_in_tabs`),
/// for Find in all tabs. Each match is three ranges in a row: (its tab's
/// id, its line), its chars in the document, and its chars in the text it
/// is shown with; so `count` is three times the matches. `texts` gets
/// those texts, one per line (freed with `aued_str_free`), and `more`
/// whether there are more matches than listed.
#[no_mangle]
pub unsafe extern "C" fn aued_find_in_tabs(
    ws: *mut Workspace,
    query: *const u8,
    len: usize,
    texts: *mut AuedStr,
    more: *mut bool,
) -> AuedRanges {
    let found = match in_str(query, len) {
        Some(query) => with_ws(ws, TabMatches::default(), |ws| ws.find_in_tabs(query)),
        None => TabMatches::default(),
    };
    write(more, found.more);
    let lines: Vec<&str> = found.matches.iter().map(|m| m.text.as_str()).collect();
    // Not made for nobody: it would never be freed.
    if !texts.is_null() {
        texts.write(out_str(lines.join("\n")));
    }
    out_ranges(
        found
            .matches
            .iter()
            .flat_map(|m| [(m.tab as usize, m.line), (m.start, m.end), (m.from, m.to)])
            .collect(),
    )
}

/// Replaces chars `[start, end)` with `text` and puts the cursor after it.
/// False for an invalid range or text that isn't UTF-8.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_replace_range(
    ws: *mut Workspace,
    start: usize,
    end: usize,
    text: *const u8,
    len: usize,
) -> bool {
    let Some(text) = in_str(text, len) else {
        return false;
    };
    with_doc(ws, false, |doc| doc.replace_range(start, end, text))
}

/// Replaces every match of `query` as one undo step; returns how many.
#[no_mangle]
pub unsafe extern "C" fn aued_doc_replace_all(
    ws: *mut Workspace,
    query: *const u8,
    query_len: usize,
    replacement: *const u8,
    replacement_len: usize,
) -> usize {
    let (Some(query), Some(replacement)) = (
        in_str(query, query_len),
        in_str(replacement, replacement_len),
    ) else {
        return 0;
    };
    with_doc(ws, 0, |doc| doc.replace_all(query, replacement))
}

// ---------------------------------------------------------------- file browser

/// What happened after an action in the file browser. `kind`:
/// 0 nothing, 1 open `path`, 2 save to `path`, 3 the folder `path` can't
/// be opened (`error` has the system's message), 4 no folder at the typed
/// `path`. The caller frees `path` and `error` with [`aued_str_free`].
#[repr(C)]
#[derive(Debug)]
pub struct AuedBrowserAction {
    pub kind: i32,
    pub path: AuedStr,
    pub error: AuedStr,
}

fn browser_action(action: browser::Action) -> AuedBrowserAction {
    let (kind, path, error) = match action {
        browser::Action::None => (0, None, String::new()),
        browser::Action::Open(path) => (1, Some(path), String::new()),
        browser::Action::Save(path) => (2, Some(path), String::new()),
        browser::Action::Error(BrowserError::FolderOpenFailed { dir, error }) => {
            (3, Some(dir), error)
        }
        browser::Action::Error(BrowserError::NoSuchFolder(path)) => (4, Some(path), String::new()),
    };
    AuedBrowserAction {
        kind,
        path: out_str(path.map(|p| p.display().to_string()).unwrap_or_default()),
        error: out_str(error),
    }
}

fn no_action() -> AuedBrowserAction {
    browser_action(browser::Action::None)
}

/// Runs `f` on the browser, or returns `default` for a null handle or a
/// panic.
unsafe fn with_browser<T>(b: *mut Browser, default: T, f: impl FnOnce(&mut Browser) -> T) -> T {
    match b.as_mut() {
        None => default,
        Some(b) => catch_unwind(AssertUnwindSafe(|| f(b))).unwrap_or(default),
    }
}

// ---------------------------------------------------------- unsaved
//
// Unsaved changes kept beside the settings between runs (see
// aued_core::unsaved): a store, opened once at start, keeps the
// workspace's tabs and restores the last session's.

/// This run's folder of unsaved changes and what the last run left.
pub struct UnsavedStore {
    store: Unsaved,
    session: Session,
}

unsafe fn with_unsaved<T>(
    h: *mut UnsavedStore,
    default: T,
    f: impl FnOnce(&mut UnsavedStore) -> T,
) -> T {
    match h.as_mut() {
        None => default,
        Some(h) => catch_unwind(AssertUnwindSafe(|| f(h))).unwrap_or(default),
    }
}

/// Opens the unsaved changes kept beside the settings file `settings`
/// (in `unsaved/`): the last session's folder if no running aued holds
/// it, else a new one. The handle goes to `out` (null on failure) and is
/// freed with [`aued_unsaved_free`], which frees the folder for the next
/// run.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_open(
    settings: *const u8,
    settings_len: usize,
    out: *mut *mut UnsavedStore,
) -> AuedStatus {
    write(out, ptr::null_mut());
    let Some(settings) = in_path(settings, settings_len) else {
        return invalid("the settings path is empty or not UTF-8");
    };
    let Some(base) = settings.parent().map(Path::to_path_buf) else {
        return invalid("the settings path has no folder");
    };
    let opened = catch_unwind(|| Unsaved::open(&base));
    match opened {
        Ok(Ok((store, session))) => {
            write(
                out,
                Box::into_raw(Box::new(UnsavedStore { store, session })),
            );
            AuedStatus::Ok
        }
        Ok(Err(e)) => status_of(&e),
        Err(_) => AuedStatus::Other,
    }
}

#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_free(h: *mut UnsavedStore) {
    if !h.is_null() {
        drop(Box::from_raw(h));
    }
}

/// The folder holding the settings file `settings`, where `unsaved/` is.
unsafe fn settings_base(settings: *const u8, settings_len: usize) -> Option<PathBuf> {
    in_path(settings, settings_len)?
        .parent()
        .map(Path::to_path_buf)
}

/// The unsaved folders beside the settings file `settings` held by other
/// running auds (other sessions or screens): their numbers, separated
/// by NUL bytes; empty if none, or if they can't be told.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_others(settings: *const u8, settings_len: usize) -> AuedStr {
    let Some(base) = settings_base(settings, settings_len) else {
        return out_str(String::new());
    };
    let held = catch_unwind(|| Unsaved::others(&base).unwrap_or_default()).unwrap_or_default();
    let list: Vec<String> = held.iter().map(u64::to_string).collect();
    out_str(list.join("\0"))
}

/// Asks the aued holding unsaved folder `n` to keep its changes and
/// close; [`aued_unsaved_quit_state`] tells how it went.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_ask_to_quit(
    settings: *const u8,
    settings_len: usize,
    n: u64,
) -> AuedStatus {
    let Some(base) = settings_base(settings, settings_len) else {
        return invalid("the settings path is empty or not UTF-8");
    };
    match catch_unwind(|| Unsaved::ask_to_quit(&base, n)) {
        Ok(Ok(())) => AuedStatus::Ok,
        Ok(Err(e)) => {
            set_error(e.to_string());
            status_of(&e)
        }
        Err(_) => AuedStatus::Other,
    }
}

/// How the aued asked to close unsaved folder `n` is doing: 0 running,
/// 1 closed, 2 refused (it has changes it can't keep), -1 unknown.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_quit_state(
    settings: *const u8,
    settings_len: usize,
    n: u64,
) -> i32 {
    let Some(base) = settings_base(settings, settings_len) else {
        return -1;
    };
    match catch_unwind(|| Unsaved::quit_state(&base, n)) {
        Ok(Ok(QuitState::Running)) => 0,
        Ok(Ok(QuitState::Closed)) => 1,
        Ok(Ok(QuitState::Refused)) => 2,
        _ => -1,
    }
}

/// Whether another aued asked this one to close.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_quit_requested(h: *mut UnsavedStore) -> bool {
    with_unsaved(h, false, |h| h.store.quit_requested())
}

/// Answers a request to close: `closing`, the changes kept and the store
/// about to be freed; else refused.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_answer_quit(
    h: *mut UnsavedStore,
    closing: bool,
) -> AuedStatus {
    if h.is_null() {
        return invalid("no unsaved store");
    }
    with_unsaved(h, AuedStatus::Other, |h| {
        match h.store.answer_quit(closing) {
            Ok(()) => AuedStatus::Ok,
            Err(e) => {
                set_error(e.to_string());
                status_of(&e)
            }
        }
    })
}

/// Takes into the store the tabs other auds left in their folders when
/// they closed on request, for [`aued_unsaved_restore`]. Returns how many
/// folders, or -1 on failure.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_adopt(h: *mut UnsavedStore) -> i32 {
    with_unsaved(h, -1, |h| match h.store.adopt_free(&mut h.session) {
        Ok(n) => i32::try_from(n).unwrap_or(i32::MAX),
        Err(e) => {
            set_error(e.to_string());
            -1
        }
    })
}

/// The addresses of the last session's documents (see
/// `aued_tab_open_document`) whose bytes [`aued_unsaved_restore`] needs,
/// separated by NUL bytes; empty if none. Hand each one read with
/// [`aued_unsaved_add_document`]; one not handed counts as not found.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_documents(h: *mut UnsavedStore) -> AuedStr {
    let list = with_unsaved(h, Vec::new(), |h| h.session.document_addresses());
    out_str(list.join("\0"))
}

/// Gives the bytes of the document at `address`, read for
/// [`aued_unsaved_restore`].
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_add_document(
    h: *mut UnsavedStore,
    address: *const u8,
    address_len: usize,
    bytes: *const u8,
    bytes_len: usize,
) -> AuedStatus {
    if h.is_null() {
        return invalid("no unsaved store");
    }
    let Some(address) = in_str(address, address_len).filter(|a| !a.is_empty()) else {
        return invalid("the address is empty or not UTF-8");
    };
    let bytes = in_bytes(bytes, bytes_len);
    with_unsaved(h, AuedStatus::Other, |h| {
        h.store.add_document(address, bytes);
        AuedStatus::Ok
    })
}

/// Reopens the last session's tabs in `ws` (once: later calls restore
/// nothing); without `all`, only those with unsaved changes and named
/// untitled ones. `out_count` gets how many tabs, and `out_report` what
/// to tell, one line each, a kind and a tab between it and the file or
/// name: `not_found`, `changed`, `password`, `lost` or `failed`.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_restore(
    h: *mut UnsavedStore,
    ws: *mut Workspace,
    all: bool,
    out_count: *mut usize,
    out_report: *mut AuedStr,
) -> bool {
    write(out_count, 0);
    write(out_report, out_str(String::new()));
    let Some(ws) = ws.as_mut() else {
        return false;
    };
    with_unsaved(h, false, |h| {
        let session = std::mem::take(&mut h.session);
        let report = h.store.restore(ws, &session, all);
        let mut lines = String::new();
        let paths = |kind: &str, list: &[PathBuf], lines: &mut String| {
            for path in list {
                lines.push_str(&format!("{kind}\t{}\n", path.display()));
            }
        };
        paths("not_found", &report.not_found, &mut lines);
        paths("changed", &report.changed_on_disk, &mut lines);
        paths("password", &report.needs_password, &mut lines);
        for label in &report.lost {
            lines.push_str(&format!("lost\t{label}\n"));
        }
        paths("failed", &report.failed, &mut lines);
        write(out_count, report.tabs);
        write(out_report, out_str(lines));
        true
    })
}

/// Writes what changed in `ws`'s tabs since the last time (see
/// `Unsaved::keep`); `encrypt_all` copies plain tabs encrypted to the key
/// too. Cheap when nothing changed.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_keep(
    h: *mut UnsavedStore,
    ws: *mut Workspace,
    encrypt_all: bool,
) -> AuedStatus {
    let Some(ws) = ws.as_mut() else {
        return invalid("no workspace");
    };
    if h.is_null() {
        return invalid("no unsaved store");
    }
    with_unsaved(h, AuedStatus::Other, |h| {
        match h.store.keep(ws, encrypt_all) {
            Ok(()) => AuedStatus::Ok,
            Err(e) => status_of(&e),
        }
    })
}

/// Whether every tab of `ws` has its changes kept (or none), so quitting
/// loses nothing.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_all_kept(h: *mut UnsavedStore, ws: *mut Workspace) -> bool {
    let Some(ws) = ws.as_ref() else {
        return false;
    };
    with_unsaved(h, false, |h| h.store.all_kept(ws))
}

/// Whether the tab at `index` has its changes kept (or none).
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_is_kept(
    h: *mut UnsavedStore,
    ws: *mut Workspace,
    index: usize,
) -> bool {
    let Some(ws) = ws.as_ref() else {
        return false;
    };
    with_unsaved(h, false, |h| h.store.is_kept(ws, index))
}

/// Deletes everything kept, for when keeping is turned off.
#[no_mangle]
pub unsafe extern "C" fn aued_unsaved_clear(h: *mut UnsavedStore) -> AuedStatus {
    if h.is_null() {
        return invalid("no unsaved store");
    }
    with_unsaved(h, AuedStatus::Other, |h| match h.store.clear() {
        Ok(()) => AuedStatus::Ok,
        Err(e) => status_of(&e),
    })
}

/// Opens a file browser; `mode` is 0 for Open, 1 for Save. It starts in
/// `dir`, or, if that is empty or can't be read, the current folder, then
/// the home folder. The handle goes to `out` (null on failure) and is freed
/// with [`aued_browser_free`]. Returns kind 3 if no folder could be opened.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_new(
    mode: i32,
    dir: *const u8,
    dir_len: usize,
    out: *mut *mut Browser,
) -> AuedBrowserAction {
    write(out, ptr::null_mut());
    let mode = if mode == 1 {
        browser::Mode::Save
    } else {
        browser::Mode::Open
    };
    let dir = in_str(dir, dir_len).unwrap_or("").to_string();
    let result = catch_unwind(|| {
        let mut tries: Vec<PathBuf> = Vec::new();
        if !dir.is_empty() {
            tries.push(PathBuf::from(&dir));
        }
        tries.push(PathBuf::from("."));
        tries.extend(files::home_dir());
        let mut last = None;
        for start in tries {
            match Browser::new(mode, &start) {
                Ok(b) => return Ok(b),
                Err(e) => last = Some(e),
            }
        }
        Err(last.expect("at least one folder was tried"))
    });
    match result {
        Ok(Ok(b)) => {
            write(out, Box::into_raw(Box::new(b)));
            no_action()
        }
        Ok(Err(e)) => browser_action(browser::Action::Error(e)),
        Err(_) => browser_action(browser::Action::Error(BrowserError::FolderOpenFailed {
            dir: PathBuf::from(dir),
            error: String::new(),
        })),
    }
}

#[no_mangle]
pub unsafe extern "C" fn aued_browser_free(b: *mut Browser) {
    if !b.is_null() {
        drop(Box::from_raw(b));
    }
}

/// The folder shown.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_dir(b: *mut Browser) -> AuedStr {
    with_browser(b, out_str(String::new()), |b| {
        out_str(b.dir().display().to_string())
    })
}

/// The typed text (filter, name or path).
#[no_mangle]
pub unsafe extern "C" fn aued_browser_filter(b: *mut Browser) -> AuedStr {
    with_browser(b, out_str(String::new()), |b| {
        out_str(b.filter().to_string())
    })
}

/// The rows, in order, as one string: each row is a kind character and
/// its text, and rows are separated by NUL (names and paths can't contain
/// it). Kinds: `u` the folder above (no text), `d` a folder, `f` a file,
/// `n` a new file to create (Open), `s` save here under the typed name
/// (Save), `g` a typed path to a folder, `p` a typed path to a file.
/// Empty when there are no rows. One call per change: building the rows
/// filters every name in the folder.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_rows(b: *mut Browser) -> AuedStr {
    with_browser(b, out_str(String::new()), |b| {
        let rows: Vec<String> = b
            .rows()
            .into_iter()
            .map(|row| match row {
                Row::Parent => "u".to_string(),
                Row::Entry(e) if e.is_dir => format!("d{}", e.name),
                Row::Entry(e) => format!("f{}", e.name),
                Row::NewFile(name) => format!("n{name}"),
                Row::SaveHere(name) => format!("s{name}"),
                Row::TypedPath(path) if path.is_dir() => format!("g{}", path.display()),
                Row::TypedPath(path) => format!("p{}", path.display()),
            })
            .collect();
        out_str(rows.join("\0"))
    })
}

#[no_mangle]
pub unsafe extern "C" fn aued_browser_selected(b: *mut Browser) -> usize {
    with_browser(b, 0, |b| b.selected())
}

/// Selects row `index`, kept within the rows.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_select(b: *mut Browser, index: usize) {
    with_browser(b, (), |b| b.select(index))
}

/// Moves the selection by `delta` rows, stopping at the ends.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_move(b: *mut Browser, delta: isize) {
    with_browser(b, (), |b| b.move_selection(delta))
}

/// Replaces the typed text (from a text field). False if not UTF-8.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_set_filter(
    b: *mut Browser,
    text: *const u8,
    len: usize,
) -> bool {
    let Some(text) = in_str(text, len) else {
        return false;
    };
    with_browser(b, false, |b| {
        b.set_filter(text);
        true
    })
}

/// Backspace: deletes the last typed character, or goes up a folder.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_backspace(b: *mut Browser) -> AuedBrowserAction {
    with_browser(b, no_action(), |b| browser_action(b.backspace()))
}

/// Goes to the folder above.
#[no_mangle]
pub unsafe extern "C" fn aued_browser_go_up(b: *mut Browser) -> AuedBrowserAction {
    with_browser(b, no_action(), |b| browser_action(b.go_up()))
}

/// Acts on the selected row (Enter, or a second click).
#[no_mangle]
pub unsafe extern "C" fn aued_browser_activate(b: *mut Browser) -> AuedBrowserAction {
    with_browser(b, no_action(), |b| browser_action(b.activate()))
}

/// What is at `path`: 0 nothing, 1 a file, 2 a folder. For "Save as": a
/// folder can't be saved over, and a file needs the user's consent.
#[no_mangle]
pub unsafe extern "C" fn aued_path_kind(path: *const u8, len: usize) -> i32 {
    let Some(path) = in_str(path, len) else {
        return 0;
    };
    catch_unwind(|| match files::path_kind(Path::new(path)) {
        PathKind::Missing => 0,
        PathKind::File => 1,
        PathKind::Folder => 2,
    })
    .unwrap_or(0)
}

/// How strong a new password is, as a guide: 0 strong, 1 fair; weak, by
/// its main reason: 2 too short, 3 too common, 4 too predictable
/// (repeats, sequences), 5 too few kinds of characters. Bad input
/// (not UTF-8): -1.
#[no_mangle]
pub unsafe extern "C" fn aued_password_strength(password: *const u8, len: usize) -> i32 {
    let Some(password) = in_str(password, len) else {
        return -1;
    };
    catch_unwind(|| {
        let rating = strength::rate(password);
        match (rating.strength, rating.weakness) {
            (Strength::Strong, _) => 0,
            (Strength::Fair, _) => 1,
            (Strength::Weak, Some(Weakness::Short) | None) => 2,
            (Strength::Weak, Some(Weakness::Common)) => 3,
            (Strength::Weak, Some(Weakness::Predictable)) => 4,
            (Strength::Weak, Some(Weakness::Simple)) => 5,
        }
    })
    .unwrap_or(-1)
}

/// Whether `text` contains `filter`, ignoring case and accents (as the
/// file browser filters): for the list of open tabs. Bad input: false.
#[no_mangle]
pub unsafe extern "C" fn aued_matches_filter(
    text: *const u8,
    text_len: usize,
    filter: *const u8,
    filter_len: usize,
) -> bool {
    let (Some(text), Some(filter)) = (in_str(text, text_len), in_str(filter, filter_len)) else {
        return false;
    };
    catch_unwind(|| files::matches_filter(text, filter)).unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn a_column_selection_types_on_every_line() {
        let ws = aued_workspace_new();
        let text = "abc\nabc";
        unsafe {
            aued_doc_insert(ws, text.as_ptr(), text.len());
            aued_doc_set_cursor(ws, 1);
            assert!(!aued_doc_block_bounds(
                ws,
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut(),
                ptr::null_mut()
            ));
            assert!(aued_doc_block_move(ws, 1));
            assert!(!aued_doc_block_move(ws, 9), "no such direction");
            let (mut top, mut bottom, mut left, mut right) = (9, 9, 9, 9);
            assert!(aued_doc_block_bounds(
                ws,
                &mut top,
                &mut bottom,
                &mut left,
                &mut right
            ));
            assert_eq!((top, bottom, left, right), (0, 1, 1, 1));
            let dash = "-";
            assert!(aued_doc_block_insert(ws, dash.as_ptr(), dash.len()));
            let (mut start, mut end) = (0, 0);
            assert!(aued_doc_block_range(ws, 1, &mut start, &mut end));
            assert_eq!((start, end), (7, 7), "after a-b on line 2");

            aued_doc_block_set_head(ws, 1, 0);
            let mut out = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            assert!(aued_doc_block_cut(ws, &mut out));
            assert_eq!(take(out), "a-\na-");
            let (mut line, mut col) = (9, 9);
            aued_doc_screen_line_col(ws, 3, &mut line, &mut col);
            assert_eq!((line, col), (1, 0));
            aued_doc_block_clear(ws);
            assert!(!aued_doc_block_backspace(ws));
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn matches_filter_ignores_case_and_accents() {
        let (text, filter) = ("Canción.txt", "CANCION");
        unsafe {
            assert!(aued_matches_filter(
                text.as_ptr(),
                text.len(),
                filter.as_ptr(),
                filter.len()
            ));
            assert!(!aued_matches_filter(
                filter.as_ptr(),
                filter.len(),
                text.as_ptr(),
                text.len()
            ));
        }
    }

    /// Takes an [`AuedStr`] back as a Rust string, freeing it.
    unsafe fn take(s: AuedStr) -> String {
        let text = if s.ptr.is_null() {
            String::new()
        } else {
            String::from_utf8(std::slice::from_raw_parts(s.ptr, s.len).to_vec()).unwrap()
        };
        aued_str_free(s);
        text
    }

    /// Takes an [`AuedStr`] back as bytes, freeing it.
    unsafe fn take_bytes(s: AuedStr) -> Vec<u8> {
        let bytes = if s.ptr.is_null() {
            Vec::new()
        } else {
            std::slice::from_raw_parts(s.ptr, s.len).to_vec()
        };
        aued_str_free(s);
        bytes
    }

    unsafe fn insert(ws: *mut Workspace, text: &str) -> bool {
        aued_doc_insert(ws, text.as_ptr(), text.len())
    }

    unsafe fn open(ws: *mut Workspace, path: &Path) -> (AuedStatus, usize) {
        let path = path.to_str().unwrap();
        let mut index = usize::MAX;
        let status = aued_tab_open(ws, path.as_ptr(), path.len(), &mut index);
        (status, index)
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aued_ffi_test_{}_{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn editing_reading_and_undo() {
        unsafe {
            let ws = aued_workspace_new();
            assert!(insert(ws, "hola mundo\n你好 🙂"));
            assert_eq!(aued_doc_line_count(ws), 2);
            assert_eq!(take(aued_doc_line_text(ws, 1)), "你好 🙂");
            assert_eq!(aued_doc_line_start(ws, 1), 11);
            assert_eq!(aued_doc_len_chars(ws), 15, "chars, not bytes");
            assert_eq!(take(aued_doc_text(ws)), "hola mundo\n你好 🙂");

            let (mut line, mut col) = (9, 9);
            aued_doc_cursor_line_col(ws, &mut line, &mut col);
            assert_eq!((line, col), (1, 4));

            aued_doc_delete_backward(ws, 1);
            assert_eq!(take(aued_doc_line_text(ws, 1)), "你好 ");
            assert!(aued_doc_undo(ws));
            assert_eq!(take(aued_doc_line_text(ws, 1)), "你好 🙂");
            assert!(aued_doc_redo(ws));
            assert!(aued_doc_is_dirty(ws));
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn out_of_range_and_bad_input_do_nothing() {
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "abc");
            assert_eq!(take(aued_doc_line_text(ws, 99)), "");
            assert_eq!(aued_doc_line_start(ws, 99), 3);
            aued_doc_set_cursor(ws, 99);
            assert_eq!(aued_doc_cursor(ws), 3);
            assert!(!aued_doc_move(ws, 99));

            let bad = [0x66, 0xff];
            assert!(!aued_doc_insert(ws, bad.as_ptr(), bad.len()));
            assert!(!aued_doc_insert(ws, ptr::null(), 3));
            assert!(aued_doc_insert(ws, ptr::null(), 0), "null + 0 is empty");
            assert_eq!(take(aued_doc_text(ws)), "abc");
            assert!(!aued_doc_replace_range(ws, 2, 1, ptr::null(), 0));
            assert!(!aued_doc_replace_range(ws, 0, 9, ptr::null(), 0));
            aued_workspace_free(ws);

            // A null handle: defaults, no crash.
            let null = ptr::null_mut();
            assert_eq!(aued_tab_count(null), 0);
            assert!(!insert(null, "x"));
            assert_eq!(aued_doc_mark(null), -1);
            assert_eq!(aued_doc_save(null), AuedStatus::InvalidArgument);
            aued_workspace_free(null);
            aued_str_free(AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            });
        }
    }

    #[test]
    fn every_motion_maps_to_its_number() {
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "uno dos\ntres");
            let cases = [
                (AuedMotion::DocumentStart, 0),
                (AuedMotion::Right, 1),
                (AuedMotion::Left, 0),
                (AuedMotion::WordRight, 4),
                (AuedMotion::WordLeft, 0),
                (AuedMotion::LineEnd, 7),
                (AuedMotion::LineMiddle, 3),
                (AuedMotion::LineStart, 0),
                (AuedMotion::Down, 8),
                (AuedMotion::Up, 0),
                (AuedMotion::DocumentEnd, 12),
            ];
            for (motion, expected) in cases {
                assert!(aued_doc_move(ws, motion as i32));
                assert_eq!(aued_doc_cursor(ws), expected, "{motion:?}");
            }
            aued_doc_goto_line(ws, 1);
            assert_eq!(aued_doc_cursor(ws), 8);
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn duplicate_and_delete_lines() {
        unsafe {
            let ws = aued_workspace_new();
            assert!(!aued_doc_delete_lines(ws), "an empty document");
            insert(ws, "uno\ndos");
            aued_doc_set_cursor(ws, 1);
            aued_doc_duplicate_lines(ws);
            assert_eq!(take(aued_doc_text(ws)), "uno\nuno\ndos");
            assert_eq!(aued_doc_cursor(ws), 5, "on the copy");
            assert!(aued_doc_delete_lines(ws));
            assert_eq!(take(aued_doc_text(ws)), "uno\ndos");
            assert!(aued_doc_undo(ws));
            assert_eq!(take(aued_doc_text(ws)), "uno\nuno\ndos");
            aued_doc_duplicate_lines(ptr::null_mut());
            assert!(!aued_doc_delete_lines(ptr::null_mut()));
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn images_are_saved_beside_the_file_and_found_from_their_line() {
        let dir = temp_dir("images");
        let doc = dir.join("notes.txt");
        fs::write(&doc, "").unwrap();
        let doc = doc.display().to_string();
        let name = "shot.png";
        unsafe {
            let ws = aued_workspace_new();
            assert_eq!(aued_tab_images_refused(ws, 0), AuedStatus::NotAFile);
            let png = b"png";
            assert_eq!(
                aued_doc_add_image(ws, png.as_ptr(), 3, name.as_ptr(), name.len()),
                AuedStatus::NotAFile
            );
            let mut index = 0;
            assert_eq!(
                aued_tab_open(ws, doc.as_ptr(), doc.len(), &mut index),
                AuedStatus::Ok
            );
            assert_eq!(aued_tab_images_refused(ws, index), AuedStatus::Ok);
            assert_eq!(
                aued_doc_add_image(ws, png.as_ptr(), 3, name.as_ptr(), name.len()),
                AuedStatus::Ok
            );
            let line = "![](notes.images/shot.png)";
            assert_eq!(aued_doc_line_count(ws), 2);
            let found = take(aued_tab_image_path(ws, index, line.as_ptr(), line.len()));
            assert_eq!(
                found,
                dir.join("notes.images/shot.png").display().to_string()
            );
            assert_eq!(fs::read(&found).unwrap(), png);
            let plain = "notes";
            assert_eq!(
                take(aued_tab_image_path(ws, index, plain.as_ptr(), plain.len())),
                ""
            );
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_encrypted_tab_s_image_is_read_on_another_thread() {
        let dir = temp_dir("images-age");
        let settings = dir.join("settings").display().to_string();
        let doc = dir.join("notes.age").display().to_string();
        let name = "shot.png";
        let png = b"png bytes";
        unsafe {
            let ws = aued_workspace_new();
            assert!(aued_workspace_use_key(
                ws,
                settings.as_ptr(),
                settings.len()
            ));
            let blank = "![](notes.images/shot.png.age)";
            assert!(aued_tab_image_reader(ws, 0, blank.as_ptr(), blank.len()).is_null());
            let mut made = false;
            assert_eq!(
                aued_doc_save_as_with_key(ws, doc.as_ptr(), doc.len(), &mut made),
                AuedStatus::Ok
            );
            assert_eq!(aued_tab_images_refused(ws, 0), AuedStatus::Ok);
            assert_eq!(
                aued_doc_add_image(ws, png.as_ptr(), png.len(), name.as_ptr(), name.len()),
                AuedStatus::Ok
            );
            assert_eq!(take(aued_doc_text(ws)), format!("{blank}\n"));
            let saved = fs::read(dir.join("notes.images/shot.png.age")).unwrap();
            assert!(crypt::is_age(&saved));
            let reader = aued_tab_image_reader(ws, 0, blank.as_ptr(), blank.len());
            assert!(!reader.is_null());
            let text = "notes";
            assert!(aued_tab_image_reader(ws, 0, text.as_ptr(), text.len()).is_null());
            // The workspace may go first: the reader holds what it needs.
            aued_workspace_free(ws);
            let address = reader as usize;
            let read = std::thread::spawn(move || {
                let mut out = out_str(String::new());
                let status = aued_image_reader_read(address as *const ImageReader, &mut out);
                (status, take_bytes(out))
            });
            assert_eq!(read.join().unwrap(), (AuedStatus::Ok, png.to_vec()));
            aued_image_reader_free(reader);
            aued_image_reader_free(ptr::null_mut());
            let mut out = out_str(String::new());
            assert_eq!(
                aued_image_reader_read(ptr::null(), &mut out),
                AuedStatus::InvalidArgument
            );
            aued_str_free(out);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn finding_in_all_tabs_lists_each_match_with_its_line() {
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "uno\n  dos uno");
            (*ws).new_tab();
            insert(ws, "Uno");
            let mut texts = out_str(String::new());
            let mut more = true;
            let q = "uno";
            let found = aued_find_in_tabs(ws, q.as_ptr(), q.len(), &mut texts, &mut more);
            assert_eq!(found.count, 9);
            let flat = std::slice::from_raw_parts(found.ptr, found.count * 2);
            assert_eq!(
                flat,
                [0, 0, 0, 3, 0, 3, 0, 1, 10, 13, 4, 7, 1, 0, 0, 3, 0, 3]
            );
            assert_eq!(take(texts), "uno\ndos uno\nUno");
            assert!(!more);
            aued_ranges_free(found);
            let none = aued_find_in_tabs(ws, q.as_ptr(), 0, ptr::null_mut(), ptr::null_mut());
            assert_eq!(none.count, 0);
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn a_tab_exports_as_a_page_rendered_on_another_thread() {
        let title = "notes & co";
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "a < b");
            assert!(aued_tab_html_export(ws, 7, title.as_ptr(), title.len()).is_null());
            let export = aued_tab_html_export(ws, 0, title.as_ptr(), title.len());
            assert!(!export.is_null());
            aued_workspace_free(ws);
            let address = export as usize;
            let page = std::thread::spawn(move || {
                take(aued_html_export_render(address as *const HtmlExport))
            })
            .join()
            .unwrap();
            assert!(page.contains("<title>notes &amp; co</title>"));
            assert!(page.contains("<pre>a &lt; b\n</pre>"));
            aued_html_export_free(export);
            aued_html_export_free(ptr::null_mut());
            assert_eq!(take(aued_html_export_render(ptr::null())), "");
        }
    }

    #[test]
    fn a_windows_1252_file_saves_in_it_until_it_can_t() {
        let dir = temp_dir("encoding");
        let file = dir.join("log.txt");
        fs::write(&file, b"\xa6 \x95 MobaXterm").unwrap();
        let path = file.display().to_string();
        unsafe {
            let ws = aued_workspace_new();
            let mut index = 0;
            assert_eq!(
                aued_tab_open(ws, path.as_ptr(), path.len(), &mut index),
                AuedStatus::Ok
            );
            assert_eq!(
                aued_tab_encoding(ws, index),
                AuedEncoding::Windows1252 as i32
            );
            assert_eq!(take(aued_doc_text(ws)), "¦ • MobaXterm");
            aued_doc_move(ws, AuedMotion::DocumentEnd as i32);
            insert(ws, " 中");
            assert_eq!(aued_doc_save(ws), AuedStatus::Unencodable);
            assert_eq!(take(aued_last_error()), "中");
            assert_eq!(fs::read(&file).unwrap(), b"\xa6 \x95 MobaXterm");
            aued_doc_use_utf8(ws);
            assert_eq!(aued_tab_encoding(ws, index), AuedEncoding::Utf8 as i32);
            assert_eq!(aued_doc_save(ws), AuedStatus::Ok);
            assert_eq!(fs::read_to_string(&file).unwrap(), "¦ • MobaXterm 中");
            assert_eq!(aued_tab_encoding(ws, 9), AuedEncoding::Utf8 as i32);
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn select_all_cut_and_what_can_be_undone() {
        unsafe {
            let ws = aued_workspace_new();
            assert!(!aued_doc_can_undo(ws) && !aued_doc_can_redo(ws));
            insert(ws, "uno dos");
            assert!(aued_doc_can_undo(ws));
            let mut out = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            assert!(!aued_doc_cut(ws, &mut out), "nothing selected");
            aued_doc_select_all(ws);
            assert_eq!((aued_doc_mark(ws), aued_doc_cursor(ws)), (0, 7));
            assert!(aued_doc_cut(ws, &mut out));
            assert_eq!(take(out), "uno dos");
            assert_eq!(aued_doc_mark(ws), -1);
            assert!(aued_doc_undo(ws));
            assert!(aued_doc_can_redo(ws));

            aued_doc_set_cursor(ws, 5);
            assert!(aued_doc_select_word(ws));
            assert_eq!((aued_doc_mark(ws), aued_doc_cursor(ws)), (4, 7));
            assert!(aued_doc_select_line(ws));
            assert_eq!((aued_doc_mark(ws), aued_doc_cursor(ws)), (0, 7));
            let two = "2";
            assert!(aued_doc_replace_selection(ws, two.as_ptr(), two.len()));
            assert_eq!(aued_doc_cursor(ws), 1);
            assert!(!aued_doc_replace_selection(ws, ptr::null(), 0), "none");
            aued_doc_select_all(ws);
            assert!(aued_doc_replace_selection(ws, ptr::null(), 0));
            assert_eq!(aued_doc_len_chars(ws), 0);
            assert!(aued_doc_undo(ws));
            aued_doc_clear_mark(ws);
            aued_doc_set_cursor(ws, 0);
            aued_doc_delete_forward(ws, 3);
            assert!(!aued_doc_select_word(ws), "on a space");
            insert(ws, "uno dos");
            aued_doc_set_cursor(ws, 3);
            assert!(aued_doc_select_to_start(ws));
            assert_eq!((aued_doc_mark(ws), aued_doc_cursor(ws)), (0, 3));
            assert!(aued_doc_select_to_end(ws));
            assert_eq!((aued_doc_mark(ws), aued_doc_cursor(ws)), (7, 3));
            aued_doc_set_cursor(ws, 7);
            aued_doc_clear_mark(ws);
            assert!(!aued_doc_select_to_end(ws), "at the end");
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn mark_selection_and_copy() {
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "uno dos\ntres");
            assert_eq!(aued_doc_mark(ws), -1);
            let mut out = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            assert!(!aued_doc_selected_text(ws, &mut out));

            aued_doc_set_mark(ws, 4);
            aued_doc_set_cursor(ws, 7);
            assert_eq!(aued_doc_mark(ws), 4);
            assert!(aued_doc_selected_text(ws, &mut out));
            assert_eq!(take(out), "dos");

            let mut out = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            assert!(aued_doc_copy_line(ws, 1, &mut out));
            assert_eq!(take(out), "tres", "the line without its break");
            assert!(!aued_doc_copy_line(ws, -1, ptr::null_mut()));
            assert!(
                aued_doc_copy_word(ws, ptr::null_mut()),
                "null out: just asks"
            );

            let (mut start, mut end) = (0, 0);
            assert!(aued_doc_word_range_at(ws, 9, &mut start, &mut end));
            assert_eq!((start, end), (8, 12));
            assert!(aued_doc_word_range_at(ws, 3, &mut start, &mut end));
            assert_eq!((start, end), (0, 3), "just after a word counts as on it");

            aued_doc_toggle_mark(ws);
            assert_eq!(aued_doc_mark(ws), -1);
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn find_and_replace() {
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "Café cafe CAFÉ");
            let q = "cafe";
            let r = aued_doc_find_all(ws, q.as_ptr(), q.len());
            assert_eq!(r.count, 3);
            let flat = std::slice::from_raw_parts(r.ptr, r.count * 2).to_vec();
            assert_eq!(flat, vec![0, 4, 5, 9, 10, 14]);
            aued_ranges_free(r);

            let empty = aued_doc_find_all(ws, ptr::null(), 0);
            assert!(empty.ptr.is_null() && empty.count == 0);
            aued_ranges_free(empty);

            let t = "té";
            assert!(aued_doc_replace_range(ws, 0, 4, t.as_ptr(), t.len()));
            assert_eq!(take(aued_doc_text(ws)), "té cafe CAFÉ");
            let x = "x";
            assert_eq!(
                aued_doc_replace_all(ws, q.as_ptr(), q.len(), x.as_ptr(), x.len()),
                2
            );
            assert_eq!(take(aued_doc_text(ws)), "té x x");
            assert!(aued_doc_undo(ws));
            assert_eq!(
                take(aued_doc_text(ws)),
                "té cafe CAFÉ",
                "replace all is one step"
            );
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn tabs_are_renamed() {
        let dir = temp_dir("rename");
        let a = dir.join("a.txt");
        fs::write(&a, "AAA").unwrap();
        fs::write(dir.join("taken.txt"), "T").unwrap();
        let rename = |ws, index, name: &str| unsafe {
            aued_tab_rename(ws, index, name.as_ptr(), name.len())
        };
        unsafe {
            let ws = aued_workspace_new();
            assert_eq!(take(aued_tab_name(ws, 0)), "");
            assert_eq!(rename(ws, 0, "notas.txt"), AuedStatus::Ok);
            assert_eq!(take(aued_tab_name(ws, 0)), "notas.txt");
            assert_eq!(rename(ws, 0, "a/b"), AuedStatus::InvalidArgument);

            assert_eq!(open(ws, &a), (AuedStatus::Ok, 1));
            assert_eq!(rename(ws, 1, "taken.txt"), AuedStatus::AlreadyExists);
            assert_eq!(rename(ws, 1, "b.txt"), AuedStatus::Ok);
            assert_eq!(
                take(aued_tab_path(ws, 1)),
                dir.join("b.txt").display().to_string()
            );
            assert!(!a.exists());
            aued_workspace_free(ws);
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn two_views_of_one_tab_and_of_two() {
        unsafe {
            let ws = aued_workspace_new();
            let text = "uno\ndos\ntres";
            aued_doc_insert(ws, text.as_ptr(), text.len());
            aued_doc_set_cursor(ws, 4); // "dos"
            assert_eq!(aued_view_count(ws), 1);
            assert!(aued_view_split(ws));
            assert!(!aued_view_split(ws));
            assert_eq!((aued_view_count(ws), aued_view_focused(ws)), (2, 1));
            assert_eq!((aued_view_tab(ws, 0), aued_view_tab(ws, 1)), (0, 0));
            assert_eq!(aued_view_tab(ws, 2), -1);

            // Typing at the start keeps the other view on "dos".
            aued_doc_set_cursor(ws, 0);
            aued_doc_insert(ws, "> ".as_ptr(), 2);
            let (mut cursor, mut mark) = (0usize, 0i64);
            assert!(aued_view_caret(ws, 0, &mut cursor, &mut mark));
            assert_eq!((cursor, mark), (6, -1));
            assert!(!aued_view_caret(ws, 2, &mut cursor, &mut mark));
            assert!(aued_view_focus(ws, 0));
            assert_eq!(aued_doc_cursor(ws), 6);

            // A second tab in the other view; read it from here.
            let index = aued_tab_new(ws); // in view 0
            aued_doc_insert(ws, "x\nyz".as_ptr(), 4);
            assert!(aued_view_show_in_other(ws, 0));
            assert_eq!(aued_view_focused(ws), 1);
            assert_eq!(aued_view_tab(ws, 0), index as i64);
            assert_eq!(aued_tab_line_count(ws, index), 2);
            assert_eq!(take(aued_tab_line_text(ws, index, 1)), "yz");
            assert_eq!(take(aued_tab_line_text(ws, index, 5)), "");
            assert_eq!(aued_tab_line_start(ws, index, 1), 2);
            assert_eq!(aued_tab_len_chars(ws, index), 4);
            assert_eq!(aued_tab_line_of(ws, index, 3), 1);

            // The other view's column selection, for drawing it.
            aued_view_focus(ws, 0);
            aued_doc_block_start_at(ws, 0, 0);
            aued_doc_block_set_head(ws, 1, 1);
            aued_view_focus(ws, 1);
            let (mut start, mut end) = (0usize, 0usize);
            assert!(aued_view_block_range(ws, 0, 1, &mut start, &mut end));
            assert_eq!((start, end), (2, 3));
            assert!(!aued_view_block_range(ws, 1, 0, &mut start, &mut end));

            aued_view_unsplit(ws);
            assert_eq!((aued_view_count(ws), aued_view_focused(ws)), (1, 0));
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn groups_split_clone_move_and_close() {
        unsafe {
            let ws = aued_workspace_new();
            assert_eq!((aued_group_max_columns(), aued_group_max_rows()), (5, 3));
            aued_doc_insert(ws, "a".as_ptr(), 1); // tab 0
            assert!(aued_group_split(ws, false)); // group 1, right
            assert!(aued_group_split(ws, true)); // group 2, below it
            assert_eq!(aued_group_columns(ws), 2);
            assert_eq!(
                (aued_group_column_rows(ws, 0), aued_group_column_rows(ws, 1)),
                (1, 2)
            );
            assert_eq!(aued_group_column_rows(ws, 2), 0);
            let (mut column, mut row) = (0usize, 0usize);
            assert!(aued_group_place(ws, 2, &mut column, &mut row));
            assert_eq!((column, row), (1, 1));
            assert!(!aued_group_place(ws, 3, &mut column, &mut row));
            assert_eq!((aued_group_id(ws, 2), aued_group_id(ws, 3)), (2, -1));
            assert_eq!(aued_group_holders(ws, 0), 3);

            // A tab of its own in group 2, cloned to group 0, then moved
            // out of group 2 into group 1.
            let b = aued_tab_new(ws);
            assert_eq!(
                (aued_group_tab_count(ws, 2), aued_group_tab_at(ws, 2, 1)),
                (2, b as i64)
            );
            assert_eq!(aued_group_tab_at(ws, 2, 2), -1);
            assert_eq!(aued_group_tab_count(ws, 0), 1);
            assert!(aued_group_clone(ws, b, 0));
            assert_eq!(aued_view_focused(ws), 0);
            assert_eq!(aued_group_holders(ws, b), 2);
            assert!(aued_group_move(ws, 2, b, 1));
            assert_eq!(aued_group_tab_count(ws, 2), 1);
            assert!(!aued_group_move(ws, 2, b, 1), "group 2 hasn't it");

            // Closing: a clone only leaves; the last copy closes.
            assert!(!aued_group_close(ws, 0, b));
            assert_eq!(aued_tab_count(ws), 2);
            assert!(aued_group_close(ws, 1, b));
            assert_eq!(aued_tab_count(ws), 1);

            // Group 2's only tab moved below it: group 2 goes.
            assert!(aued_group_move_new(ws, 2, 0, true));
            assert_eq!(aued_view_count(ws), 3);
            assert!(aued_group_clone_new(ws, 0, false));
            assert_eq!(aued_view_count(ws), 4);
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn tabs_open_switch_move_and_close() {
        let dir = temp_dir("tabs");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        fs::write(&a, "AAA").unwrap();
        fs::write(&b, "BBB").unwrap();
        unsafe {
            let ws = aued_workspace_new();
            assert_eq!(aued_tab_count(ws), 1);
            // Text in the first tab, so opening adds tabs after it.
            insert(ws, "x");
            assert_eq!(open(ws, &a), (AuedStatus::Ok, 1));
            assert_eq!(open(ws, &b), (AuedStatus::Ok, 2));
            assert_eq!(
                open(ws, &dir.join(".").join("a.txt")),
                (AuedStatus::Ok, 1),
                "already open"
            );
            assert_eq!(aued_tab_count(ws), 3);
            assert_eq!(aued_tab_active(ws), 1);
            assert_eq!(take(aued_doc_text(ws)), "AAA");
            assert_eq!(take(aued_tab_path(ws, 2)), b.display().to_string());
            assert_eq!(take(aued_tab_path(ws, 0)), "", "untitled");
            assert_eq!(take(aued_tab_path(ws, 9)), "");

            // Each tab keeps its own cursor and edits.
            aued_doc_move(ws, AuedMotion::DocumentEnd as i32);
            insert(ws, "!");
            assert!(aued_tab_switch(ws, 2));
            assert_eq!(aued_doc_cursor(ws), 0);
            assert!(!aued_tab_is_dirty(ws, 2) && aued_tab_is_dirty(ws, 1));
            // Undo and redo, read from any tab.
            assert!(aued_tab_can_undo(ws, 1) && !aued_tab_can_undo(ws, 2));
            assert!(!aued_tab_can_redo(ws, 1) && !aued_tab_can_redo(ws, 9));
            assert!(aued_tab_switch(ws, 1));
            assert!(aued_doc_undo(ws));
            assert!(aued_tab_switch(ws, 2));
            assert!(aued_tab_can_redo(ws, 1));
            assert!(aued_tab_switch(ws, 1));
            assert!(aued_doc_redo(ws));
            assert!(aued_tab_switch(ws, 2));
            assert!(!aued_tab_switch(ws, 3));

            assert!(aued_tab_move(ws, 2, 0));
            assert_eq!(aued_tab_active(ws), 0, "the active tab moved with it");
            assert_eq!(take(aued_doc_text(ws)), "BBB");
            assert!(!aued_tab_move(ws, 0, 3));

            assert_eq!(aued_tab_new(ws), 1, "right after the active tab");
            assert_eq!(aued_tab_count(ws), 4);
            assert_eq!(take(aued_doc_text(ws)), "");
            aued_tab_close(ws, 1);
            aued_tab_close(ws, 99);
            assert_eq!(aued_tab_count(ws), 3);
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn open_or_new_replaces_the_empty_tab_and_ids_follow_tabs() {
        let dir = temp_dir("open_or_new");
        let missing = dir.join("nuevo 你好.txt");
        unsafe {
            let ws = aued_workspace_new();
            let first_id = aued_tab_id(ws, 0);
            let text = missing.display().to_string();
            let mut index = 9;
            let status = aued_tab_open_or_new(ws, text.as_ptr(), text.len(), &mut index);
            assert_eq!((status, index), (AuedStatus::Ok, 0));
            assert_eq!(aued_tab_count(ws), 1, "the empty tab was replaced");
            assert_eq!(take(aued_tab_path(ws, 0)), text);
            assert!(!missing.exists());
            let id = aued_tab_id(ws, 0);
            assert!(id >= 0 && id != first_id);
            assert_eq!(aued_tab_index_of(ws, first_id), -1);

            // A plain open of a missing file is still an error.
            let other = dir.join("otro.txt").display().to_string();
            let status = aued_tab_open(ws, other.as_ptr(), other.len(), &mut index);
            assert_eq!(status, AuedStatus::NotFound);
            let dir_text = dir.display().to_string();
            let status = aued_tab_open_or_new(ws, dir_text.as_ptr(), dir_text.len(), &mut index);
            assert_eq!(status, AuedStatus::IsFolder);

            aued_tab_new(ws);
            assert!(aued_tab_move(ws, 1, 0));
            assert_eq!(aued_tab_index_of(ws, id), 1);
            assert_eq!(aued_tab_id(ws, 9), -1);
            assert_eq!(aued_tab_index_of(ws, -5), -1);

            assert!(!aued_tab_read_only(ws, 1));
            assert!(aued_tab_set_read_only(ws, 1, true));
            assert!(aued_tab_read_only(ws, 1) && !aued_tab_read_only(ws, 0));
            assert!(!aued_tab_set_read_only(ws, 9, true));
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn settings_set_and_got() {
        let dir = temp_dir("setting");
        let path = dir.join("aued").join("settings").display().to_string();
        unsafe {
            let get = |key: &str| {
                take(aued_setting_get(
                    path.as_ptr(),
                    path.len(),
                    key.as_ptr(),
                    key.len(),
                ))
            };
            let set = |key: &str, value: &str| {
                aued_setting_set(
                    path.as_ptr(),
                    path.len(),
                    key.as_ptr(),
                    key.len(),
                    value.as_ptr(),
                    value.len(),
                )
            };
            assert_eq!(get("window"), "", "no file yet");
            assert_eq!(set("window", "1280x720"), AuedStatus::Ok);
            assert_eq!(set("window-maximized", "yes"), AuedStatus::Ok);
            assert_eq!(set("window", "900x600"), AuedStatus::Ok);
            assert_eq!(get("window"), "900x600");
            assert_eq!(get("window-maximized"), "yes");
            assert_eq!(
                fs::read_to_string(&path).unwrap(),
                "window = 900x600\nwindow-maximized = yes\n"
            );
            assert_eq!(set("a = b", "x"), AuedStatus::InvalidArgument);
            assert_eq!(set("", "x"), AuedStatus::InvalidArgument);
            assert_eq!(set("window", "1\n2"), AuedStatus::InvalidArgument);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn recent_files_added_listed_and_removed() {
        let dir = temp_dir("recent");
        let settings = dir.join("aued").join("settings").display().to_string();
        unsafe {
            let list = || take(aued_recent_list(settings.as_ptr(), settings.len()));
            let change = |file: &str, add: bool| {
                aued_recent_change(
                    settings.as_ptr(),
                    settings.len(),
                    file.as_ptr(),
                    file.len(),
                    add,
                )
            };
            assert_eq!(list(), "", "no file yet");
            assert_eq!(change("/a.txt", true), AuedStatus::Ok);
            assert_eq!(change("/b.txt", true), AuedStatus::Ok);
            assert_eq!(list(), "/b.txt\0/a.txt");
            assert_eq!(change("/b.txt", false), AuedStatus::Ok);
            assert_eq!(list(), "/a.txt");
            assert!(dir.join("aued").join("recent").exists());
            assert_eq!(change("/x\ny", true), AuedStatus::InvalidArgument);
            assert_eq!(
                aued_recent_change(ptr::null(), 0, ptr::null(), 0, true),
                AuedStatus::InvalidArgument
            );
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn languages_listed_and_saved() {
        let dir = temp_dir("lang_save");
        let path = dir.join("aued").join("settings").display().to_string();
        unsafe {
            assert_eq!(
                take(aued_lang_list()),
                "en\0English\0es\0Español\0zh-CN\0中文"
            );
            let save =
                |lang: &str| aued_lang_save(lang.as_ptr(), lang.len(), path.as_ptr(), path.len());
            assert_eq!(save("es"), AuedStatus::Ok);
            assert_eq!(fs::read_to_string(&path).unwrap(), "lang = es\n");
            assert_eq!(save("xx"), AuedStatus::InvalidArgument);
            // A folder where the file should be.
            fs::remove_file(&path).unwrap();
            fs::create_dir(&path).unwrap();
            assert_ne!(save("en"), AuedStatus::Ok);
            assert!(!take(aued_last_error()).is_empty());
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn file_errors_have_a_status_and_a_message() {
        let dir = temp_dir("errors");
        let latin1 = dir.join("latin1.txt");
        fs::write(&latin1, [0x63, 0x61, 0x66, 0xe9]).unwrap();
        let binary = dir.join("data.bin");
        fs::write(&binary, [0x89, 0x00, 0xe9]).unwrap();
        unsafe {
            let ws = aued_workspace_new();
            assert_eq!(open(ws, &dir.join("missing.txt")).0, AuedStatus::NotFound);
            assert!(!take(aued_last_error()).is_empty());
            assert_eq!(open(ws, &binary).0, AuedStatus::NotUtf8);
            let other = aued_workspace_new();
            assert_eq!(open(other, &latin1).0, AuedStatus::Ok, "as Windows-1252");
            aued_workspace_free(other);
            assert_eq!(open(ws, &dir).0, AuedStatus::IsFolder);
            assert!(take(aued_last_error()).contains("is a folder"));
            assert_eq!(
                aued_tab_open(ws, ptr::null(), 0, ptr::null_mut()),
                AuedStatus::InvalidArgument
            );
            assert_eq!(aued_tab_count(ws), 1, "nothing opened");

            assert_eq!(aued_doc_save(ws), AuedStatus::InvalidArgument, "untitled");
            let d = dir.to_str().unwrap();
            assert_eq!(
                aued_doc_save_as(ws, d.as_ptr(), d.len(), ptr::null_mut()),
                AuedStatus::IsFolder
            );
            let blocked = dir.join("latin1.txt").join("x.txt");
            let p = blocked.to_str().unwrap();
            assert_ne!(
                aued_doc_save_as(ws, p.as_ptr(), p.len(), ptr::null_mut()),
                AuedStatus::Ok
            );
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_as_then_save() {
        let dir = temp_dir("save");
        let path = dir.join("nuevo.txt");
        unsafe {
            let ws = aued_workspace_new();
            insert(ws, "uno");
            let p = path.to_str().unwrap();
            assert_eq!(
                aued_doc_save_as(ws, p.as_ptr(), p.len(), ptr::null_mut()),
                AuedStatus::Ok
            );
            assert!(!aued_doc_is_dirty(ws));
            assert_eq!(take(aued_tab_path(ws, 0)), p);
            insert(ws, " dos");
            assert_eq!(aued_doc_save(ws), AuedStatus::Ok);
            assert_eq!(fs::read_to_string(&path).unwrap(), "uno dos");
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn buffers_are_aligned_and_freed() {
        for len in [0, 1, 7, 8, 9, 100] {
            let buf = aued_buf_new(len);
            assert!(!buf.is_null());
            assert_eq!(buf as usize % 8, 0, "aligned for usize out values");
            unsafe {
                assert!(std::slice::from_raw_parts(buf, len).iter().all(|&b| b == 0));
                aued_buf_free(buf, len);
            }
        }
        unsafe { aued_buf_free(ptr::null_mut(), 4) };
    }

    unsafe fn translate(lang: &str, key: &str, args: &str) -> String {
        take(aued_translate(
            lang.as_ptr(),
            lang.len(),
            key.as_ptr(),
            key.len(),
            args.as_ptr(),
            args.len(),
        ))
    }

    #[test]
    fn translations_with_and_without_variables() {
        unsafe {
            assert_eq!(translate("es", "saved", ""), "Guardado");
            assert_eq!(translate("zh-CN", "saved", ""), "已保存");
            assert_eq!(
                translate("es", "opened", "file\0a b.txt"),
                "Abierto a b.txt"
            );
            assert_eq!(
                translate("en", "open-failed", "file\0x.txt\0error\0denied"),
                "Can't open x.txt: denied"
            );
            assert_eq!(translate("fr", "saved", ""), "Saved", "unknown language");
            assert_eq!(translate("es", "no-such-key", ""), "no-such-key");
            assert_eq!(
                translate("es", "opened", "file"),
                "Abierto {$file}",
                "odd args ignored"
            );
        }
    }

    #[test]
    fn startup_language_is_a_known_code() {
        let locale = "es_MX";
        let code = unsafe { take(aued_lang_startup(locale.as_ptr(), locale.len())) };
        // Depends on the machine's settings and environment; it must at
        // least be one of the supported languages.
        assert!(
            Lang::from_code(&code).is_some_and(|l| l.code() == code),
            "{code}"
        );
    }

    unsafe fn take_action(a: AuedBrowserAction) -> (i32, String, String) {
        (a.kind, take(a.path), take(a.error))
    }

    unsafe fn browser_at(mode: i32, dir: &Path) -> *mut Browser {
        let d = dir.to_str().unwrap();
        let mut b = ptr::null_mut();
        assert_eq!(
            take_action(aued_browser_new(mode, d.as_ptr(), d.len(), &mut b)).0,
            0
        );
        assert!(!b.is_null());
        b
    }

    #[test]
    fn browser_lists_filters_and_saves() {
        let dir = aued_core::files::canonical(&temp_dir("browser"));
        fs::create_dir(dir.join("docs")).unwrap();
        fs::write(dir.join("nota ñ.txt"), "x").unwrap();
        unsafe {
            let b = browser_at(1, &dir);
            assert_eq!(take(aued_browser_dir(b)), dir.display().to_string());
            assert_eq!(take(aued_browser_rows(b)), "u\0ddocs\0fnota ñ.txt");

            let name = "nota";
            assert!(aued_browser_set_filter(b, name.as_ptr(), name.len()));
            assert_eq!(take(aued_browser_filter(b)), "nota");
            assert_eq!(take(aued_browser_rows(b)), "snota\0fnota ñ.txt");
            aued_browser_move(b, 5);
            assert_eq!(aued_browser_selected(b), 1);
            aued_browser_select(b, 0);
            let (kind, path, _) = take_action(aued_browser_activate(b));
            assert_eq!((kind, path), (2, dir.join("nota").display().to_string()));

            // Backspace edits the name, then goes up.
            aued_browser_backspace(b);
            assert_eq!(take(aued_browser_filter(b)), "not");
            aued_browser_set_filter(b, ptr::null(), 0);
            assert_eq!(take_action(aued_browser_backspace(b)).0, 0);
            assert_eq!(
                take(aued_browser_dir(b)),
                dir.parent().unwrap().display().to_string()
            );
            aued_browser_free(b);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn browser_open_mode_and_typed_paths() {
        let dir = aued_core::files::canonical(&temp_dir("browser_open"));
        fs::create_dir(dir.join("docs")).unwrap();
        unsafe {
            let b = browser_at(0, &dir);
            let typed = format!("{}/", dir.join("docs").display());
            aued_browser_set_filter(b, typed.as_ptr(), typed.len());
            assert_eq!(
                take(aued_browser_rows(b)),
                format!("g{typed}"),
                "kept as typed"
            );
            let missing = "/no/such/aued/";
            aued_browser_set_filter(b, missing.as_ptr(), missing.len());
            assert_eq!(
                take_action(aued_browser_activate(b)),
                (4, missing.to_string(), String::new())
            );
            let new = "receta";
            aued_browser_set_filter(b, new.as_ptr(), new.len());
            assert_eq!(take(aued_browser_rows(b)), "nreceta");
            let (kind, path, _) = take_action(aued_browser_activate(b));
            assert_eq!((kind, path), (1, dir.join("receta").display().to_string()));
            aued_browser_free(b);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn browser_start_falls_back_and_null_is_safe() {
        unsafe {
            let bad = "/no/such/aued/folder";
            let mut b = ptr::null_mut();
            let (kind, _, _) = take_action(aued_browser_new(1, bad.as_ptr(), bad.len(), &mut b));
            assert_eq!(kind, 0, "fell back to the current folder");
            assert!(!b.is_null());
            aued_browser_free(b);

            let null = ptr::null_mut();
            assert_eq!(take(aued_browser_rows(null)), "");
            assert_eq!(take_action(aued_browser_activate(null)).0, 0);
            aued_browser_free(null);
        }
    }

    #[test]
    fn the_key_backs_up_and_restores() {
        let dir = temp_dir("key_backup");
        let take = |s: &mut AuedStr| unsafe {
            let s = std::mem::replace(
                s,
                AuedStr {
                    ptr: ptr::null_mut(),
                    len: 0,
                },
            );
            let text = if s.ptr.is_null() {
                String::new()
            } else {
                String::from_utf8(std::slice::from_raw_parts(s.ptr, s.len).to_vec()).unwrap()
            };
            aued_str_free(s);
            text
        };
        let backup = dir.join("backup.age").display().to_string();
        let pw = "caballo verde";
        unsafe {
            let ws = aued_workspace_new();
            let settings = dir.join("old/settings").display().to_string();
            assert!(aued_workspace_use_key(
                ws,
                settings.as_ptr(),
                settings.len()
            ));
            assert!(!aued_key_exists(ws));
            assert_eq!(
                aued_key_back_up(ws, backup.as_ptr(), backup.len(), pw.as_ptr(), pw.len()),
                AuedStatus::NoKey
            );
            let file = dir.join("old/a.age").display().to_string();
            let mut made = false;
            aued_doc_save_as_with_key(ws, file.as_ptr(), file.len(), &mut made);
            assert!(made && aued_key_exists(ws));
            assert_eq!(
                aued_key_back_up(ws, backup.as_ptr(), backup.len(), pw.as_ptr(), 0),
                AuedStatus::InvalidArgument
            );
            assert_eq!(
                aued_key_back_up(ws, backup.as_ptr(), backup.len(), pw.as_ptr(), pw.len()),
                AuedStatus::Ok
            );
            aued_workspace_free(ws);

            let ws = aued_workspace_new();
            let settings = dir.join("new/settings").display().to_string();
            aued_workspace_use_key(ws, settings.as_ptr(), settings.len());
            let mut result = -1;
            let mut kept = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            let restore = |pw: &str, replace: bool, result: &mut i32, kept: &mut AuedStr| {
                aued_key_restore(
                    ws,
                    backup.as_ptr(),
                    backup.len(),
                    pw.as_ptr(),
                    pw.len(),
                    replace,
                    result,
                    kept,
                )
            };
            assert_eq!(
                restore("", false, &mut result, &mut kept),
                AuedStatus::NeedsPassword
            );
            assert_eq!(
                restore("nope", false, &mut result, &mut kept),
                AuedStatus::WrongPassword
            );
            assert_eq!(restore(pw, false, &mut result, &mut kept), AuedStatus::Ok);
            assert_eq!((result, take(&mut kept)), (0, String::new()), "installed");
            let mut index = 9;
            assert_eq!(
                aued_tab_open(ws, file.as_ptr(), file.len(), &mut index),
                AuedStatus::Ok,
                "its files open again"
            );
            assert_eq!(restore(pw, false, &mut result, &mut kept), AuedStatus::Ok);
            assert_eq!(result, 1, "the same key");
            take(&mut kept);

            // A different key in use: refused, then replaced.
            let other = dir.join("other").display().to_string();
            let mut made = false;
            let ws2 = aued_workspace_new();
            let s2 = dir.join("other/settings").display().to_string();
            aued_workspace_use_key(ws2, s2.as_ptr(), s2.len());
            let f2 = format!("{other}/b.age");
            aued_doc_save_as_with_key(ws2, f2.as_ptr(), f2.len(), &mut made);
            let key2 = format!("{other}/key.txt");
            aued_workspace_free(ws2);
            let restore2 = |replace: bool, result: &mut i32, kept: &mut AuedStr| {
                aued_key_restore(
                    ws,
                    key2.as_ptr(),
                    key2.len(),
                    ptr::null(),
                    0,
                    replace,
                    result,
                    kept,
                )
            };
            assert_eq!(
                restore2(false, &mut result, &mut kept),
                AuedStatus::AlreadyExists
            );
            assert_eq!(restore2(true, &mut result, &mut kept), AuedStatus::Ok);
            assert_eq!(result, 2);
            assert!(take(&mut kept).ends_with("key-old.txt"));
            let note = dir.join("note.txt");
            fs::write(&note, "hola").unwrap();
            let note = note.display().to_string();
            assert_eq!(
                aued_key_restore(
                    ws,
                    note.as_ptr(),
                    note.len(),
                    ptr::null(),
                    0,
                    false,
                    &mut result,
                    &mut kept
                ),
                AuedStatus::BadKey
            );
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_document_opens_from_bytes_and_saves_in_two_steps() {
        let address = "content://docs/document/1";
        let name = "notas.txt";
        let take_bytes = |s: AuedStr| unsafe {
            let bytes = if s.ptr.is_null() {
                Vec::new()
            } else {
                std::slice::from_raw_parts(s.ptr, s.len).to_vec()
            };
            aued_str_free(s);
            bytes
        };
        unsafe {
            let ws = aued_workspace_new();
            let mut index = 9;
            assert_eq!(
                aued_tab_open_document(
                    ws,
                    address.as_ptr(),
                    address.len(),
                    name.as_ptr(),
                    name.len(),
                    b"hola".as_ptr(),
                    4,
                    ptr::null(),
                    0,
                    &mut index,
                ),
                AuedStatus::Ok
            );
            assert_eq!(index, 0);
            assert!(aued_tab_is_document(ws, 0));
            assert_eq!(take(aued_tab_display_name(ws, 0)), "notas.txt");
            assert_eq!(aued_doc_save(ws), AuedStatus::Other, "not to a path");
            aued_doc_set_cursor(ws, 4);
            assert!(insert(ws, "!"));

            let (mut token, mut bytes, mut made) = (0, out_str(String::new()), true);
            assert_eq!(
                aued_doc_prepare_save(
                    ws,
                    ptr::null(),
                    0,
                    ptr::null(),
                    0,
                    0,
                    ptr::null(),
                    0,
                    &mut token,
                    &mut bytes,
                    &mut made,
                ),
                AuedStatus::Ok
            );
            assert_eq!(take_bytes(bytes), b"hola!");
            assert!(!made);
            assert!(aued_doc_is_dirty(ws), "until written");
            assert!(aued_doc_finish_save(ws, token));
            assert!(!aued_doc_is_dirty(ws));

            // Save as an untitled tab, then a failed write.
            aued_tab_new(ws);
            assert!(insert(ws, "nueva"));
            let mut bytes = out_str(String::new());
            assert_eq!(
                aued_doc_prepare_save(
                    ws,
                    ptr::null(),
                    0,
                    ptr::null(),
                    0,
                    0,
                    ptr::null(),
                    0,
                    &mut token,
                    &mut bytes,
                    &mut made,
                ),
                AuedStatus::InvalidArgument,
                "untitled: where to?"
            );
            let (to, to_name) = ("content://docs/document/2", "nueva.txt");
            assert_eq!(
                aued_doc_prepare_save(
                    ws,
                    to.as_ptr(),
                    to.len(),
                    to_name.as_ptr(),
                    to_name.len(),
                    0,
                    ptr::null(),
                    0,
                    &mut token,
                    &mut bytes,
                    &mut made,
                ),
                AuedStatus::Ok
            );
            assert_eq!(take_bytes(bytes), b"nueva");
            aued_doc_drop_save(ws, token);
            assert!(!aued_doc_finish_save(ws, token));
            assert!(aued_doc_is_dirty(ws));
            assert!(!aued_tab_is_document(ws, 1));
            aued_workspace_free(ws);
        }
    }

    #[test]
    fn another_session_closes_on_request() {
        let dir = temp_dir("unsaved_quit");
        let settings = dir.join("aued/settings").display().to_string();
        let take = |s: AuedStr| unsafe {
            let text = if s.ptr.is_null() {
                String::new()
            } else {
                String::from_utf8(std::slice::from_raw_parts(s.ptr, s.len).to_vec()).unwrap()
            };
            aued_str_free(s);
            text
        };
        unsafe {
            let (p, n) = (settings.as_ptr(), settings.len());
            assert_eq!(take(aued_unsaved_others(p, n)), "");
            let mut there = ptr::null_mut();
            aued_unsaved_open(p, n, &mut there);
            let ws = aued_workspace_new();
            let text = "allá";
            aued_doc_insert(ws, text.as_ptr(), text.len());
            aued_unsaved_keep(there, ws, false);
            assert_eq!(take(aued_unsaved_others(p, n)), "1");
            assert_eq!(aued_unsaved_ask_to_quit(p, n, 1), AuedStatus::Ok);
            assert!(aued_unsaved_quit_requested(there));
            assert_eq!(aued_unsaved_quit_state(p, n, 1), 0);
            assert_eq!(aued_unsaved_answer_quit(there, false), AuedStatus::Ok);
            assert_eq!(aued_unsaved_quit_state(p, n, 1), 2);
            aued_unsaved_ask_to_quit(p, n, 1);
            assert_eq!(aued_unsaved_answer_quit(there, true), AuedStatus::Ok);
            aued_unsaved_free(there);
            assert_eq!(aued_unsaved_quit_state(p, n, 1), 1);
            aued_workspace_free(ws);

            let mut here = ptr::null_mut();
            aued_unsaved_open(p, n, &mut here);
            assert_eq!(aued_unsaved_adopt(here), 0, "its own folder");
            assert_eq!(aued_unsaved_adopt(ptr::null_mut()), -1);
            aued_unsaved_free(here);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn unsaved_changes_survive_a_restart() {
        let dir = temp_dir("unsaved");
        let settings = dir.join("aued/settings").display().to_string();
        let take = |s: AuedStr| unsafe {
            let text = if s.ptr.is_null() {
                String::new()
            } else {
                String::from_utf8(std::slice::from_raw_parts(s.ptr, s.len).to_vec()).unwrap()
            };
            aued_str_free(s);
            text
        };
        let gone = dir.join("gone.txt");
        fs::write(&gone, "x").unwrap();
        let gone_str = gone.display().to_string();
        unsafe {
            let mut h = ptr::null_mut();
            assert_eq!(
                aued_unsaved_open(settings.as_ptr(), settings.len(), &mut h),
                AuedStatus::Ok
            );
            let ws = aued_workspace_new();
            let text = "una nota";
            aued_doc_insert(ws, text.as_ptr(), text.len());
            let mut index = 0;
            aued_tab_open(ws, gone_str.as_ptr(), gone_str.len(), &mut index);
            aued_doc_insert(ws, text.as_ptr(), text.len());
            assert!(!aued_unsaved_all_kept(h, ws));
            assert_eq!(aued_unsaved_keep(h, ws, false), AuedStatus::Ok);
            assert!(aued_unsaved_all_kept(h, ws) && aued_unsaved_is_kept(h, ws, 0));
            assert!(!aued_unsaved_is_kept(h, ws, 9));
            aued_workspace_free(ws);
            aued_unsaved_free(h);
            fs::remove_file(&gone).unwrap();

            let mut h = ptr::null_mut();
            aued_unsaved_open(settings.as_ptr(), settings.len(), &mut h);
            let ws = aued_workspace_new();
            let (mut count, mut report) = (
                0,
                AuedStr {
                    ptr: ptr::null_mut(),
                    len: 0,
                },
            );
            assert!(aued_unsaved_restore(h, ws, true, &mut count, &mut report));
            assert_eq!(count, 2);
            assert_eq!(take(report), format!("not_found\t{gone_str}\n"));
            assert_eq!(aued_tab_count(ws), 2);
            // A document, read back with its bytes.
            let (addr, name, bytes) = ("content://d/1", "d.txt", b"doc");
            aued_tab_open_document(
                ws,
                addr.as_ptr(),
                addr.len(),
                name.as_ptr(),
                name.len(),
                bytes.as_ptr(),
                bytes.len(),
                ptr::null(),
                0,
                &mut index,
            );
            aued_doc_insert(ws, text.as_ptr(), text.len());
            assert_eq!(aued_unsaved_keep(h, ws, false), AuedStatus::Ok);
            aued_unsaved_free(h);
            let mut h = ptr::null_mut();
            aued_unsaved_open(settings.as_ptr(), settings.len(), &mut h);
            assert_eq!(take(aued_unsaved_documents(h)), addr);
            assert_eq!(
                aued_unsaved_add_document(h, addr.as_ptr(), addr.len(), bytes.as_ptr(), 3),
                AuedStatus::Ok
            );
            assert_eq!(
                aued_unsaved_add_document(h, ptr::null(), 0, bytes.as_ptr(), 3),
                AuedStatus::InvalidArgument
            );
            aued_workspace_free(ws);
            let ws = aued_workspace_new();
            let mut report = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            assert!(aued_unsaved_restore(h, ws, false, &mut count, &mut report));
            assert_eq!((count, take(report)), (3, String::new()));
            assert!(aued_tab_is_document(ws, 2));
            // Once only.
            let mut report = AuedStr {
                ptr: ptr::null_mut(),
                len: 0,
            };
            assert!(aued_unsaved_restore(h, ws, true, &mut count, &mut report));
            assert_eq!((count, take(report)), (0, String::new()));
            assert_eq!(aued_unsaved_clear(h), AuedStatus::Ok);
            assert_eq!(
                aued_unsaved_keep(ptr::null_mut(), ws, false),
                AuedStatus::InvalidArgument
            );
            aued_workspace_free(ws);
            aued_unsaved_free(h);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn password_strengths() {
        let rate = |p: &str| unsafe { aued_password_strength(p.as_ptr(), p.len()) };
        assert_eq!(rate("x7#Kq9!mPz2w"), 0);
        assert_eq!(rate("kmphvdzgbj"), 1);
        assert_eq!(rate("Zq8#pL2"), 2);
        assert_eq!(rate("contraseña"), 3);
        assert_eq!(rate("aaaaaaaaaaaa"), 4);
        assert_eq!(rate("3810572946"), 5);
        let bad = [0xffu8, 0xfe];
        assert_eq!(
            unsafe { aued_password_strength(bad.as_ptr(), bad.len()) },
            -1
        );
    }

    #[test]
    fn path_kinds() {
        let dir = temp_dir("path_kind");
        let file = dir.join("a.txt");
        fs::write(&file, "x").unwrap();
        let kind = |p: &Path| {
            let p = p.to_str().unwrap();
            unsafe { aued_path_kind(p.as_ptr(), p.len()) }
        };
        assert_eq!(kind(&dir), 2);
        assert_eq!(kind(&file), 1);
        assert_eq!(kind(&dir.join("b.txt")), 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn password_files_save_and_open_with_their_password() {
        let dir = temp_dir("age-password");
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("nota.age").display().to_string();
        let (pw, wrong) = ("contraseña", "nope");
        unsafe {
            let ws = aued_workspace_new();
            let text = "secreto";
            aued_doc_insert(ws, text.as_ptr(), text.len());
            assert!(aued_doc_asks_how_to_encrypt(
                ws,
                file.as_ptr(),
                file.len(),
                false
            ));
            let txt = dir.join("nota.txt").display().to_string();
            assert!(!aued_doc_asks_how_to_encrypt(
                ws,
                txt.as_ptr(),
                txt.len(),
                false
            ));
            assert_eq!(
                aued_doc_save_as_with_password(ws, file.as_ptr(), file.len(), pw.as_ptr(), 0),
                AuedStatus::InvalidArgument,
                "no empty password"
            );
            assert_eq!(
                aued_doc_save_as_with_password(
                    ws,
                    file.as_ptr(),
                    file.len(),
                    pw.as_ptr(),
                    pw.len()
                ),
                AuedStatus::Ok
            );
            assert!(aued_tab_is_encrypted(ws, 0) && aued_tab_has_password(ws, 0));
            assert!(!aued_tab_has_password(ws, 9));
            assert!(
                !aued_doc_asks_how_to_encrypt(ws, file.as_ptr(), file.len(), true),
                "it has its password"
            );
            assert!(crypt::is_password_file(&fs::read(&file).unwrap()));

            // Saved with the key instead: no password any more.
            let settings = dir.join("settings").display().to_string();
            assert!(aued_workspace_use_key(
                ws,
                settings.as_ptr(),
                settings.len()
            ));
            let keyed = dir.join("llave.age").display().to_string();
            let mut made = false;
            assert_eq!(
                aued_doc_save_as_with_key(ws, keyed.as_ptr(), keyed.len(), &mut made),
                AuedStatus::Ok
            );
            assert!(made, "the key file was made");
            assert!(aued_tab_is_encrypted(ws, 0) && !aued_tab_has_password(ws, 0));
            assert!(!crypt::is_password_file(&fs::read(&keyed).unwrap()));
            aued_workspace_free(ws);

            let ws = aued_workspace_new();
            let mut index = 9;
            assert_eq!(
                aued_tab_open(ws, file.as_ptr(), file.len(), &mut index),
                AuedStatus::NeedsPassword
            );
            assert_eq!(
                aued_tab_open_with_password(
                    ws,
                    file.as_ptr(),
                    file.len(),
                    wrong.as_ptr(),
                    wrong.len(),
                    &mut index
                ),
                AuedStatus::WrongPassword
            );
            assert_eq!(
                aued_tab_open_with_password(
                    ws,
                    file.as_ptr(),
                    file.len(),
                    pw.as_ptr(),
                    pw.len(),
                    &mut index
                ),
                AuedStatus::Ok
            );
            assert_eq!(index, 0);
            assert_eq!(take(aued_doc_text(ws)), "secreto");
            assert!(aued_tab_has_password(ws, 0));
            assert_eq!(aued_doc_save(ws), AuedStatus::Ok);
            assert!(crypt::is_password_file(&fs::read(&file).unwrap()));
            aued_workspace_free(ws);
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn encrypted_files_with_the_key_next_to_the_settings() {
        let dir = temp_dir("age");
        let settings = dir.join("aued").join("settings").display().to_string();
        let file = dir.join("nota.age").display().to_string();
        unsafe {
            let ws = aued_workspace_new();
            let text = "secreto";
            aued_doc_insert(ws, text.as_ptr(), text.len());
            let mut made = true;
            assert_eq!(
                aued_doc_save_as(ws, file.as_ptr(), file.len(), &mut made),
                AuedStatus::NoKey,
                "no key file in use yet"
            );
            assert!(!made);
            assert!(!aued_tab_is_encrypted(ws, 0));
            assert_eq!(take(aued_workspace_key_path(ws)), "");

            assert!(aued_workspace_use_key(
                ws,
                settings.as_ptr(),
                settings.len()
            ));
            let key = dir.join("aued").join("key.txt").display().to_string();
            assert_eq!(take(aued_workspace_key_path(ws)), key);
            assert_eq!(
                aued_doc_save_as(ws, file.as_ptr(), file.len(), &mut made),
                AuedStatus::Ok
            );
            assert!(made, "the key was made");
            assert!(aued_tab_is_encrypted(ws, 0));
            assert!(crypt::is_age(&fs::read(&file).unwrap()));
            aued_workspace_free(ws);

            let ws = aued_workspace_new();
            let mut index = 0;
            assert_eq!(
                aued_tab_open(ws, file.as_ptr(), file.len(), &mut index),
                AuedStatus::NoKey
            );
            aued_workspace_use_key(ws, settings.as_ptr(), settings.len());
            assert_eq!(
                aued_tab_open(ws, file.as_ptr(), file.len(), &mut index),
                AuedStatus::Ok
            );
            assert_eq!(take(aued_doc_text(ws)), "secreto");
            assert!(aued_tab_is_encrypted(ws, index));
            aued_workspace_free(ws);

            let other = dir.join("other").join("settings").display().to_string();
            let ws = aued_workspace_new();
            aued_workspace_use_key(ws, other.as_ptr(), other.len());
            let key = dir.join("other").join("key.txt");
            fs::create_dir_all(key.parent().unwrap()).unwrap();
            crypt::Key::generate().save_new(&key).unwrap();
            assert_eq!(
                aued_tab_open(ws, file.as_ptr(), file.len(), &mut index),
                AuedStatus::WrongKey
            );
            aued_workspace_free(ws);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn api_version_is_exported() {
        assert_eq!(aued_api_version(), API_VERSION);
    }

    #[test]
    fn version_and_licenses() {
        let v = aued_version();
        // SAFETY: as returned, and freed once.
        let text = unsafe { std::slice::from_raw_parts(v.ptr, v.len) };
        assert_eq!(
            std::str::from_utf8(text).unwrap(),
            env!("CARGO_PKG_VERSION")
        );
        unsafe { aued_str_free(v) };

        let l = aued_licenses();
        let text = unsafe { std::slice::from_raw_parts(l.ptr, l.len) };
        let parts: Vec<&str> = std::str::from_utf8(text).unwrap().split('\0').collect();
        let entries = licenses();
        assert_eq!(parts.len(), entries.len() * 2);
        assert!(entries.len() > 100, "age and what it uses");
        let text_of = |name: &str| entries.iter().find(|(n, _)| *n == name).map(|e| e.1);
        assert!(text_of("ropey")
            .unwrap()
            .contains("Permission is hereby granted"));
        assert!(text_of("age").unwrap().starts_with("Apache License"));
        assert!(text_of("x25519-dalek").unwrap().contains("Redistribution"));
        for (name, text) in &entries {
            assert!(!text.is_empty() && !text.contains("\n@@ "), "{name}");
        }
        unsafe { aued_str_free(l) };
    }

    #[cfg(not(windows))]
    #[test]
    fn only_windows_tells_a_remote_session() {
        assert!(!aued_remote_session());
    }
}
