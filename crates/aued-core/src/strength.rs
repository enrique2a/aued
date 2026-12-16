//! How hard a new password would be to guess: a rough estimate, as a
//! guide (weak, fair or strong) and never a guarantee. A file saved with
//! a password can be attacked offline, with no limit on tries, so a weak
//! one is worth a warning.
//!
//! The estimate is the password's length in "effective" characters
//! (repeats, sequences and keyboard runs count for little) times the bits
//! of the kinds of characters it uses, after ruling out very common
//! passwords and anything under ten characters.

/// How strong a password is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Strength {
    Weak,
    Fair,
    Strong,
}

/// Why a password is weak.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Weakness {
    /// Under ten characters (a Chinese character counts as two).
    Short,
    /// One of the most used passwords, or a small change of one.
    Common,
    /// Mostly repeats, sequences or keyboard runs (`aaaa`, `1234`,
    /// `qwerty`).
    Predictable,
    /// Long enough, but too few kinds of characters for its length.
    Simple,
}

/// A password's strength and, when weak, the main reason.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rating {
    pub strength: Strength,
    pub weakness: Option<Weakness>,
}

/// The shortest a fair password can be, in columns (a Chinese character
/// counts as two).
const MIN_LENGTH: usize = 10;
/// Estimated bits up to which a password is weak, and up to which fair.
const WEAK_BITS: f64 = 45.0;
const FAIR_BITS: f64 = 65.0;

/// Rates `password`.
pub fn rate(password: &str) -> Rating {
    let weak = |why| Rating {
        strength: Strength::Weak,
        weakness: Some(why),
    };
    let chars: Vec<char> = password.chars().collect();
    let columns: usize = chars.iter().map(|&c| if is_cjk(c) { 2 } else { 1 }).sum();
    if is_common(password) {
        return weak(Weakness::Common);
    }
    if columns < MIN_LENGTH {
        return weak(Weakness::Short);
    }
    let effective = effective_length(&chars);
    let bits = effective * pool_bits(&chars);
    if bits <= WEAK_BITS {
        // Mostly patterns, or just too plain for its length.
        let why = if effective < chars.len() as f64 * 0.6 {
            Weakness::Predictable
        } else {
            Weakness::Simple
        };
        return weak(why);
    }
    let strength = if bits <= FAIR_BITS {
        Strength::Fair
    } else {
        Strength::Strong
    };
    Rating {
        strength,
        weakness: None,
    }
}

/// Bits per character for the kinds of characters used: a guesser has to
/// try every kind present.
fn pool_bits(chars: &[char]) -> f64 {
    let has = |f: fn(&char) -> bool| chars.iter().any(f);
    let mut pool: f64 = 0.0;
    if has(char::is_ascii_lowercase) {
        pool += 26.0;
    }
    if has(char::is_ascii_uppercase) {
        pool += 26.0;
    }
    if has(char::is_ascii_digit) {
        pool += 10.0;
    }
    if has(|c| c.is_ascii_punctuation()) {
        pool += 33.0;
    }
    if has(|c| *c == ' ') {
        pool += 1.0;
    }
    if has(|c| is_cjk(*c)) {
        // The few thousand characters in everyday use.
        pool += 3000.0;
    }
    if has(|c| !c.is_ascii() && !is_cjk(*c)) {
        // Accented and other letters.
        pool += 50.0;
    }
    f64::log2(pool.max(2.0))
}

/// The length counting repeats, sequences (`abcd`, `4321`) and keyboard
/// runs (`qwer`) as little, a repeated block (`abcabc`) once, and a year
/// at the end (`1990`) as a single character.
fn effective_length(chars: &[char]) -> f64 {
    let chars = without_repeated_block(chars);
    let lower: Vec<char> = chars
        .iter()
        .map(|c| c.to_lowercase().next().unwrap_or(*c))
        .collect();
    let mut count: f64 = 0.0;
    for (i, &c) in lower.iter().enumerate() {
        let follows = i > 0 && {
            let prev = lower[i - 1];
            prev == c
                || (c as i64 - prev as i64).abs() == 1 && same_kind(prev, c)
                || adjacent_keys(prev, c)
        };
        // A run's characters add little: a guesser tries those first.
        count += if follows { 0.25 } else { 1.0 };
    }
    let n = lower.len();
    if n >= 4 {
        let tail: String = lower[n - 4..].iter().collect();
        if is_year(&tail) {
            count -= 3.0;
        }
    }
    count.max(1.0)
}

/// The block a password repeats (`abcabcabc` → `abc`), else it all.
fn without_repeated_block(chars: &[char]) -> &[char] {
    let n = chars.len();
    for size in 1..=n / 2 {
        if n.is_multiple_of(size) && chars.chunks(size).all(|block| block == &chars[..size]) {
            return &chars[..size];
        }
    }
    chars
}

fn same_kind(a: char, b: char) -> bool {
    a.is_ascii_digit() && b.is_ascii_digit() || a.is_ascii_alphabetic() && b.is_ascii_alphabetic()
}

/// Whether `a` and `b` are side by side on a keyboard row.
fn adjacent_keys(a: char, b: char) -> bool {
    const ROWS: [&str; 4] = ["1234567890", "qwertyuiop", "asdfghjklñ", "zxcvbnm"];
    ROWS.iter().any(|row| {
        let keys: Vec<char> = row.chars().collect();
        keys.windows(2)
            .any(|w| (w[0], w[1]) == (a, b) || (w[1], w[0]) == (a, b))
    })
}

fn is_year(s: &str) -> bool {
    s.len() == 4
        && (s.starts_with("19") || s.starts_with("20"))
        && s.chars().all(|c| c.is_ascii_digit())
}

fn is_cjk(c: char) -> bool {
    matches!(c as u32, 0x2E80..=0x9FFF | 0xAC00..=0xD7AF | 0xF900..=0xFAFF | 0x20000..=0x2FFFF)
}

/// Whether `password` is one of the most used ones, ignoring case,
/// accents, look-alike digits (`p4ssw0rd`) and digits or symbols added
/// at either end (`Password1!`).
fn is_common(password: &str) -> bool {
    let lower = password.to_lowercase();
    if COMMON.contains(&lower.as_str()) {
        return true;
    }
    let core =
        lower.trim_matches(|c: char| c.is_ascii_digit() || c.is_ascii_punctuation() || c == ' ');
    if core.is_empty() {
        // Only digits and symbols: the common ones are in the list.
        return false;
    }
    let plain: String = core.chars().map(plain_letter).collect();
    COMMON.contains(&core) || COMMON.contains(&plain.as_str())
}

/// A letter without its accent, and a look-alike digit or symbol as the
/// letter it stands for.
fn plain_letter(c: char) -> char {
    match c {
        'á' | 'à' | 'ä' | 'â' | '4' | '@' => 'a',
        'é' | 'è' | 'ë' | 'ê' | '3' => 'e',
        'í' | 'ì' | 'ï' | 'î' | '1' | '!' => 'i',
        'ó' | 'ò' | 'ö' | 'ô' | '0' => 'o',
        'ú' | 'ù' | 'ü' | 'û' => 'u',
        'ñ' => 'n',
        '5' | '$' => 's',
        '7' => 't',
        c => c,
    }
}

/// Some of the most used passwords, lowercase and without accents
/// (English, Spanish and Chinese, in pinyin and in characters).
const COMMON: &[&str] = &[
    // Digits and keyboard runs.
    "123456",
    "1234567",
    "12345678",
    "123456789",
    "1234567890",
    "0123456789",
    "12345",
    "1234",
    "111111",
    "000000",
    "123123",
    "123321",
    "654321",
    "666666",
    "888888",
    "112233",
    "121212",
    "11111111",
    "00000000",
    "987654321",
    "147258369",
    "159753",
    "123qwe",
    "1q2w3e4r",
    "1q2w3e",
    "qwerty",
    "qwertyuiop",
    "qwerty123",
    "asdfgh",
    "asdfghjkl",
    "zxcvbnm",
    "qazwsx",
    "1qaz2wsx",
    "abc123",
    "abcdef",
    "abcdefg",
    "abcd1234",
    "aaaaaa",
    "a1b2c3",
    // English.
    "password",
    "passw0rd",
    "letmein",
    "welcome",
    "iloveyou",
    "admin",
    "administrator",
    "login",
    "monkey",
    "dragon",
    "master",
    "football",
    "baseball",
    "soccer",
    "sunshine",
    "princess",
    "shadow",
    "superman",
    "batman",
    "trustno1",
    "freedom",
    "whatever",
    "starwars",
    "michael",
    "jennifer",
    "jordan",
    "hunter",
    "ranger",
    "buster",
    "charlie",
    "pepper",
    "ginger",
    "summer",
    "winter",
    "flower",
    "hello",
    "secret",
    "computer",
    "internet",
    "cookie",
    "chocolate",
    "loveme",
    "lovely",
    "babygirl",
    "angel",
    "family",
    "friends",
    "matrix",
    "mustang",
    "harley",
    "killer",
    "access",
    "default",
    "changeme",
    "guest",
    "root",
    "test",
    "testing",
    "qwertyui",
    "liverpool",
    "chelsea",
    "arsenal",
    "tigger",
    "maggie",
    "jessica",
    "ashley",
    "daniel",
    "thomas",
    "robert",
    "andrew",
    "joshua",
    // Spanish.
    "contrasena",
    "clave",
    "miclave",
    "micontrasena",
    "hola",
    "holahola",
    "teamo",
    "tequiero",
    "amor",
    "amormio",
    "miamor",
    "corazon",
    "princesa",
    "mariposa",
    "estrella",
    "futbol",
    "barcelona",
    "realmadrid",
    "madrid",
    "america",
    "chivas",
    "boca",
    "river",
    "mexico",
    "argentina",
    "colombia",
    "espana",
    "peru",
    "chile",
    "venezuela",
    "familia",
    "dios",
    "jesus",
    "cristo",
    "angel",
    "angelito",
    "carlos",
    "maria",
    "jose",
    "juan",
    "alejandro",
    "daniela",
    "sofia",
    "valentina",
    "camila",
    "fernando",
    "gabriel",
    "diego",
    "pepito",
    "bonita",
    "hermosa",
    "chiquita",
    "tesoro",
    "secreto",
    "contrasenia",
    "usuario",
    "administrador",
    "bienvenido",
    "naranja",
    "manzana",
    "perro",
    "gato",
    "pokemon",
    "superman",
    // Chinese.
    "woaini",
    "woaini1314",
    "wodemima",
    "mima",
    "nihao",
    "wangyang",
    "zhang",
    "wang",
    "li",
    "liu",
    "chen",
    "yang",
    "huang",
    "zhao",
    "zhou",
    "aini",
    "aini1314",
    "5201314",
    "1314520",
    "521521",
    "zxczxc",
    "qq123456",
    "qwe123",
    "密码",
    "我爱你",
    "你好",
    "我的密码",
    "爱你一生",
];

#[cfg(test)]
mod tests {
    use super::*;

    fn strength(p: &str) -> Strength {
        rate(p).strength
    }

    fn weakness(p: &str) -> Option<Weakness> {
        rate(p).weakness
    }

    #[test]
    fn common_passwords_are_weak_even_dressed_up() {
        for p in [
            "123456",
            "password",
            "contraseña",
            "Contraseña1",
            "P4ssw0rd!",
            "qwertyuiop",
            "woaini1314",
            "我爱你",
            "Barcelona2024",
        ] {
            assert_eq!(weakness(p), Some(Weakness::Common), "{p}");
        }
    }

    #[test]
    fn short_ones_are_weak() {
        assert_eq!(weakness("x7#Kq9!m"), Some(Weakness::Short));
        assert_eq!(weakness("Zq8#pL2"), Some(Weakness::Short));
        // A common name with a year: common comes first.
        assert_eq!(weakness("maria1990"), Some(Weakness::Common));
        // Four Chinese characters: eight columns.
        assert_eq!(weakness("山水花鸟"), Some(Weakness::Short));
    }

    #[test]
    fn patterns_count_for_little() {
        assert_eq!(weakness("aaaaaaaaaaaa"), Some(Weakness::Predictable));
        assert_eq!(weakness("abcdefghijklmn"), Some(Weakness::Predictable));
        assert_eq!(weakness("asdfasdfasdf"), Some(Weakness::Predictable));
        assert_eq!(weakness("9876543210987"), Some(Weakness::Predictable));
    }

    #[test]
    fn plain_ones_need_more_length() {
        // Ten lowercase letters: about 47 bits, fair; digits only, weak.
        assert_eq!(weakness("3810572946"), Some(Weakness::Simple));
        assert_eq!(strength("kmphvdzgbj"), Strength::Fair);
    }

    #[test]
    fn long_and_varied_ones_are_strong() {
        assert_eq!(strength("x7#Kq9!mPz2w"), Strength::Strong);
        assert_eq!(strength("caballo verde nube lámpara río"), Strength::Strong);
        assert_eq!(strength("correct horse battery staple"), Strength::Strong);
        assert_eq!(strength("山水花鸟云雨"), Strength::Strong);
        assert_eq!(rate("x7#Kq9!mPz2w").weakness, None);
    }

    #[test]
    fn a_year_at_the_end_adds_little() {
        let with = effective_length(&"gatonegro1990".chars().collect::<Vec<_>>());
        let without = effective_length(&"gatonegro".chars().collect::<Vec<_>>());
        assert!(with - without < 2.0, "{with} vs {without}");
    }
}
