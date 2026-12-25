//! How a plain file's text is stored as bytes. A file opens in what it
//! is written in, and is saved back in it, so other programs that expect
//! it still read it:
//!
//! - UTF-8, when the bytes are valid UTF-8 (most files, and every new one);
//! - UTF-16, little- or big-endian, when the file starts with its byte
//!   order mark (Windows Notepad's old "Unicode", PowerShell output);
//! - otherwise Windows-1252, the Western Windows code page (a superset of
//!   Latin-1's printable characters, with `€`, `•`, `“ ”`…), in which any
//!   byte is a character, so such a file always opens, and is saved back
//!   byte for byte.
//!
//! A file with NUL bytes that isn't UTF-16 is taken as binary, not text,
//! and isn't opened. Encrypted files are always UTF-8 inside.

use std::fmt;
use std::io;

/// How a file's text is stored as bytes.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Encoding {
    #[default]
    Utf8,
    Windows1252,
    /// Little-endian, with its byte order mark.
    Utf16Le,
    /// Big-endian, with its byte order mark.
    Utf16Be,
}

impl Encoding {
    /// Its usual name, as shown to the user.
    pub fn name(self) -> &'static str {
        match self {
            Self::Utf8 => "UTF-8",
            Self::Windows1252 => "Windows-1252",
            Self::Utf16Le => "UTF-16 LE",
            Self::Utf16Be => "UTF-16 BE",
        }
    }
}

/// A character that can't be saved in an encoding: the text holds it,
/// and the file would lose it. It travels inside an [`io::Error`] (kind
/// `InvalidData`); [`Unencodable::of`] gets it back.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Unencodable {
    pub encoding: Encoding,
    /// The first such character.
    pub ch: char,
}

impl Unencodable {
    /// The one inside `error`, if it came from here.
    pub fn of(error: &io::Error) -> Option<Self> {
        error.get_ref()?.downcast_ref::<Self>().copied()
    }
}

impl fmt::Display for Unencodable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "{:?} can't be saved in {}",
            self.ch,
            self.encoding.name()
        )
    }
}

impl std::error::Error for Unencodable {}

impl From<Unencodable> for io::Error {
    fn from(error: Unencodable) -> Self {
        io::Error::new(io::ErrorKind::InvalidData, error)
    }
}

/// Windows-1252's characters for bytes 0x80 to 0x9F; the rest are the
/// same number in Unicode (Latin-1). The five bytes it leaves undefined
/// stand for the control characters of the same number, as browsers read
/// them, so any file comes back byte for byte.
const HIGH: [char; 32] = [
    '€', '\u{81}', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u{8d}', 'Ž', '\u{8f}',
    '\u{90}', '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u{9d}', 'ž', 'Ÿ',
];

/// The text of a plain file's `bytes`, and how they store it. Binary
/// data (NUL bytes, not UTF-16) fails with `InvalidData`.
pub fn decode(bytes: Vec<u8>) -> io::Result<(String, Encoding)> {
    let bytes = match String::from_utf8(bytes) {
        Ok(text) => return Ok((text, Encoding::Utf8)),
        Err(e) => e.into_bytes(),
    };
    for (bom, encoding) in [
        ([0xff, 0xfe], Encoding::Utf16Le),
        ([0xfe, 0xff], Encoding::Utf16Be),
    ] {
        if bytes.starts_with(&bom) && bytes.len() % 2 == 0 {
            let units = bytes[2..]
                .as_chunks::<2>()
                .0
                .iter()
                .map(|&pair| match encoding {
                    Encoding::Utf16Le => u16::from_le_bytes(pair),
                    _ => u16::from_be_bytes(pair),
                });
            if let Ok(text) = char::decode_utf16(units).collect::<Result<String, _>>() {
                return Ok((text, encoding));
            }
        }
    }
    if bytes.contains(&0) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "not a text file: it holds binary data",
        ));
    }
    let text = bytes
        .iter()
        .map(|&b| match b {
            0x80..=0x9f => HIGH[usize::from(b - 0x80)],
            _ => char::from(b),
        })
        .collect();
    Ok((text, Encoding::Windows1252))
}

/// `text` stored as `encoding`; a character it can't hold fails with
/// [`Unencodable`], and nothing is lost.
pub fn encode(text: &str, encoding: Encoding) -> Result<Vec<u8>, Unencodable> {
    match encoding {
        Encoding::Utf8 => Ok(text.as_bytes().to_vec()),
        Encoding::Windows1252 => text
            .chars()
            .map(|ch| match u32::from(ch) {
                n @ (0..=0x7f | 0xa0..=0xff) => Ok(n as u8),
                _ => HIGH
                    .iter()
                    .position(|&c| c == ch)
                    .map(|i| 0x80 + i as u8)
                    .ok_or(Unencodable { encoding, ch }),
            })
            .collect(),
        Encoding::Utf16Le | Encoding::Utf16Be => {
            let mut out = Vec::with_capacity(2 + text.len() * 2);
            for unit in std::iter::once(0xfeff).chain(text.encode_utf16()) {
                out.extend_from_slice(&match encoding {
                    Encoding::Utf16Le => unit.to_le_bytes(),
                    _ => unit.to_be_bytes(),
                });
            }
            Ok(out)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Lines as in a MobaXterm session log: its banner's box and bullets
    /// are Windows-1252's `¦` (0xA6) and `•` (0x95).
    const BANNER: &[u8] = b"     \xa6                \x95 MobaXterm Personal Edition v25.3 \x95                \xa6\r\n     \xa6              (X server, SSH client and network tools)              \xa6\r\n";

    #[test]
    fn a_windows_log_opens_as_windows_1252_and_saves_back_the_same() {
        let (text, encoding) = decode(BANNER.to_vec()).unwrap();
        assert_eq!(encoding, Encoding::Windows1252);
        assert!(text.starts_with("     ¦                • MobaXterm Personal Edition v25.3 •"));
        assert!(text.contains("(X server, SSH client and network tools)"));
        assert_eq!(encode(&text, encoding).unwrap(), BANNER, "byte for byte");
    }

    #[test]
    fn every_byte_comes_back_from_windows_1252() {
        let all: Vec<u8> = (1..=255).collect();
        let (text, encoding) = decode(all.clone()).unwrap();
        assert_eq!(encoding, Encoding::Windows1252);
        assert_eq!(encode(&text, encoding).unwrap(), all);
        let (text, _) = decode(b"caf\xe9 \x80 \x93hola\x94 a\xf1o".to_vec()).unwrap();
        assert_eq!(text, "café € “hola” año");
    }

    #[test]
    fn what_windows_1252_cannot_hold_is_refused_not_lost() {
        assert_eq!(
            encode("año 中文", Encoding::Windows1252),
            Err(Unencodable {
                encoding: Encoding::Windows1252,
                ch: '中'
            })
        );
        assert!(encode("ok 🙂", Encoding::Windows1252).is_err());
        let error: io::Error = encode("中", Encoding::Windows1252).unwrap_err().into();
        assert_eq!(Unencodable::of(&error).map(|u| u.ch), Some('中'));
        assert_eq!(error.kind(), io::ErrorKind::InvalidData);
    }

    #[test]
    fn utf_16_with_its_mark_both_ways() {
        let text = "año 中文 🙂\r\n";
        for encoding in [Encoding::Utf16Le, Encoding::Utf16Be] {
            let bytes = encode(text, encoding).unwrap();
            assert_eq!(decode(bytes.clone()).unwrap(), (text.to_string(), encoding));
            assert_eq!(bytes.len(), 2 + text.encode_utf16().count() * 2);
        }
        assert_eq!(&encode("a", Encoding::Utf16Le).unwrap(), b"\xff\xfea\0");
        assert_eq!(&encode("a", Encoding::Utf16Be).unwrap(), b"\xfe\xff\0a");
    }

    #[test]
    fn utf_8_stays_utf_8_and_binary_is_not_text() {
        assert_eq!(
            decode("año 中文".as_bytes().to_vec()).unwrap(),
            ("año 中文".to_string(), Encoding::Utf8)
        );
        let e = decode(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\xff".to_vec()).unwrap_err();
        assert_eq!(e.kind(), io::ErrorKind::InvalidData);
        // A broken UTF-16 file (odd length) is no text either, with NULs.
        assert!(decode(b"\xff\xfea\0b".to_vec()).is_err());
    }
}
