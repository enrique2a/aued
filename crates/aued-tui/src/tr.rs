//! The console's current language and its texts.
//!
//! Kept per thread: the editor runs on one thread, and tests (which run in
//! parallel threads) each start in English without affecting each other.

use std::cell::RefCell;

use aued_core::i18n::{Lang, Translations};

thread_local! {
    static CURRENT: RefCell<Translations> = RefCell::new(Translations::new(Lang::En));
}

/// Switches the language for all following texts.
pub fn set_lang(lang: Lang) {
    CURRENT.with(|t| *t.borrow_mut() = Translations::new(lang));
}

pub fn lang() -> Lang {
    CURRENT.with(|t| t.borrow().lang())
}

/// The text for `key` in the current language.
pub fn t(key: &str) -> String {
    CURRENT.with(|t| t.borrow().get(key))
}

/// The text for `key` with its `{ $name }` variables filled in.
pub fn tf(key: &str, args: &[(&str, &str)]) -> String {
    CURRENT.with(|t| t.borrow().format(key, args))
}

/// Whether `c` answers "yes" to a (y/n) question: `y` always, and `s`
/// (sí) in Spanish. Elsewhere `s` stays a "no", like any other key, so it
/// can't confirm something by accident.
pub fn is_yes(c: char) -> bool {
    matches!(c, 'y' | 'Y') || (lang() == Lang::Es && matches!(c, 's' | 'S'))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn texts_follow_the_current_language() {
        assert_eq!(t("saved"), "Saved");
        set_lang(Lang::Es);
        assert_eq!(t("saved"), "Guardado");
        assert_eq!(tf("opened", &[("file", "a.txt")]), "Abierto a.txt");
        set_lang(Lang::ZhCn);
        assert_eq!(t("saved"), "已保存");
        set_lang(Lang::En);
    }

    #[test]
    fn s_means_yes_only_in_spanish() {
        assert!(is_yes('y') && is_yes('Y'));
        assert!(!is_yes('s'));
        set_lang(Lang::Es);
        assert!(is_yes('s') && is_yes('S') && is_yes('y'));
        assert!(!is_yes('n'));
        set_lang(Lang::ZhCn);
        assert!(!is_yes('s'));
        set_lang(Lang::En);
    }
}
