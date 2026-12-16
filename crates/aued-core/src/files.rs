//! Browsing the file system for the Open and Save-as screens: listing a
//! folder, filtering it as the user types, and expanding typed paths.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::buffer::fold_char;

/// One item in a folder listing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub name: String,
    pub is_dir: bool,
}

impl Entry {
    /// Hidden by convention on Unix-like systems (name starts with `.`).
    pub fn is_hidden(&self) -> bool {
        self.name.starts_with('.')
    }
}

/// Lowercased, accent-free form of `text`, for sorting and filtering.
fn fold(text: &str) -> String {
    text.chars().map(fold_char).collect()
}

/// The full, real path of `path` (symbolic links and `..` resolved), or
/// `path` as given if that fails. On Windows without the `\\?\` prefix
/// the system adds (`\\?\C:\docs` is shown as `C:\docs`), which people
/// don't recognize and some programs don't take.
pub fn canonical(path: &Path) -> PathBuf {
    match fs::canonicalize(path) {
        Ok(real) if cfg!(windows) => match real.to_str().and_then(strip_verbatim) {
            Some(plain) => PathBuf::from(plain),
            None => real,
        },
        Ok(real) => real,
        Err(_) => path.to_path_buf(),
    }
}

/// A Windows path without its `\\?\` prefix: `\\?\C:\a` is `C:\a` and
/// `\\?\UNC\server\share` is `\\server\share`. `None` for any other path,
/// which stays as it is.
fn strip_verbatim(path: &str) -> Option<String> {
    let rest = path.strip_prefix(r"\\?\")?;
    if let Some(share) = rest.strip_prefix(r"UNC\") {
        return Some(format!(r"\\{share}"));
    }
    let drive = rest.as_bytes();
    let is_drive = drive.len() >= 2 && drive[0].is_ascii_alphabetic() && drive[1] == b':';
    is_drive.then(|| rest.to_string())
}

/// The entries of `dir`: folders first, then files, each group
/// alphabetical ignoring case and accents (so "Árbol" sorts next to
/// "arbol", not after "zeta"). Symlinks count as
/// folders when they point to one. Entries whose names aren't valid
/// Unicode are shown with replacement characters; unreadable entries are
/// skipped.
pub fn list_dir(dir: &Path) -> io::Result<Vec<Entry>> {
    let mut entries: Vec<Entry> = fs::read_dir(dir)?
        .filter_map(Result::ok)
        .map(|e| Entry {
            name: e.file_name().to_string_lossy().into_owned(),
            // The listing already knows the type (no extra disk access);
            // only symlinks need fs::metadata to see what they point to.
            is_dir: match e.file_type() {
                Ok(t) if t.is_symlink() => fs::metadata(e.path()).is_ok_and(|m| m.is_dir()),
                Ok(t) => t.is_dir(),
                Err(_) => false,
            },
        })
        .collect();
    // Fold each name once: folding inside the comparison made a folder of
    // ~18,000 entries take seconds to sort.
    entries.sort_by_cached_key(|e| (!e.is_dir, fold(&e.name), e.name.clone()));
    Ok(entries)
}

/// The entries matching `filter`, in their original order. A match
/// contains the filter anywhere in its name, ignoring case and accents.
/// Hidden entries are left out unless the filter itself starts with `.`.
pub fn filter_entries<'a>(entries: &'a [Entry], filter: &str) -> Vec<&'a Entry> {
    let show_hidden = filter.starts_with('.');
    let needle = fold(filter);
    entries
        .iter()
        .filter(|e| show_hidden || !e.is_hidden())
        .filter(|e| fold(&e.name).contains(&needle))
        .collect()
}

/// Whether `text` contains `filter` anywhere, ignoring case and accents,
/// as the file browser filters names: for the list of open tabs.
pub fn matches_filter(text: &str, filter: &str) -> bool {
    fold(text).contains(&fold(filter))
}

/// Whether `input` is a path to follow rather than a filter: it starts at
/// the root (`/`, or a drive like `C:\` on Windows) or at home (`~`).
pub fn is_typed_path(input: &str) -> bool {
    input == "~" || input.starts_with("~/") || Path::new(input).has_root()
}

/// Turns a typed path into a real one: `~` and `~/…` are relative to
/// `home`, absolute paths stay as they are, and anything else is relative
/// to `base` (the folder being shown).
pub fn expand_path(input: &str, home: Option<&Path>, base: &Path) -> PathBuf {
    if let Some(home) = home {
        if input == "~" {
            return home.to_path_buf();
        }
        if let Some(rest) = input.strip_prefix("~/") {
            return home.join(rest);
        }
    }
    base.join(input)
}

/// The user's home folder, from `HOME` (or `USERPROFILE` on Windows).
pub fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .filter(|h| !h.is_empty())
        .map(PathBuf::from)
}

/// What is at a path, for "Save as": a folder can't be saved over, and
/// an existing file needs the user's consent first.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PathKind {
    Folder,
    File,
    /// Nothing yet (or nothing we can see).
    Missing,
}

pub fn path_kind(path: &Path) -> PathKind {
    if path.is_dir() {
        PathKind::Folder
    } else if path.exists() {
        PathKind::File
    } else {
        PathKind::Missing
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_windows_verbatim_prefix_is_dropped() {
        assert_eq!(
            strip_verbatim(r"\\?\C:\Users\ana\aued").as_deref(),
            Some(r"C:\Users\ana\aued")
        );
        assert_eq!(
            strip_verbatim(r"\\?\UNC\server\share\docs").as_deref(),
            Some(r"\\server\share\docs")
        );
        assert_eq!(strip_verbatim(r"C:\plain"), None, "already plain");
        assert_eq!(strip_verbatim("/home/ana"), None);
        assert_eq!(
            strip_verbatim(r"\\?\Volume{1234}\x"),
            None,
            "no drive letter: kept"
        );
    }

    #[test]
    fn canonical_resolves_or_keeps_the_path() {
        let missing = Path::new("/no/such/folder/aued");
        assert_eq!(canonical(missing), missing);
        let here = canonical(Path::new("."));
        assert!(here.is_absolute());
        assert!(!here.to_string_lossy().starts_with(r"\\?\"));
    }

    use super::*;

    fn entry(name: &str, is_dir: bool) -> Entry {
        Entry {
            name: name.to_string(),
            is_dir,
        }
    }

    fn names(entries: &[&Entry]) -> Vec<String> {
        entries.iter().map(|e| e.name.clone()).collect()
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("aued_files_test_{}_{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn list_dir_puts_folders_first_and_sorts_ignoring_case_and_accents() {
        let dir = temp_dir("sort");
        for file in [
            "zeta.txt",
            "Árbol.txt",
            "arbol2.txt",
            "notas ñ 你好.txt",
            ".oculto",
        ] {
            fs::write(dir.join(file), "x").unwrap();
        }
        fs::create_dir(dir.join("recetas")).unwrap();
        fs::create_dir(dir.join("Proyectos")).unwrap();

        let listed = list_dir(&dir).unwrap();
        let listed: Vec<(&str, bool)> =
            listed.iter().map(|e| (e.name.as_str(), e.is_dir)).collect();
        assert_eq!(
            listed,
            vec![
                ("Proyectos", true),
                ("recetas", true),
                (".oculto", false),
                ("Árbol.txt", false),
                ("arbol2.txt", false),
                ("notas ñ 你好.txt", false),
                ("zeta.txt", false),
            ]
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn list_dir_treats_a_link_to_a_folder_as_a_folder() {
        let dir = temp_dir("symlink");
        fs::create_dir(dir.join("real")).unwrap();
        std::os::unix::fs::symlink(dir.join("real"), dir.join("enlace")).unwrap();
        let listed = list_dir(&dir).unwrap();
        assert!(listed.iter().all(|e| e.is_dir), "{listed:?}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn list_dir_reports_a_missing_folder() {
        assert!(list_dir(Path::new("/no/such/aued/folder")).is_err());
    }

    #[test]
    fn matches_filter_ignores_case_and_accents() {
        assert!(matches_filter("Canción.txt", "CANCION"));
        assert!(matches_filter("notas ñ 你好.txt", "你好"));
        assert!(matches_filter("anything", ""));
        assert!(!matches_filter("README.md", "notes"));
    }

    #[test]
    fn filter_matches_anywhere_ignoring_case_and_accents() {
        let entries = vec![
            entry("Documentos", true),
            entry("Canción.txt", false),
            entry("notas ñ 你好.txt", false),
            entry("README.md", false),
        ];
        assert_eq!(
            names(&filter_entries(&entries, "cancion")),
            vec!["Canción.txt"]
        );
        assert_eq!(
            names(&filter_entries(&entries, "TXT")),
            vec!["Canción.txt", "notas ñ 你好.txt"]
        );
        assert_eq!(
            names(&filter_entries(&entries, "你好")),
            vec!["notas ñ 你好.txt"]
        );
        // Like Find, "ñ" folds to "n", so it matches any name with an n.
        assert_eq!(
            names(&filter_entries(&entries, "Ñ")),
            vec!["Documentos", "Canción.txt", "notas ñ 你好.txt"]
        );
        assert_eq!(
            names(&filter_entries(&entries, "S Ñ")),
            vec!["notas ñ 你好.txt"]
        );
        assert!(filter_entries(&entries, "zzz").is_empty());
    }

    #[test]
    fn hidden_entries_appear_only_when_the_filter_starts_with_a_dot() {
        let entries = vec![
            entry(".config", true),
            entry("a.txt", false),
            entry(".bashrc", false),
        ];
        assert_eq!(names(&filter_entries(&entries, "")), vec!["a.txt"]);
        assert_eq!(names(&filter_entries(&entries, "c")), Vec::<String>::new());
        assert_eq!(
            names(&filter_entries(&entries, ".")),
            vec![".config", "a.txt", ".bashrc"]
        );
        assert_eq!(names(&filter_entries(&entries, ".ba")), vec![".bashrc"]);
    }

    #[test]
    fn typed_paths_start_at_root_or_home() {
        assert!(is_typed_path("~"));
        assert!(is_typed_path("~/docs"));
        assert!(!is_typed_path("~docs"));
        assert!(!is_typed_path("notas"));
        assert!(!is_typed_path(""));
        #[cfg(unix)]
        assert!(is_typed_path("/etc/hosts"));
        #[cfg(windows)]
        assert!(is_typed_path("C:\\Users"));
    }

    #[test]
    fn expand_path_resolves_home_and_relative_names() {
        let home = Path::new("/home/ana");
        let base = Path::new("/srv/docs");
        assert_eq!(
            expand_path("~", Some(home), base),
            PathBuf::from("/home/ana")
        );
        assert_eq!(
            expand_path("~/notas ñ.txt", Some(home), base),
            PathBuf::from("/home/ana/notas ñ.txt")
        );
        assert_eq!(
            expand_path("carta.txt", Some(home), base),
            PathBuf::from("/srv/docs/carta.txt")
        );
        #[cfg(unix)]
        assert_eq!(
            expand_path("/etc/hosts", Some(home), base),
            PathBuf::from("/etc/hosts")
        );
        // Without a known home, "~/x" is just a name in the current folder.
        assert_eq!(
            expand_path("~/x", None, base),
            PathBuf::from("/srv/docs/~/x")
        );
    }

    #[test]
    fn path_kind_tells_folders_files_and_missing_paths_apart() {
        let dir = std::env::temp_dir().join(format!("aued_path_kind_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("a.txt");
        std::fs::write(&file, "x").unwrap();
        assert_eq!(path_kind(&dir), PathKind::Folder);
        assert_eq!(path_kind(&file), PathKind::File);
        assert_eq!(path_kind(&dir.join("b.txt")), PathKind::Missing);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
