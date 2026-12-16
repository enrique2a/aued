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
        write_encrypted(encryptor, text)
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
        write_encrypted(encryptor, text)
    }

    /// `text` encrypted the way `encryption` says.
    pub fn encrypt_as(text: &str, encryption: &Encryption) -> io::Result<Vec<u8>> {
        match encryption {
            Encryption::Keys(recipients) => encrypt(text, recipients),
            Encryption::Password(password) => encrypt_with_password(text, password),
        }
    }

    fn write_encrypted(encryptor: age::Encryptor, text: &str) -> io::Result<Vec<u8>> {
        let mut out = Vec::with_capacity(text.len() + 4096);
        let mut writer = encryptor.wrap_output(&mut out)?;
        writer.write_all(text.as_bytes())?;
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
        read_text(reader, bytes.len())
    }

    /// The text in the age file `bytes`, opened with `password`.
    pub fn decrypt_with_password(bytes: &[u8], password: &Password) -> io::Result<String> {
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
        read_text(reader, bytes.len())
    }

    fn read_text(mut reader: impl Read, size: usize) -> io::Result<String> {
        let mut plain = Vec::with_capacity(size);
        reader
            .read_to_end(&mut plain)
            .map_err(|_| CryptError::Damaged)?;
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
