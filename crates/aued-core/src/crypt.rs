//! Encrypted files in the age format (age-encryption.org/v1), with the
//! post-quantum hybrid key type: ML-KEM-768 + X25519 to wrap the file key,
//! and ChaCha20-Poly1305 for the text. Files made here open with `age`
//! 1.3 or later, and the other way round with keys from `age-keygen -pq`.
//!
//! The key is a one-line secret (`AGE-SECRET-KEY-PQ-1…`) kept in a file
//! next to the settings; its public half (`age1pq1…`) is what a file is
//! encrypted to. Whoever loses the key loses the files encrypted to it.
//!
//! A file can instead be encrypted with a password (age's scrypt mode):
//! the password is stretched by scrypt, tuned to about a second of work,
//! into a 256-bit key, and the text is again ChaCha20-Poly1305. With no
//! public key involved there is nothing for a quantum computer to break
//! but the password itself, so a long one matters more than anything.
//!
//! [`is_age`] is always here, so a build without the `encryption` feature
//! can still tell an encrypted file from a damaged one.

use std::fmt;
use std::io;
use std::path::{Path, PathBuf};

/// The first line of every age file.
const HEADER: &[u8] = b"age-encryption.org/v1\n";

/// Whether `bytes` (a file's start is enough) is an age file.
pub fn is_age(bytes: &[u8]) -> bool {
    bytes.starts_with(HEADER)
}

/// Whether `path` is named like an age file (`.age`, any case), which
/// a plain file saved there becomes.
pub fn is_age_name(path: &Path) -> bool {
    path.extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("age"))
}

/// `path` named as an age file: as is if it already is one (see
/// [`is_age_name`]), else with `.age` added, as in `notes.txt.age`.
pub fn with_age_name(path: &Path) -> PathBuf {
    if is_age_name(path) {
        return path.to_path_buf();
    }
    let mut name = path.as_os_str().to_owned();
    name.push(".age");
    PathBuf::from(name)
}

/// Where the key lives: `key.txt` next to the settings file.
pub fn key_path(settings: &Path) -> PathBuf {
    settings.with_file_name("key.txt")
}

/// Why encrypting or decrypting failed. It travels inside an
/// [`io::Error`] (kind `InvalidData`); [`CryptError::of`] gets it back.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CryptError {
    /// The file was not encrypted to this key.
    WrongKey,
    /// The file is encrypted with a password, and none was given.
    NeedsPassword,
    /// The password given does not open the file.
    WrongPassword,
    /// The file is not a valid age file, or it was changed or cut.
    Damaged,
    /// The decrypted text is not UTF-8.
    NotUtf8,
    /// A public key to encrypt to is not an `age1pq1…` key.
    BadRecipient,
    /// The key file holds no usable `AGE-SECRET-KEY-PQ-1…` line.
    BadKey,
    /// There is no key file (or no place for one) to open the file with.
    NoKey,
    /// This build has no encryption (the `encryption` feature is off).
    Unsupported,
}

impl CryptError {
    /// The reason inside `error`, if it came from here.
    pub fn of(error: &io::Error) -> Option<Self> {
        error.get_ref()?.downcast_ref::<Self>().copied()
    }
}

impl fmt::Display for CryptError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::WrongKey => "the file was not encrypted to this key",
            Self::NeedsPassword => "the file needs a password",
            Self::WrongPassword => "wrong password",
            Self::Damaged => "the encrypted file is damaged",
            Self::NotUtf8 => "the decrypted text is not UTF-8",
            Self::BadRecipient => "not a post-quantum age public key",
            Self::BadKey => "no post-quantum age key found",
            Self::NoKey => "there is no key to open it with",
            Self::Unsupported => "this build can't open encrypted files",
        })
    }
}

impl std::error::Error for CryptError {}

impl From<CryptError> for io::Error {
    fn from(error: CryptError) -> Self {
        io::Error::new(io::ErrorKind::InvalidData, error)
    }
}

/// The key, read from its file when first needed and kept from then on.
/// A front end makes one at start with [`key_path`].
pub struct Keys {
    path: Option<PathBuf>,
    #[cfg(feature = "encryption")]
    key: Option<Key>,
}

impl Keys {
    /// Keys from the file at `path`; `None` where there is no place for
    /// one (no settings folder), so encrypted files can't be opened.
    pub fn new(path: Option<PathBuf>) -> Self {
        Self {
            path,
            #[cfg(feature = "encryption")]
            key: None,
        }
    }

    /// Where the key file is (or would be).
    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    /// The key, read from its file the first time. No file gives
    /// [`CryptError::NoKey`].
    #[cfg(feature = "encryption")]
    pub fn key(&mut self) -> io::Result<&Key> {
        if self.key.is_none() {
            let path = self.path.as_deref().ok_or(CryptError::NoKey)?;
            let key = Key::load(path).map_err(|e| match e.kind() {
                io::ErrorKind::NotFound => CryptError::NoKey.into(),
                _ => e,
            })?;
            self.key = Some(key);
        }
        Ok(self.key.as_ref().expect("just loaded"))
    }

    /// The key, made and saved first if there is none yet; `true` when it
    /// was just made, so the user can be told to keep a copy.
    #[cfg(feature = "encryption")]
    pub fn key_or_create(&mut self) -> io::Result<(&Key, bool)> {
        let missing = match self.key() {
            Ok(_) => false,
            Err(e) if CryptError::of(&e) == Some(CryptError::NoKey) => true,
            Err(e) => return Err(e),
        };
        let created = match (&self.path, missing) {
            (Some(path), true) => {
                let key = Key::generate();
                key.save_new(path)?;
                self.key = Some(key);
                true
            }
            (None, true) => return Err(CryptError::NoKey.into()),
            _ => false,
        };
        Ok((self.key.as_ref().expect("loaded or made"), created))
    }
}

/// What restoring a key did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Restored {
    /// There was no key: this one is it now.
    Installed,
    /// It already was the key; nothing changed.
    Same,
    /// It replaced another key, which was kept at this path.
    Replaced(PathBuf),
}

#[cfg(feature = "encryption")]
impl Keys {
    /// Whether there is a key (its file can be read).
    pub fn exists(&mut self) -> bool {
        self.key().is_ok()
    }

    /// Writes a copy of the key file to `to`, encrypted with `password`
    /// (age's scrypt mode, so `age -d` opens it too), replacing `to`
    /// whole or not at all. No key gives [`CryptError::NoKey`].
    pub fn back_up(&mut self, to: &Path, password: &Password) -> io::Result<()> {
        self.key()?;
        let path = self.path.as_deref().ok_or(CryptError::NoKey)?;
        let text = std::fs::read_to_string(path)?;
        let bytes = encrypt_with_password(&text, password)?;
        crate::buffer::write_replacing(to, &bytes)
    }

    /// Makes the key in `from` this one: a backup made by
    /// [`Keys::back_up`] (opened with `password`; none gives
    /// [`CryptError::NeedsPassword`]) or a plain key file, as from
    /// `age-keygen -pq`. Anything else is [`CryptError::BadKey`], and
    /// nothing changes. A different key already here fails with
    /// [`io::ErrorKind::AlreadyExists`] unless `replace`, which keeps it
    /// as `key-old.txt` (`key-old-2.txt`, …) beside it.
    pub fn restore(
        &mut self,
        from: &Path,
        password: Option<&Password>,
        replace: bool,
    ) -> io::Result<Restored> {
        let path = self.path.clone().ok_or(CryptError::NoKey)?;
        let bytes = std::fs::read(from)?;
        let text = if is_age(&bytes) {
            if !is_password_file(&bytes) {
                return Err(CryptError::BadKey.into());
            }
            let password = password.ok_or(CryptError::NeedsPassword)?;
            decrypt_with_password(&bytes, password)?
        } else {
            String::from_utf8(bytes).map_err(|_| CryptError::BadKey)?
        };
        let key = Key::parse(&text)?;
        let current = match self.key() {
            Ok(current) => Some(current.public()),
            Err(e) if CryptError::of(&e) == Some(CryptError::NoKey) => None,
            // An unreadable key file: replaced like a different key.
            Err(_) => Some(String::new()),
        };
        let restored = match current {
            Some(public) if public == key.public() => return Ok(Restored::Same),
            Some(_) if !replace => return Err(io::ErrorKind::AlreadyExists.into()),
            Some(_) => {
                let old = old_key_path(&path);
                std::fs::rename(&path, &old)?;
                if let Err(e) = key.save_new(&path) {
                    let _ = std::fs::rename(&old, &path);
                    return Err(e);
                }
                Restored::Replaced(old)
            }
            None => {
                key.save_new(&path)?;
                Restored::Installed
            }
        };
        self.key = Some(key);
        Ok(restored)
    }
}

/// A free name beside the key file `path` to keep a replaced key:
/// `key-old.txt`, else `key-old-2.txt`, and so on.
#[cfg(feature = "encryption")]
fn old_key_path(path: &Path) -> PathBuf {
    (1..)
        .map(|n| {
            let name = if n == 1 {
                "key-old.txt".to_string()
            } else {
                format!("key-old-{n}.txt")
            };
            path.with_file_name(name)
        })
        .find(|p| !p.exists())
        .expect("some name is free")
}

/// A password to encrypt a file with, kept for later saves. Its memory is
/// wiped when it is dropped.
#[derive(Clone)]
pub struct Password {
    #[cfg(feature = "encryption")]
    secret: age::secrecy::SecretString,
}

impl Password {
    pub fn new(password: &str) -> Self {
        #[cfg(not(feature = "encryption"))]
        let _ = password;
        Self {
            #[cfg(feature = "encryption")]
            secret: password.into(),
        }
    }
}

impl fmt::Debug for Password {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Password(…)")
    }
}

/// How a buffer is saved encrypted.
#[derive(Clone, Debug)]
pub enum Encryption {
    /// To these public keys (`age1pq1…`).
    Keys(Vec<String>),
    /// With this password.
    Password(Password),
}

#[cfg(feature = "encryption")]
pub use with_age::*;

#[cfg(feature = "encryption")]
mod with_age {
    use std::fs;
    use std::io::{self, Read, Write};
    use std::iter;
    use std::path::Path;

    use age::pq;
    use age::scrypt;
    use age::secrecy::ExposeSecret;

    use super::{CryptError, Encryption, Password};

    /// A post-quantum age key: the secret that opens files, and the
    /// public key they are encrypted to.
    #[derive(Clone)]
    pub struct Key {
        identity: pq::Identity,
    }

    impl Key {
        /// A new random key.
        pub fn generate() -> Self {
            Self {
                identity: pq::Identity::generate(),
            }
        }

        /// The key in a key file's text, as `age-keygen -pq` writes it:
        /// the first `AGE-SECRET-KEY-PQ-1…` line, ignoring `#` comments
        /// and blank lines.
        pub fn parse(text: &str) -> Result<Self, CryptError> {
            text.lines()
                .map(str::trim)
                .filter(|line| !line.is_empty() && !line.starts_with('#'))
                .find_map(|line| line.parse::<pq::Identity>().ok())
                .map(|identity| Self { identity })
                .ok_or(CryptError::BadKey)
        }

        /// Reads the key file at `path`.
        pub fn load(path: &Path) -> io::Result<Self> {
            Ok(Self::parse(&fs::read_to_string(path)?)?)
        }

        /// Writes the key to a new file at `path`, as `age-keygen` does
        /// (the public key in a comment, then the secret), readable only
        /// by its owner on Unix. Never overwrites: an existing file fails
        /// with `AlreadyExists`, so a key in use is never lost.
        pub fn save_new(&self, path: &Path) -> io::Result<()> {
            if let Some(dir) = path.parent() {
                fs::create_dir_all(dir)?;
            }
            let mut options = fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
            let mut file = options.open(path)?;
            let secret = self.identity.to_string();
            let text = format!(
                "# public key: {}\n{}\n",
                self.public(),
                secret.expose_secret()
            );
            file.write_all(text.as_bytes())?;
            file.sync_all()
        }

        /// The public key (`age1pq1…`) that files are encrypted to.
        pub fn public(&self) -> String {
            self.identity.to_public().to_string()
        }
    }

    /// `text` encrypted to each of `recipients` (`age1pq1…` public keys).
    pub fn encrypt(text: &str, recipients: &[String]) -> io::Result<Vec<u8>> {
        let keys = recipients
            .iter()
            .map(|r| r.trim().parse::<pq::Recipient>())
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| CryptError::BadRecipient)?;
        if keys.is_empty() {
            return Err(CryptError::BadRecipient.into());
        }
        let encryptor =
            age::Encryptor::with_recipients(keys.iter().map(|k| k as &dyn age::Recipient))
                .map_err(io::Error::other)?;
        write_encrypted(encryptor, text.as_bytes())
    }

    /// The scrypt work factor for new password files: in tests, a small
    /// one so they run fast; otherwise age's own, about a second here.
    fn work_factor() -> Option<u8> {
        cfg!(test).then_some(10)
    }

    /// `text` encrypted with `password`.
    pub fn encrypt_with_password(text: &str, password: &Password) -> io::Result<Vec<u8>> {
        let mut recipient = scrypt::Recipient::new(password.secret.clone());
        if let Some(log_n) = work_factor() {
            recipient.set_work_factor(log_n);
        }
        let encryptor =
            age::Encryptor::with_recipients(iter::once(&recipient as &dyn age::Recipient))
                .map_err(io::Error::other)?;
        write_encrypted(encryptor, text.as_bytes())
    }

    /// `text` encrypted the way `encryption` says.
    pub fn encrypt_as(text: &str, encryption: &Encryption) -> io::Result<Vec<u8>> {
        match encryption {
            Encryption::Keys(recipients) => encrypt(text, recipients),
            Encryption::Password(password) => encrypt_with_password(text, password),
        }
    }

    /// Any `bytes` (such as an image) encrypted the way `encryption`
    /// says, as [`encrypt_as`] does text.
    pub fn encrypt_bytes_as(bytes: &[u8], encryption: &Encryption) -> io::Result<Vec<u8>> {
        let recipients: Vec<Box<dyn age::Recipient>> = match encryption {
            Encryption::Keys(recipients) => {
                let keys = recipients
                    .iter()
                    .map(|r| r.trim().parse::<pq::Recipient>())
                    .collect::<Result<Vec<_>, _>>()
                    .map_err(|_| CryptError::BadRecipient)?;
                if keys.is_empty() {
                    return Err(CryptError::BadRecipient.into());
                }
                keys.into_iter()
                    .map(|k| Box::new(k) as Box<dyn age::Recipient>)
                    .collect()
            }
            Encryption::Password(password) => {
                let mut recipient = scrypt::Recipient::new(password.secret.clone());
                if let Some(log_n) = work_factor() {
                    recipient.set_work_factor(log_n);
                }
                vec![Box::new(recipient)]
            }
        };
        let encryptor = age::Encryptor::with_recipients(recipients.iter().map(|r| r.as_ref()))
            .map_err(io::Error::other)?;
        write_encrypted(encryptor, bytes)
    }

    fn write_encrypted(encryptor: age::Encryptor, bytes: &[u8]) -> io::Result<Vec<u8>> {
        let mut out = Vec::with_capacity(bytes.len() + 4096);
        let mut writer = encryptor.wrap_output(&mut out)?;
        writer.write_all(bytes)?;
        writer.finish()?;
        Ok(out)
    }

    /// Whether the age file `bytes` is encrypted with a password (rather
    /// than to keys).
    pub fn is_password_file(bytes: &[u8]) -> bool {
        age::Decryptor::new(bytes).is_ok_and(|d| d.is_scrypt())
    }

    /// The text in the age file `bytes`, opened with `key`.
    pub fn decrypt(bytes: &[u8], key: &Key) -> io::Result<String> {
        utf8(decrypt_bytes(bytes, key)?)
    }

    /// What the age file `bytes` holds, opened with `key`: any bytes,
    /// such as an image.
    pub fn decrypt_bytes(bytes: &[u8], key: &Key) -> io::Result<Vec<u8>> {
        let decryptor = age::Decryptor::new(bytes).map_err(|_| CryptError::Damaged)?;
        if decryptor.is_scrypt() {
            return Err(CryptError::NeedsPassword.into());
        }
        let reader = decryptor
            .decrypt(iter::once(&key.identity as &dyn age::Identity))
            .map_err(|e| match e {
                age::DecryptError::NoMatchingKeys => CryptError::WrongKey,
                _ => CryptError::Damaged,
            })?;
        read_plain(reader, bytes.len())
    }

    /// The text in the age file `bytes`, opened with `password`.
    pub fn decrypt_with_password(bytes: &[u8], password: &Password) -> io::Result<String> {
        utf8(decrypt_bytes_with_password(bytes, password)?)
    }

    /// What the age file `bytes` holds, opened with `password`.
    pub fn decrypt_bytes_with_password(bytes: &[u8], password: &Password) -> io::Result<Vec<u8>> {
        let decryptor = age::Decryptor::new(bytes).map_err(|_| CryptError::Damaged)?;
        if !decryptor.is_scrypt() {
            return Err(CryptError::WrongPassword.into());
        }
        let identity = scrypt::Identity::new(password.secret.clone());
        let reader = decryptor
            .decrypt(iter::once(&identity as &dyn age::Identity))
            .map_err(|e| match e {
                age::DecryptError::DecryptionFailed => CryptError::WrongPassword,
                _ => CryptError::Damaged,
            })?;
        read_plain(reader, bytes.len())
    }

    fn read_plain(mut reader: impl Read, size: usize) -> io::Result<Vec<u8>> {
        let mut plain = Vec::with_capacity(size);
        reader
            .read_to_end(&mut plain)
            .map_err(|_| CryptError::Damaged)?;
        Ok(plain)
    }

    fn utf8(plain: Vec<u8>) -> io::Result<String> {
        String::from_utf8(plain).map_err(|_| CryptError::NotUtf8.into())
    }
}

#[cfg(all(test, feature = "encryption"))]
mod tests {
    use super::*;
    use std::io;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aued-crypt-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    /// A key file in a fresh folder, as on a new computer.
    fn keys_in(dir: &Path) -> Keys {
        std::fs::create_dir_all(dir).unwrap();
        Keys::new(Some(dir.join("key.txt")))
    }

    #[test]
    fn a_backed_up_key_comes_back_on_a_new_computer() {
        let dir = temp_dir("backup");
        let mut keys = keys_in(&dir.join("old"));
        let pw = Password::new("caballo verde nube");
        let backup = dir.join("aued-key-backup.age");
        assert_eq!(
            CryptError::of(&keys.back_up(&backup, &pw).unwrap_err()),
            Some(CryptError::NoKey),
            "nothing to back up yet"
        );
        assert!(!keys.exists());
        let public = keys.key_or_create().unwrap().0.public();
        let secret_file = encrypt("secreto", std::slice::from_ref(&public)).unwrap();
        keys.back_up(&backup, &pw).unwrap();
        let bytes = std::fs::read(&backup).unwrap();
        assert!(is_password_file(&bytes), "age's password mode");
        assert!(!String::from_utf8_lossy(&bytes).contains("AGE-SECRET"));

        let mut new = keys_in(&dir.join("new"));
        let restore = |keys: &mut Keys, pw: Option<&Password>| keys.restore(&backup, pw, false);
        assert_eq!(
            CryptError::of(&restore(&mut new, None).unwrap_err()),
            Some(CryptError::NeedsPassword)
        );
        let wrong = Password::new("nope");
        assert_eq!(
            CryptError::of(&restore(&mut new, Some(&wrong)).unwrap_err()),
            Some(CryptError::WrongPassword)
        );
        assert!(!new.exists(), "nothing written on failure");
        assert_eq!(restore(&mut new, Some(&pw)).unwrap(), Restored::Installed);
        assert_eq!(
            decrypt(&secret_file, new.key().unwrap()).unwrap(),
            "secreto"
        );
        assert_eq!(restore(&mut new, Some(&pw)).unwrap(), Restored::Same);
        // And from disk, as the next run reads it.
        let mut again = Keys::new(Some(dir.join("new/key.txt")));
        assert_eq!(again.key().unwrap().public(), public);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn restoring_a_different_key_asks_and_keeps_the_old_one() {
        let dir = temp_dir("replace");
        let mut keys = keys_in(&dir);
        let old_public = keys.key_or_create().unwrap().0.public();
        // A plain key file, as from `age-keygen -pq`.
        let other = Key::generate();
        let plain = dir.join("other.txt");
        other.save_new(&plain).unwrap();

        let e = keys.restore(&plain, None, false).unwrap_err();
        assert_eq!(e.kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(keys.key().unwrap().public(), old_public, "unchanged");
        assert_eq!(
            keys.restore(&plain, None, true).unwrap(),
            Restored::Replaced(dir.join("key-old.txt"))
        );
        assert_eq!(keys.key().unwrap().public(), other.public());
        let kept = Key::load(&dir.join("key-old.txt")).unwrap();
        assert_eq!(kept.public(), old_public);
        // Back again: the first is kept under the next free name.
        let first = dir.join("key-old.txt");
        assert_eq!(
            keys.restore(&first, None, true).unwrap(),
            Restored::Replaced(dir.join("key-old-2.txt"))
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn only_keys_can_be_restored() {
        let dir = temp_dir("not_a_key");
        let mut keys = keys_in(&dir);
        let note = dir.join("note.txt");
        std::fs::write(&note, "just a note").unwrap();
        let bad = |keys: &mut Keys, path: &Path| {
            CryptError::of(
                &keys
                    .restore(path, Some(&Password::new("pw")), false)
                    .unwrap_err(),
            )
        };
        assert_eq!(bad(&mut keys, &note), Some(CryptError::BadKey));
        // A password file holding something else.
        let secret = dir.join("secret.age");
        std::fs::write(
            &secret,
            encrypt_with_password("hola", &Password::new("pw")).unwrap(),
        )
        .unwrap();
        assert_eq!(bad(&mut keys, &secret), Some(CryptError::BadKey));
        // A file encrypted to a key, not a backup.
        let keyed = dir.join("keyed.age");
        std::fs::write(&keyed, encrypt("x", &[Key::generate().public()]).unwrap()).unwrap();
        assert_eq!(bad(&mut keys, &keyed), Some(CryptError::BadKey));
        assert!(!keys.exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn text_survives_a_round_trip() {
        let key = Key::generate();
        let text = "hola, 世界\nsecond line\n";
        let bytes = encrypt(text, &[key.public()]).unwrap();
        assert!(is_age(&bytes));
        assert!(!bytes.windows(4).any(|w| w == b"hola"), "no plain text");
        assert!(
            bytes
                .windows(b"mlkem768x25519".len())
                .any(|w| w == b"mlkem768x25519"),
            "the post-quantum hybrid stanza"
        );
        assert_eq!(decrypt(&bytes, &key).unwrap(), text);
    }

    #[test]
    fn several_recipients_each_open_it() {
        let (a, b) = (Key::generate(), Key::generate());
        let bytes = encrypt("shared", &[a.public(), b.public()]).unwrap();
        assert_eq!(decrypt(&bytes, &a).unwrap(), "shared");
        assert_eq!(decrypt(&bytes, &b).unwrap(), "shared");
    }

    #[test]
    fn failures_say_why() {
        let key = Key::generate();
        let bytes = encrypt("secret", &[key.public()]).unwrap();
        let reason = |r: io::Result<String>| CryptError::of(&r.unwrap_err());

        assert_eq!(
            reason(decrypt(&bytes, &Key::generate())),
            Some(CryptError::WrongKey)
        );
        let mut changed = bytes.clone();
        *changed.last_mut().unwrap() ^= 1;
        assert_eq!(reason(decrypt(&changed, &key)), Some(CryptError::Damaged));
        assert_eq!(
            reason(decrypt(&bytes[..bytes.len() - 5], &key)),
            Some(CryptError::Damaged)
        );
        assert_eq!(
            reason(decrypt(b"plain text", &key)),
            Some(CryptError::Damaged)
        );

        let latin1 = encrypt_bytes(&[0xe9], &key);
        assert_eq!(reason(decrypt(&latin1, &key)), Some(CryptError::NotUtf8));

        let bad = encrypt("x", &["age1notakey".into()]).unwrap_err();
        assert_eq!(CryptError::of(&bad), Some(CryptError::BadRecipient));
        let none = encrypt("x", &[]).unwrap_err();
        assert_eq!(CryptError::of(&none), Some(CryptError::BadRecipient));
    }

    /// Raw bytes encrypted to `key`, for text that isn't UTF-8.
    fn encrypt_bytes(bytes: &[u8], key: &Key) -> Vec<u8> {
        use std::io::Write;
        let recipient: age::pq::Recipient = key.public().parse().unwrap();
        let encryptor =
            age::Encryptor::with_recipients(std::iter::once(&recipient as &dyn age::Recipient))
                .unwrap();
        let mut out = Vec::new();
        let mut writer = encryptor.wrap_output(&mut out).unwrap();
        writer.write_all(bytes).unwrap();
        writer.finish().unwrap();
        out
    }

    #[test]
    fn the_key_file_is_written_once_and_read_back() {
        let dir = temp_dir("key");
        let path = key_path(&dir.join("settings"));
        assert_eq!(path, dir.join("key.txt"));

        let key = Key::generate();
        key.save_new(&path).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with(&format!("# public key: {}\n", key.public())));
        assert!(text.contains("AGE-SECRET-KEY-PQ-1"));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600);
        }

        let loaded = Key::load(&path).unwrap();
        assert_eq!(loaded.public(), key.public());

        let again = Key::generate().save_new(&path).unwrap_err();
        assert_eq!(again.kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(Key::load(&path).unwrap().public(), key.public(), "kept");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_key_file_from_age_keygen_is_read() {
        let dir = temp_dir("keygen");
        let path = dir.join("key.txt");
        let key = Key::generate();
        key.save_new(&path).unwrap();
        let saved = std::fs::read_to_string(&path).unwrap();
        let secret = saved.lines().last().unwrap();
        std::fs::remove_dir_all(&dir).unwrap();

        let text = format!(
            "# created: 2026-12-13T10:00:00Z\n# public key: {}\n\n  {secret}  \n",
            key.public()
        );
        assert_eq!(Key::parse(&text).unwrap().public(), key.public());
        assert_eq!(
            Key::parse("# nothing\nAGE-SECRET-KEY-1ABC\n").err(),
            Some(CryptError::BadKey)
        );
    }

    #[test]
    fn a_password_opens_what_it_encrypted() {
        let password = Password::new("correct horse battery staple");
        let text = "hola, 世界\n";
        let bytes = encrypt_with_password(text, &password).unwrap();
        assert!(is_age(&bytes));
        assert!(is_password_file(&bytes));
        assert!(!bytes.windows(4).any(|w| w == b"hola"), "no plain text");
        assert_eq!(decrypt_with_password(&bytes, &password).unwrap(), text);
        let same = encrypt_as(text, &Encryption::Password(password.clone())).unwrap();
        assert_ne!(same, bytes, "a fresh salt and file key each time");
        assert_eq!(decrypt_with_password(&same, &password).unwrap(), text);

        let reason = |r: io::Result<String>| CryptError::of(&r.unwrap_err());
        assert_eq!(
            reason(decrypt_with_password(&bytes, &Password::new("wrong"))),
            Some(CryptError::WrongPassword)
        );
        assert_eq!(
            reason(decrypt(&bytes, &Key::generate())),
            Some(CryptError::NeedsPassword)
        );
        let mut changed = bytes.clone();
        *changed.last_mut().unwrap() ^= 1;
        assert_eq!(
            reason(decrypt_with_password(&changed, &password)),
            Some(CryptError::Damaged)
        );

        // A file encrypted to a key is not a password file.
        let key = Key::generate();
        let keyed = encrypt_as(text, &Encryption::Keys(vec![key.public()])).unwrap();
        assert!(!is_password_file(&keyed));
        assert!(!is_password_file(b"plain"));
        assert_eq!(
            reason(decrypt_with_password(&keyed, &password)),
            Some(CryptError::WrongPassword)
        );
        assert_eq!(format!("{password:?}"), "Password(…)", "never printed");
    }

    #[test]
    fn age_names_are_recognized_in_any_case() {
        assert!(is_age_name(Path::new("notes.txt.age")));
        assert!(is_age_name(Path::new("/a/B.AGE")));
        assert!(!is_age_name(Path::new("age")));
        assert!(!is_age_name(Path::new("notes.age.txt")));
    }

    #[test]
    fn with_age_name_adds_the_extension_once() {
        let named = |p: &str| with_age_name(Path::new(p));
        assert_eq!(named("/a/notes.txt"), Path::new("/a/notes.txt.age"));
        assert_eq!(named("/a/notes"), Path::new("/a/notes.age"));
        assert_eq!(named("/a/B.AGE"), Path::new("/a/B.AGE"));
        assert_eq!(named("age"), Path::new("age.age"));
    }

    #[test]
    fn the_age_header_is_recognized() {
        assert!(is_age(b"age-encryption.org/v1\n-> mlkem768x25519"));
        assert!(!is_age(b"age-encryption.org/v1"), "the whole first line");
        assert!(!is_age(b"hello"));
        assert!(!is_age(b""));
    }
}
