//! Find in all tabs: the matches of a text in every open document.

use super::Workspace;

/// The most matches [`Workspace::find_in_tabs`] lists.
pub const MAX_TAB_MATCHES: usize = 5000;

/// How much of its line a match shows before it and in all, in chars.
const BEFORE: usize = 40;
const SHOWN: usize = 240;

/// A match in one of the tabs, with enough of its line to show it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TabMatch {
    /// The id of its tab.
    pub tab: u64,
    /// Its line, 0-based.
    pub line: usize,
    /// Its chars in the document, `[start, end)`.
    pub start: usize,
    pub end: usize,
    /// Its line without the indent, on one line; of a long line, the part
    /// around the match, with `…` where it was cut.
    pub text: String,
    /// The match's chars in `text`, `[from, to)`.
    pub from: usize,
    pub to: usize,
}

/// What [`Workspace::find_in_tabs`] found, in the order of the tabs.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TabMatches {
    pub matches: Vec<TabMatch>,
    /// Whether there are more than the [`MAX_TAB_MATCHES`] listed.
    pub more: bool,
}

impl Workspace {
    /// Every match of `query` in every tab, as [`crate::Buffer::find_all`]
    /// finds them in one: ignoring case and accents. A document in
    /// several groups is searched once.
    pub fn find_in_tabs(&self, query: &str) -> TabMatches {
        let mut found = TabMatches::default();
        for (buffer, tab) in self.buffers.iter().zip(&self.tabs) {
            for (start, end) in buffer.find_all(query) {
                if found.matches.len() == MAX_TAB_MATCHES {
                    found.more = true;
                    return found;
                }
                let (line, text, from, to) = buffer.around(start, end, BEFORE, SHOWN);
                found.matches.push(TabMatch {
                    tab: tab.id,
                    line,
                    start,
                    end,
                    text,
                    from,
                    to,
                });
            }
        }
        found
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// (tab id, line, the match as shown) of each match.
    fn shown(found: &TabMatches) -> Vec<(u64, usize, String)> {
        found
            .matches
            .iter()
            .map(|m| {
                let hit = m.text.chars().skip(m.from).take(m.to - m.from);
                (m.tab, m.line, hit.collect())
            })
            .collect()
    }

    #[test]
    fn finds_in_every_tab_in_order_ignoring_case_and_accents() {
        let mut ws = Workspace::new();
        ws.active_mut().insert("uno\n\t  un café, CAFE\r\ndos");
        ws.new_tab();
        ws.active_mut().insert("nada");
        ws.new_tab();
        ws.active_mut().insert("cafe");
        let found = ws.find_in_tabs("cafe");
        assert!(!found.more);
        assert_eq!(
            shown(&found),
            [
                (0, 1, "café".into()),
                (0, 1, "CAFE".into()),
                (2, 0, "cafe".into())
            ]
        );
        let first = &found.matches[0];
        assert_eq!(first.text, "un café, CAFE", "no indent, no line break");
        assert_eq!((first.start, first.end), (10, 14));
        assert!(ws.find_in_tabs("").matches.is_empty());
        assert!(ws.find_in_tabs("zzz").matches.is_empty());
    }

    #[test]
    fn a_document_in_two_groups_is_searched_once() {
        let mut ws = Workspace::new();
        ws.active_mut().insert("uno");
        ws.split_right();
        assert_eq!(ws.find_in_tabs("uno").matches.len(), 1);
    }

    #[test]
    fn a_long_line_is_cut_around_the_match() {
        let mut ws = Workspace::new();
        let long = format!("{}aguja{}", "x".repeat(1000), "y".repeat(1000));
        ws.active_mut().insert(&long);
        let found = ws.find_in_tabs("aguja");
        let m = &found.matches[0];
        assert!(m.text.starts_with("…x") && m.text.ends_with("y…"));
        assert_eq!(m.text.chars().count(), SHOWN + 2);
        assert_eq!(shown(&found), [(0, 0, "aguja".into())]);
    }

    #[test]
    fn spaces_match_in_the_indent_and_control_characters_show_as_spaces() {
        let mut ws = Workspace::new();
        ws.active_mut().insert("   a\tb\n    ");
        let found = ws.find_in_tabs("  ");
        assert!(shown(&found).iter().all(|(_, _, hit)| hit == "  "));
        assert_eq!(ws.find_in_tabs("b").matches[0].text, "a b");
        // A match over a line break shows its first line's part.
        let over = ws.find_in_tabs("b\n ");
        assert_eq!(shown(&over), [(0, 0, "b".into())]);
    }

    #[test]
    fn the_list_stops_at_its_limit_and_says_so() {
        let mut ws = Workspace::new();
        ws.active_mut().insert(&"a\n".repeat(MAX_TAB_MATCHES));
        let found = ws.find_in_tabs("a");
        assert_eq!((found.matches.len(), found.more), (MAX_TAB_MATCHES, false));
        ws.active_mut().insert("a");
        let found = ws.find_in_tabs("a");
        assert_eq!((found.matches.len(), found.more), (MAX_TAB_MATCHES, true));
    }
}
