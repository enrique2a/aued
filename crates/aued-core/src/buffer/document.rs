//! Documents the system hands out by address rather than by path, such
//! as those picked on Android (`content://…`): the interface reads and
//! writes their bytes, and the buffer decodes them and makes them, as it
//! does for files. A document's address stands where a file's path does,
//! and its name, given by the system, is shown and decides whether it is
//! an age file.

use std::io;
use std::path::{Path, PathBuf};

use super::{decrypt_file, decrypt_password_file, encrypt_text, own_public_key, Buffer};
use crate::crypt::{self, Encryption, Keys, Password};
use crate::encoding::{self, Encoding};

/// A fingerprint of a document's bytes (64-bit FNV-1a), to tell later
/// whether it changed elsewhere.
pub fn digest(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325, |hash, &b| {
        (hash ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3)
    })
}

/// How a document is saved, as the save commands choose.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SaveHow {
    /// As before: encrypted if it was, and to the key if its name ends
    /// in `.age`, as [`Buffer::save_as_with`] does.
    Auto,
    /// Encrypted to the key (made first if there is none yet).
    Key,
    /// Encrypted with this password.
    Password(String),
}

/// A document's bytes made for saving, waiting for the interface to
/// write them: [`Buffer::finish_document_save`] then marks it saved.
#[derive(Debug)]
pub struct PreparedSave {
    /// What to write.
    pub bytes: Vec<u8>,
    /// Whether the key was just made for it.
    pub key_created: bool,
    revision: u64,
    digest: u64,
    encryption: Option<Encryption>,
    encoding: Encoding,
    /// The new address and name, for Save as.
    target: Option<(PathBuf, String)>,
}

impl Buffer {
    /// Opens the document at `address`, named `name`, from its `bytes`:
    /// as [`Buffer::open_with`] opens a file.
    pub fn open_document(
        address: &str,
        name: &str,
        bytes: Vec<u8>,
        keys: &mut Keys,
    ) -> io::Result<Self> {
        let sum = digest(&bytes);
        let mut buffer = Self::decode(bytes, |bytes| {
            let (text, public) = decrypt_file(bytes, keys)?;
            Ok((text, Encryption::Keys(vec![public])))
        })?;
        buffer.path = Some(PathBuf::from(address));
        buffer.document = Some(name.to_string());
        buffer.document_digest = Some(sum);
        Ok(buffer)
    }

    /// Like [`Buffer::open_document`], for one encrypted with `password`
    /// (see [`Buffer::open_with_password`]).
    pub fn open_document_with_password(
        address: &str,
        name: &str,
        bytes: Vec<u8>,
        password: &str,
    ) -> io::Result<Self> {
        let password = Password::new(password);
        let sum = digest(&bytes);
        let mut buffer = Self::decode(bytes, |bytes| {
            let text = decrypt_password_file(bytes, &password)?;
            Ok((text, Encryption::Password(password.clone())))
        })?;
        buffer.path = Some(PathBuf::from(address));
        buffer.document = Some(name.to_string());
        buffer.document_digest = Some(sum);
        Ok(buffer)
    }

    /// The name of the document the buffer is, if it is one rather than a
    /// file.
    pub fn document_name(&self) -> Option<&str> {
        self.document.as_deref()
    }

    /// The fingerprint ([`digest`]) of the document's bytes when it was
    /// opened or last saved.
    pub fn document_digest(&self) -> Option<u64> {
        self.document_digest
    }

    /// Makes the bytes to save the buffer as a document: to its own
    /// address, or to `to` (an address and a name) for Save as, encrypted
    /// as `how` says. Nothing changes until
    /// [`Buffer::finish_document_save`]. Fails with `InvalidInput` for a
    /// buffer that is no document and has no `to`.
    pub fn prepare_document_save(
        &self,
        to: Option<(&str, &str)>,
        how: SaveHow,
        keys: &mut Keys,
    ) -> io::Result<PreparedSave> {
        let name = match (to, &self.document) {
            (Some((_, name)), _) => name,
            (None, Some(name)) => name.as_str(),
            (None, None) => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "the buffer is not a document; give where to save it",
                ));
            }
        };
        let mut key_created = false;
        let mut with_key = |keys: &mut Keys| -> io::Result<Encryption> {
            let (public, created) = own_public_key(keys)?;
            key_created = created;
            Ok(Encryption::Keys(vec![public]))
        };
        let encryption = match how {
            SaveHow::Key => Some(with_key(keys)?),
            SaveHow::Password(password) => Some(Encryption::Password(Password::new(&password))),
            SaveHow::Auto if self.encryption.is_none() && crypt::is_age_name(Path::new(name)) => {
                Some(with_key(keys)?)
            }
            SaveHow::Auto => self.encryption.clone(),
        };
        let text = self.rope.to_string();
        let (bytes, encoding) = match &encryption {
            None => (encoding::encode(&text, self.encoding)?, self.encoding),
            Some(encryption) => (encrypt_text(&text, encryption)?, Encoding::Utf8),
        };
        Ok(PreparedSave {
            digest: digest(&bytes),
            bytes,
            key_created,
            revision: self.revision,
            encryption,
            encoding,
            target: to.map(|(address, name)| (PathBuf::from(address), name.to_string())),
        })
    }

    /// The bytes of `prepared` were written: the buffer takes the new
    /// address and name (Save as) and encryption, and is saved, unless it
    /// changed meanwhile.
    pub fn finish_document_save(&mut self, prepared: PreparedSave) {
        if let Some((address, name)) = prepared.target {
            self.path = Some(address);
            self.document = Some(name);
        }
        self.encryption = prepared.encryption;
        self.encoding = prepared.encoding;
        self.saved_encoding = prepared.encoding;
        self.document_digest = Some(prepared.digest);
        self.saved_at = (prepared.revision == self.revision).then_some(self.undo_stack.len());
        self.group_open = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Workspace;

    const ADDRESS: &str = "content://docs/document/primary%3Anotas.txt";

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aued-document-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_windows_1252_document_saves_back_in_it() {
        let mut keys = Keys::new(None);
        let mut b =
            Buffer::open_document(ADDRESS, "log.txt", b"a\xf1o \x95".to_vec(), &mut keys).unwrap();
        assert_eq!(b.text(), "año •");
        assert_eq!(b.encoding(), Encoding::Windows1252);
        let prepared = b
            .prepare_document_save(None, SaveHow::Auto, &mut keys)
            .unwrap();
        assert_eq!(prepared.bytes, b"a\xf1o \x95");
        b.insert(" 中");
        let e = b
            .prepare_document_save(None, SaveHow::Auto, &mut keys)
            .unwrap_err();
        assert!(encoding::Unencodable::of(&e).is_some());
        b.set_encoding(Encoding::Utf8);
        let prepared = b
            .prepare_document_save(None, SaveHow::Auto, &mut keys)
            .unwrap();
        assert_eq!(
            prepared.bytes,
            " 中año •".as_bytes(),
            "at the cursor, in UTF-8"
        );
        b.finish_document_save(prepared);
        assert!(!b.is_dirty());
        assert_eq!(b.encoding(), Encoding::Utf8);
    }

    #[test]
    fn a_document_opens_from_bytes_and_saves_in_two_steps() {
        let mut keys = Keys::new(None);
        let mut b =
            Buffer::open_document(ADDRESS, "notas.txt", b"hola".to_vec(), &mut keys).unwrap();
        assert_eq!(b.text(), "hola");
        assert_eq!(b.path(), Some(Path::new(ADDRESS)));
        assert_eq!(b.document_name(), Some("notas.txt"));
        assert!(!b.is_dirty());
        let e = b.save().err().unwrap();
        assert_eq!(e.kind(), io::ErrorKind::Unsupported, "never to a path");

        b.set_cursor(4);
        b.insert(" mundo");
        let prepared = b
            .prepare_document_save(None, SaveHow::Auto, &mut keys)
            .unwrap();
        assert_eq!(prepared.bytes, b"hola mundo");
        assert!(b.is_dirty(), "not until written");
        b.finish_document_save(prepared);
        assert!(!b.is_dirty());

        // Typing while it is written: still unsaved after.
        let prepared = {
            b.insert("!");
            b.prepare_document_save(None, SaveHow::Auto, &mut keys)
                .unwrap()
        };
        b.insert("?");
        b.finish_document_save(prepared);
        assert!(b.is_dirty());

        assert_eq!(
            Buffer::open_document(ADDRESS, "x.bin", vec![0xff, 0x00, 0xfe], &mut keys)
                .err()
                .unwrap()
                .kind(),
            io::ErrorKind::InvalidData
        );
    }

    #[test]
    fn save_as_takes_the_new_address_and_name() {
        let mut keys = Keys::new(None);
        let mut b = Buffer::new();
        b.insert("nota");
        assert_eq!(
            b.prepare_document_save(None, SaveHow::Auto, &mut keys)
                .err()
                .unwrap()
                .kind(),
            io::ErrorKind::InvalidInput,
            "untitled: where to?"
        );
        let prepared = b
            .prepare_document_save(Some((ADDRESS, "nueva.txt")), SaveHow::Auto, &mut keys)
            .unwrap();
        assert_eq!(b.path(), None, "nothing changes before it is written");
        b.finish_document_save(prepared);
        assert_eq!(b.path(), Some(Path::new(ADDRESS)));
        assert_eq!(b.document_name(), Some("nueva.txt"));
        assert!(!b.is_dirty());

        // Saved to a path, it is a file again.
        let dir = temp_dir("save_as_file");
        b.save_as(dir.join("f.txt")).unwrap();
        assert_eq!(b.document_name(), None);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[cfg(feature = "encryption")]
    #[test]
    fn documents_encrypt_with_the_key_or_a_password() {
        let dir = temp_dir("encrypted");
        let mut keys = Keys::new(Some(dir.join("key.txt")));
        let mut b = Buffer::new();
        b.insert("secreto");
        // An .age name goes to the key, made now.
        let prepared = b
            .prepare_document_save(Some((ADDRESS, "s.age")), SaveHow::Auto, &mut keys)
            .unwrap();
        assert!(prepared.key_created);
        assert!(crypt::is_age(&prepared.bytes));
        let bytes = prepared.bytes.clone();
        b.finish_document_save(prepared);
        assert!(b.is_encrypted());
        let again = Buffer::open_document(ADDRESS, "s.age", bytes, &mut keys).unwrap();
        assert_eq!(again.text(), "secreto");
        assert!(again.is_encrypted(), "saved encrypted again");

        let prepared = b
            .prepare_document_save(None, SaveHow::Password("x7#Kq9!mPz2w".into()), &mut keys)
            .unwrap();
        assert!(!prepared.key_created);
        let bytes = prepared.bytes.clone();
        b.finish_document_save(prepared);
        assert!(b.has_password());
        let e = Buffer::open_document(ADDRESS, "s.age", bytes.clone(), &mut keys)
            .err()
            .unwrap();
        assert_eq!(
            crypt::CryptError::of(&e),
            Some(crypt::CryptError::NeedsPassword)
        );
        let e = Buffer::open_document_with_password(ADDRESS, "s.age", bytes.clone(), "mal")
            .err()
            .unwrap();
        assert_eq!(
            crypt::CryptError::of(&e),
            Some(crypt::CryptError::WrongPassword)
        );
        let opened =
            Buffer::open_document_with_password(ADDRESS, "s.age", bytes, "x7#Kq9!mPz2w").unwrap();
        assert_eq!(opened.text(), "secreto");
        assert!(opened.has_password());
        // Saved as before: with its password.
        let prepared = opened
            .prepare_document_save(None, SaveHow::Auto, &mut keys)
            .unwrap();
        assert!(crypt::is_age(&prepared.bytes));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_workspace_opens_a_document_once_and_saves_it_by_token() {
        let mut ws = Workspace::new();
        let first = ws
            .open_document(ADDRESS, "notas.txt", b"uno".to_vec())
            .unwrap();
        ws.new_tab();
        assert_eq!(
            ws.open_document(ADDRESS, "notas.txt", b"otro".to_vec())
                .unwrap(),
            first
        );
        assert_eq!(ws.active_index(), first, "switched to it");
        assert_eq!(ws.active().text(), "uno", "the open one, not reread");
        assert!(ws.is_document(first));
        assert_eq!(ws.display_name(first).as_deref(), Some("notas.txt"));
        assert!(ws.rename(first, "otro.txt").is_err());

        ws.active_mut().insert("x");
        let (token, bytes, created) = ws.prepare_save(None, SaveHow::Auto).unwrap();
        assert_eq!((bytes.as_slice(), created), (b"xuno".as_slice(), false));
        ws.drop_save(token);
        assert!(!ws.finish_save(token), "forgotten");
        assert!(ws.active().is_dirty());
        let (token, _, _) = ws.prepare_save(None, SaveHow::Auto).unwrap();
        assert!(ws.finish_save(token));
        assert!(!ws.active().is_dirty());

        // The tab closed meanwhile: nothing to mark.
        ws.active_mut().insert("y");
        let (token, _, _) = ws.prepare_save(None, SaveHow::Auto).unwrap();
        ws.close(first);
        assert!(!ws.finish_save(token));
    }
}
