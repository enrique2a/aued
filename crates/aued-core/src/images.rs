//! Images in a text document, kept as text: a line of its own such as
//! `![](notes.images/screenshot.png)`, as Markdown writes them. The path
//! is relative to the document's folder (or absolute); a pasted image is
//! saved in a folder beside the document, named after it
//! (`notes.txt` → `notes.images/`). Only files on this device: no web
//! addresses.
//!
//! An encrypted document's images are encrypted too, the same way (to
//! its keys, or with its password), and saved with `.age` added
//! (`shot.png.age`): an age file each, which `age -d` opens as well. The
//! plain image is never written; [`ImageReader`] gives it back in memory.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::crypt::{self, CryptError, Encryption};
use crate::Buffer;

/// Why a tab can't take images.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoImages {
    /// It isn't a file on this device yet (untitled, or handed out by
    /// the system), so it has no folder for them.
    NotAFile,
    /// It will be encrypted when first saved (an `.age` name), and isn't
    /// yet: there is no way to encrypt its images until it is.
    NotSaved,
}

impl std::fmt::Display for NoImages {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::NotAFile => "the document isn't saved as a file",
            Self::NotSaved => "the document isn't saved encrypted yet",
        })
    }
}

impl std::error::Error for NoImages {}

/// Why `buffer` can't take images, if it can't.
pub(crate) fn refused(buffer: &Buffer) -> Option<NoImages> {
    let Some(path) = buffer.path().filter(|_| buffer.document_name().is_none()) else {
        return Some(NoImages::NotAFile);
    };
    (!buffer.is_encrypted() && crypt::is_age_name(path)).then_some(NoImages::NotSaved)
}

/// An image file, and what opens it if it is encrypted: all it needs to
/// read it, apart from the document, so it can do so on another thread.
#[derive(Clone)]
pub struct ImageReader {
    path: PathBuf,
    #[cfg(feature = "encryption")]
    key: Option<crypt::Key>,
    #[cfg(feature = "encryption")]
    password: Option<crypt::Password>,
}

impl ImageReader {
    /// A reader of the plain image at `path`.
    pub fn plain(path: PathBuf) -> Self {
        Self {
            path,
            #[cfg(feature = "encryption")]
            key: None,
            #[cfg(feature = "encryption")]
            password: None,
        }
    }

    /// A reader of the image at `path` of a document encrypted as
    /// `encryption`: an image encrypted to `key` or with the document's
    /// password opens, as does a plain one.
    #[cfg(feature = "encryption")]
    pub(crate) fn encrypted(
        path: PathBuf,
        key: Option<crypt::Key>,
        encryption: Option<&Encryption>,
    ) -> Self {
        let password = match encryption {
            Some(Encryption::Password(password)) => Some(password.clone()),
            _ => None,
        };
        Self {
            path,
            key,
            password,
        }
    }

    /// Where the image is.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// The image's bytes, decrypted if it is an age file. One that this
    /// reader can't open fails with the [`CryptError`] why.
    pub fn read(&self) -> io::Result<Vec<u8>> {
        let bytes = fs::read(&self.path)?;
        if !crypt::is_age(&bytes) {
            return Ok(bytes);
        }
        #[cfg(feature = "encryption")]
        {
            if crypt::is_password_file(&bytes) {
                let password = self.password.as_ref().ok_or(CryptError::NeedsPassword)?;
                crypt::decrypt_bytes_with_password(&bytes, password)
            } else {
                let key = self.key.as_ref().ok_or(CryptError::NoKey)?;
                crypt::decrypt_bytes(&bytes, key)
            }
        }
        #[cfg(not(feature = "encryption"))]
        Err(CryptError::Unsupported.into())
    }
}

/// An image's `bytes` and `name` as they are saved for a document
/// encrypted as `encryption`: as they are for a plain one, else
/// encrypted the same way, with `.age` added to the name.
pub(crate) fn sealed(
    bytes: &[u8],
    name: &str,
    encryption: Option<&Encryption>,
) -> io::Result<(Vec<u8>, String)> {
    let Some(encryption) = encryption else {
        return Ok((bytes.to_vec(), name.to_string()));
    };
    #[cfg(feature = "encryption")]
    return Ok((
        crypt::encrypt_bytes_as(bytes, encryption)?,
        format!("{name}.age"),
    ));
    #[cfg(not(feature = "encryption"))]
    {
        let _ = encryption;
        Err(CryptError::Unsupported.into())
    }
}

/// The file an image line points to, as written in it: the line holds
/// only `![alt](target)` (spaces around it are fine), with the target in
/// `<…>` if it has spaces. `None` for any other line, and for web
/// addresses.
pub fn image_target(line: &str) -> Option<&str> {
    let rest = line.trim().strip_prefix("![")?;
    let close = rest.find("](")?;
    if rest[..close].contains(['[', ']']) {
        return None;
    }
    let inner = rest[close + 2..].strip_suffix(')')?;
    let target = match inner.strip_prefix('<') {
        Some(bracketed) => bracketed.strip_suffix('>')?,
        None if inner.contains(char::is_whitespace) => return None,
        None => inner,
    };
    let local = !target.is_empty()
        && !target.contains("://")
        && !target.starts_with("data:")
        && !target.contains(['<', '>']);
    local.then_some(target)
}

/// Where the image of `line` is, for the document at `doc`: `None` if
/// the line isn't an image line.
pub fn image_path(doc: &Path, line: &str) -> Option<PathBuf> {
    let target = Path::new(image_target(line)?);
    if target.is_absolute() {
        return Some(target.to_path_buf());
    }
    Some(doc.parent().unwrap_or(Path::new("")).join(target))
}

/// The line that shows the image at `target`.
pub fn image_line(target: &str) -> String {
    if target.contains(char::is_whitespace) {
        format!("![](<{target}>)")
    } else {
        format!("![]({target})")
    }
}

/// The folder beside the document at `doc` where its images are saved.
pub fn images_folder(doc: &Path) -> PathBuf {
    let stem = doc.file_stem().unwrap_or_default().to_string_lossy();
    doc.with_file_name(format!("{stem}.images"))
}

/// `name` made a plain file name: letters, digits, `-`, `_` and the
/// extension's `.`; anything else (spaces, slashes, other dots) becomes
/// `-`. `None` without a name or an extension.
fn plain_name(name: &str) -> Option<(String, String)> {
    let (stem, ext) = name.rsplit_once('.')?;
    let plain = |part: &str| -> String {
        let mut out = String::new();
        for c in part.chars() {
            let keep = c.is_alphanumeric() || matches!(c, '-' | '_');
            // One `-` for a run of others.
            if keep {
                out.push(c);
            } else if !out.ends_with('-') {
                out.push('-');
            }
        }
        out.trim_matches('-').to_string()
    };
    let (stem, ext) = (plain(stem), plain(ext));
    (!stem.is_empty() && !ext.is_empty()).then_some((stem, ext))
}

/// Saves an image's `bytes` in the folder of the document at `doc` (made
/// if needed), as `name` made plain (see [`plain_name`]) or, if taken,
/// `name-2`, `name-3`…; the target to write in its line, relative to the
/// document's folder. A name ending in `.age` (an encrypted image, such
/// as `shot.png.age`) keeps both extensions.
pub fn save_image(doc: &Path, bytes: &[u8], name: &str) -> io::Result<String> {
    let (name, age) = match name.rsplit_once('.') {
        Some((inner, ext)) if ext.eq_ignore_ascii_case("age") => (inner, ".age"),
        _ => (name, ""),
    };
    let Some((stem, ext)) = plain_name(name) else {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "an image file name needs an extension",
        ));
    };
    let folder = images_folder(doc);
    fs::create_dir_all(&folder)?;
    let folder_name = folder.file_name().unwrap_or_default().to_string_lossy();
    for n in 1.. {
        let file = if n == 1 {
            format!("{stem}.{ext}{age}")
        } else {
            format!("{stem}-{n}.{ext}{age}")
        };
        // Never over an existing file.
        match fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(folder.join(&file))
        {
            Ok(mut out) => {
                io::Write::write_all(&mut out, bytes)?;
                return Ok(format!("{folder_name}/{file}"));
            }
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
    unreachable!()
}

/// Inserts the line showing the image at `target` at the cursor, as one
/// undo step: on a line of its own, the cursor on the next one.
pub(crate) fn insert_image_line(buffer: &mut Buffer, target: &str) {
    let (_, col) = buffer.cursor_line_col();
    let before = if col > 0 { "\n" } else { "" };
    buffer.insert(&format!("{before}{}\n", image_line(target)));
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("aued_images_test_{}_{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn image_lines_and_their_targets() {
        assert_eq!(image_target("![](a.png)"), Some("a.png"));
        assert_eq!(
            image_target("  ![shot](notes.images/a b.png)"),
            None,
            "a space needs <…>"
        );
        assert_eq!(
            image_target("![shot](<notes.images/a b.png>) "),
            Some("notes.images/a b.png")
        );
        assert_eq!(
            image_target("![](/home/ana/a.png)"),
            Some("/home/ana/a.png")
        );
        for not in [
            "",
            "text",
            "see ![](a.png)",
            "![](a.png) and more",
            "![](https://example.com/a.png)",
            "![](data:image/png;base64,AAAA)",
            "![]()",
            "![a]b](a.png)",
            "[](a.png)",
            "![](<a.png)",
        ] {
            assert_eq!(image_target(not), None, "{not:?}");
        }
    }

    #[test]
    fn the_path_is_relative_to_the_document() {
        let doc = Path::new("/home/ana/notes.txt");
        assert_eq!(
            image_path(doc, "![](notes.images/a.png)"),
            Some(PathBuf::from("/home/ana/notes.images/a.png"))
        );
        assert_eq!(
            image_path(doc, "![](/tmp/b.png)"),
            Some(PathBuf::from("/tmp/b.png"))
        );
        assert_eq!(image_path(doc, "notes"), None);
        assert_eq!(
            images_folder(Path::new("/home/ana/notes")),
            PathBuf::from("/home/ana/notes.images")
        );
    }

    #[test]
    fn saving_never_replaces_an_image() {
        let dir = temp_dir("save");
        let doc = dir.join("my notes.txt");
        let first = save_image(&doc, b"one", "shot.png").unwrap();
        assert_eq!(first, "my notes.images/shot.png");
        let second = save_image(&doc, b"two", "shot.png").unwrap();
        assert_eq!(second, "my notes.images/shot-2.png");
        assert_eq!(
            fs::read(dir.join("my notes.images/shot.png")).unwrap(),
            b"one"
        );
        assert_eq!(
            fs::read(dir.join("my notes.images/shot-2.png")).unwrap(),
            b"two"
        );
        // The line written for it finds it again.
        let line = image_line(&second);
        assert_eq!(line, "![](<my notes.images/shot-2.png>)");
        assert_eq!(
            image_path(&doc, &line),
            Some(dir.join("my notes.images/shot-2.png"))
        );
        // Any name is made plain, inside the folder.
        assert_eq!(
            save_image(&doc, b"x", "Captura de pantalla 1.png").unwrap(),
            "my notes.images/Captura-de-pantalla-1.png"
        );
        assert_eq!(
            save_image(&doc, b"x", "../../a/b.c.PNG").unwrap(),
            "my notes.images/a-b-c.PNG"
        );
        assert_eq!(
            save_image(&doc, b"x", "café.jpg").unwrap(),
            "my notes.images/café.jpg"
        );
        // An encrypted one keeps both extensions.
        assert_eq!(
            save_image(&doc, b"x", "shot.png.age").unwrap(),
            "my notes.images/shot.png.age"
        );
        assert_eq!(
            save_image(&doc, b"x", "Captura 2.png.AGE").unwrap(),
            "my notes.images/Captura-2.png.age"
        );
        for bad in ["", "shot", ".png", "-.png", "a./", "shot.age"] {
            assert!(save_image(&doc, b"x", bad).is_err(), "{bad:?}");
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_image_line_goes_on_a_line_of_its_own() {
        let mut buffer = Buffer::new();
        insert_image_line(&mut buffer, "a.png");
        assert_eq!(buffer.text(), "![](a.png)\n");
        buffer.insert("text");
        insert_image_line(&mut buffer, "b.png");
        assert_eq!(buffer.text(), "![](a.png)\ntext\n![](b.png)\n");
        assert_eq!(buffer.cursor_line_col(), (3, 0));
        assert!(buffer.undo());
        assert_eq!(buffer.text(), "![](a.png)\ntext", "one undo step");
    }
}
