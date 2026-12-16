//! Groups (views): the window split into columns of groups, as VS Code
//! and Notepad++ do, each group holding tabs of its own and showing one
//! of them. A document in several groups (a clone) is one document, with
//! one undo history, and a caret for each group.

use super::{Buffer, Caret, TabMeta, View, Workspace};

/// The most columns of groups, side by side.
pub const MAX_COLUMNS: usize = 5;

/// The most groups in a column, one above the other.
pub const MAX_ROWS: usize = 3;

/// Where a new group goes, beside the one it comes from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GroupSide {
    /// In a new column to its right.
    Right,
    /// Below it, in its column.
    Below,
}

impl Workspace {
    // ---------------------------------------------------------- reading

    /// How many groups (views) there are: 1 to `MAX_COLUMNS * MAX_ROWS`.
    pub fn view_count(&self) -> usize {
        self.views.len()
    }

    /// The group being edited, whose tab is the active tab.
    pub fn focused_view(&self) -> usize {
        self.focused
    }

    /// The permanent id of group `view`, which stays the same while other
    /// groups come and go and is never reused, for an interface to keep
    /// its own state per group (such as where it is scrolled).
    pub fn view_id(&self, view: usize) -> Option<u32> {
        self.views.get(view).map(|v| v.id)
    }

    /// The index of the tab `view` shows.
    pub fn view_tab(&self, view: usize) -> Option<usize> {
        self.index_of(self.views.get(view)?.tab)
    }

    /// Where `view` has its cursor, mark and column selection in its tab.
    pub fn view_caret(&self, view: usize) -> Option<Caret> {
        if view == self.focused {
            return Some(self.active().caret());
        }
        let v = self.views.get(view)?;
        let buffer = &self.buffers[self.index_of(v.tab)?];
        // Parked when it lost the focus; failing that, where the tab is.
        Some(buffer.parked(v.id).unwrap_or_else(|| buffer.caret()))
    }

    /// How many groups each column has, left to right. The groups are
    /// numbered column by column, top to bottom in each.
    pub fn columns(&self) -> &[usize] {
        &self.columns
    }

    /// The column and the row of group `view`.
    pub fn group_place(&self, view: usize) -> Option<(usize, usize)> {
        (view < self.views.len()).then(|| self.column_of(view))
    }

    /// The tabs group `view` holds, as indices, in the tab order.
    pub fn group_tabs(&self, view: usize) -> Vec<usize> {
        let Some(v) = self.views.get(view) else {
            return Vec::new();
        };
        let mut tabs: Vec<usize> = v
            .members
            .iter()
            .filter_map(|&id| self.index_of(id))
            .collect();
        tabs.sort_unstable();
        tabs
    }

    /// How many groups hold the tab at `index`: more than one for a
    /// clone, so closing it in one group doesn't close the document.
    pub fn groups_holding(&self, index: usize) -> usize {
        self.id(index).map_or(0, |id| self.holders(id))
    }

    // ------------------------------------------------------- splitting

    /// A new group in a column to the right of the focused one's, showing
    /// the active tab from the same place, and edited from now on. False
    /// if there are [`MAX_COLUMNS`] columns already.
    pub fn split_right(&mut self) -> bool {
        self.clone_to_new_group(self.active, GroupSide::Right)
    }

    /// Like [`Workspace::split_right`], with the new group below the
    /// focused one, in its column. False if that has [`MAX_ROWS`] already.
    pub fn split_down(&mut self) -> bool {
        self.clone_to_new_group(self.active, GroupSide::Below)
    }

    /// Splits one view in two, as [`Workspace::split_right`]; false if the
    /// window is split already.
    pub fn split(&mut self) -> bool {
        self.views.len() == 1 && self.split_right()
    }

    /// Back to one group, the focused one, which takes every tab.
    pub fn unsplit(&mut self) {
        let others: Vec<u32> = self
            .views
            .iter()
            .enumerate()
            .filter(|&(g, _)| g != self.focused)
            .map(|(_, v)| v.id)
            .collect();
        for view in others {
            self.drop_group(view);
        }
    }

    /// Edits in `view` from now on: its tab becomes the active tab, with
    /// its caret. False if there is no such group.
    pub fn focus_view(&mut self, view: usize) -> bool {
        if view >= self.views.len() {
            return false;
        }
        if view == self.focused {
            return true;
        }
        let leaving = self.views[self.focused].id;
        self.buffers[self.active].park(leaving);
        self.focused = view;
        self.take_caret(view);
        self.sync_active();
        true
    }

    /// Shows the tab at `index` in the other view, splitting the window
    /// first if it isn't, and edits there (a tab's "Open in other view").
    pub fn show_in_other_view(&mut self, index: usize) -> bool {
        if index >= self.buffers.len() {
            return false;
        }
        if self.views.len() == 1 {
            self.split_right();
        } else {
            self.focus_view((self.focused + 1) % self.views.len());
        }
        self.switch_to(index)
    }

    // ------------------------------------------------- moving, cloning

    /// The tab at `index` in a new group beside the focused one, as well
    /// as where it is, edited there.
    pub fn clone_to_new_group(&mut self, index: usize, side: GroupSide) -> bool {
        let Some(id) = self.id(index) else {
            return false;
        };
        match self.insert_group(self.focused, side, id) {
            Some(g) => self.focus_view(g),
            None => false,
        }
    }

    /// The tab at `index` also in group `to`, which shows it and is edited
    /// from now on; each group keeps its own caret in it.
    pub fn clone_to_group(&mut self, index: usize, to: usize) -> bool {
        let Some(id) = self.id(index) else {
            return false;
        };
        if !self.focus_view(to) {
            return false;
        }
        self.show(to, id);
        true
    }

    /// Moves the tab at `index` out of group `from` into a new group
    /// beside it, edited there from where `from` had its cursor. `from`
    /// shows its next tab, or goes if that was its only one.
    pub fn move_to_new_group(&mut self, from: usize, index: usize, side: GroupSide) -> bool {
        let Some(id) = self.held(from, index) else {
            return false;
        };
        let leaving = self.views[from].id;
        let Some(g) = self.insert_group(from, side, id) else {
            return false;
        };
        self.focus_view(g);
        self.buffers[self.active].unpark(leaving);
        self.leave(leaving, id);
        true
    }

    /// Moves the tab at `index` out of group `from` into group `to`, which
    /// shows it and is edited from now on, from where `from` had its
    /// cursor (unless `to` had the tab already). `from` shows its next
    /// tab, or goes if that was its only one.
    pub fn move_to_group(&mut self, from: usize, index: usize, to: usize) -> bool {
        let Some(id) = self.held(from, index) else {
            return false;
        };
        if to >= self.views.len() || to == from {
            return false;
        }
        let leaving = self.views[from].id;
        let had = self.views[to].members.contains(&id);
        self.focus_view(to);
        self.show(to, id);
        if !had {
            self.buffers[self.active].unpark(leaving);
        }
        self.leave(leaving, id);
        true
    }

    /// Closes the tab at `index` in group `view`. A clone only leaves the
    /// group, the document staying open in the others; the last one
    /// closes the document (see [`Workspace::close`]). The group shows
    /// its next tab, or goes if that was its only one. True if the
    /// document closed.
    pub fn close_in_group(&mut self, view: usize, index: usize) -> bool {
        let Some(id) = self.held(view, index) else {
            return false;
        };
        if self.holders(id) > 1 {
            self.leave(self.views[view].id, id);
            false
        } else {
            self.remove_document(index);
            true
        }
    }

    // --------------------------------------------------------- inside

    /// How many groups hold the tab with `id`.
    pub(super) fn holders(&self, id: u64) -> usize {
        self.views
            .iter()
            .filter(|v| v.members.contains(&id))
            .count()
    }

    /// The id of the tab at `index` if group `view` holds it.
    fn held(&self, view: usize, index: usize) -> Option<u64> {
        let id = self.id(index)?;
        self.views.get(view)?.members.contains(&id).then_some(id)
    }

    fn column_of(&self, view: usize) -> (usize, usize) {
        let mut first = 0;
        for (column, &rows) in self.columns.iter().enumerate() {
            if view < first + rows {
                return (column, view - first);
            }
            first += rows;
        }
        (self.columns.len() - 1, 0)
    }

    fn sync_active(&mut self) {
        if let Some(index) = self.index_of(self.views[self.focused].tab) {
            self.active = index;
        }
    }

    /// The focused group `view` edits with its own caret in its tab, if it
    /// had one there.
    fn take_caret(&mut self, view: usize) {
        let View { id, tab, .. } = self.views[view];
        if let Some(index) = self.index_of(tab) {
            self.buffers[index].unpark(id);
        }
    }

    /// Group `view` shows the tab with `id`, taking it in if it wasn't
    /// there. The focused group keeps its caret in the tab it leaves, and
    /// takes back the one it had in this tab.
    pub(super) fn show(&mut self, view: usize, id: u64) {
        let v = &mut self.views[view];
        if !v.members.contains(&id) {
            v.members.push(id);
        }
        let (group, before) = (v.id, v.tab);
        v.tab = id;
        if view == self.focused && before != id {
            if let Some(index) = self.index_of(before) {
                self.buffers[index].park(group);
            }
            self.take_caret(view);
        }
        self.sync_active();
    }

    /// The tab group `view` shows after the one at `at` goes: the next it
    /// holds, else the one before.
    fn neighbor(&self, view: usize, at: usize) -> Option<u64> {
        let tabs = self.group_tabs(view);
        let index = tabs.iter().find(|&&i| i >= at).or(tabs.last())?;
        Some(self.tabs[*index].id)
    }

    /// A new group holding and showing the tab with `id`, beside group
    /// `beside`; where it went, or none if there is no room.
    fn insert_group(&mut self, beside: usize, side: GroupSide, id: u64) -> Option<usize> {
        let (column, _) = self.column_of(beside);
        let g = match side {
            GroupSide::Right => {
                if self.columns.len() >= MAX_COLUMNS {
                    return None;
                }
                let g = self.columns[..=column].iter().sum();
                self.columns.insert(column + 1, 1);
                g
            }
            GroupSide::Below => {
                if self.columns[column] >= MAX_ROWS {
                    return None;
                }
                self.columns[column] += 1;
                beside + 1
            }
        };
        let view = self.next_view;
        self.next_view += 1;
        self.views.insert(
            g,
            View {
                id: view,
                tab: id,
                members: vec![id],
            },
        );
        if g <= self.focused {
            self.focused += 1;
        }
        Some(g)
    }

    /// The tab with `id` leaves the group with id `view`, staying open:
    /// the group shows its next tab, or goes if it has none left.
    fn leave(&mut self, view: u32, id: u64) {
        let Some(g) = self.views.iter().position(|v| v.id == view) else {
            return;
        };
        self.views[g].members.retain(|&m| m != id);
        if self.views[g].tab != id {
            return;
        }
        let at = self.index_of(id).unwrap_or(0);
        match self.neighbor(g, at) {
            Some(next) => self.show(g, next),
            None => self.drop_group(view),
        }
    }

    /// Removes the group with id `view` (never the only one) and what the
    /// documents kept for it. Its tabs in no other group join the focused
    /// group; if it was the focused one, the group before it (or after,
    /// for the first) takes the focus.
    pub(super) fn drop_group(&mut self, view: u32) {
        let Some(g) = self.views.iter().position(|v| v.id == view) else {
            return;
        };
        if self.views.len() == 1 {
            return;
        }
        let (column, _) = self.column_of(g);
        let gone = self.views.remove(g);
        self.columns[column] -= 1;
        if self.columns[column] == 0 {
            self.columns.remove(column);
        }
        for buffer in &mut self.buffers {
            buffer.forget(view);
        }
        if g < self.focused {
            self.focused -= 1;
        } else if g == self.focused {
            self.focused = g.saturating_sub(1);
            self.take_caret(self.focused);
        }
        for id in gone.members {
            if self.holders(id) == 0 {
                self.views[self.focused].members.push(id);
            }
        }
        self.sync_active();
    }

    /// Removes the document at `index` from the workspace and from every
    /// group: a group showing it shows its next tab (or the one before),
    /// and one left with none goes. The last document gives way to a fresh
    /// empty one.
    pub(super) fn remove_document(&mut self, index: usize) {
        let id = self.tabs[index].id;
        self.buffers.remove(index);
        self.tabs.remove(index);
        for v in &mut self.views {
            v.members.retain(|&m| m != id);
        }
        if self.buffers.is_empty() {
            let fresh = self.fresh_id();
            self.buffers.push(Buffer::new());
            self.tabs.push(TabMeta::new(fresh));
            self.views[self.focused].members.push(fresh);
        }
        let mut empty = Vec::new();
        for g in 0..self.views.len() {
            if self.views[g].tab != id {
                continue;
            }
            match self.neighbor(g, index) {
                Some(next) => {
                    self.views[g].tab = next;
                    if g == self.focused {
                        self.take_caret(g);
                    }
                }
                None => empty.push(self.views[g].id),
            }
        }
        for view in empty {
            self.drop_group(view);
        }
        self.sync_active();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Tabs with texts "0", "1", … in one group; the last one active.
    fn numbered(n: usize) -> Workspace {
        let mut ws = Workspace::new();
        ws.active_mut().insert("0");
        for i in 1..n {
            ws.new_tab();
            ws.active_mut().insert(&i.to_string());
        }
        ws
    }

    /// The texts of the tabs group `view` holds, and of the one it shows.
    fn group(ws: &Workspace, view: usize) -> (String, String) {
        let text = |i: usize| ws.get(i).unwrap().text();
        (
            ws.group_tabs(view).into_iter().map(text).collect(),
            text(ws.view_tab(view).unwrap()),
        )
    }

    fn pair(tabs: &str, shown: &str) -> (String, String) {
        (tabs.to_string(), shown.to_string())
    }

    #[test]
    fn up_to_five_columns_of_up_to_three_groups() {
        let mut ws = Workspace::new();
        assert_eq!(ws.columns(), [1]);
        for _ in 1..MAX_COLUMNS {
            assert!(ws.split_right());
        }
        assert!(!ws.split_right(), "five columns at most");
        assert_eq!(ws.columns(), [1, 1, 1, 1, 1]);
        assert!(ws.focus_view(1));
        assert!(ws.split_down());
        assert!(ws.split_down());
        assert!(!ws.split_down(), "three in a column at most");
        assert_eq!(ws.columns(), [1, 3, 1, 1, 1]);
        assert_eq!(ws.view_count(), 7);
        assert_eq!(ws.focused_view(), 3, "the last one made");
        assert_eq!(ws.group_place(3), Some((1, 2)));
        assert_eq!(ws.group_place(4), Some((2, 0)));
        assert_eq!(ws.group_place(7), None);
        assert!(!ws.split(), "already split");

        // A split right from a group in the middle opens next to it.
        ws.unsplit();
        ws.split_right();
        ws.split_right();
        ws.focus_view(0);
        ws.split_down();
        ws.split_right();
        assert_eq!(ws.columns(), [2, 1, 1, 1]);
        assert_eq!(ws.focused_view(), 2);
    }

    #[test]
    fn each_group_has_its_own_tabs() {
        let mut ws = numbered(2); // "0", "1"
        ws.split_right(); // a clone of "1"
        assert_eq!(group(&ws, 1), pair("1", "1"));
        assert_eq!(
            (ws.view_id(0), ws.view_id(1), ws.view_id(2)),
            (Some(0), Some(1), None)
        );
        ws.new_tab();
        ws.active_mut().insert("2");
        assert_eq!(group(&ws, 0), pair("01", "1"), "not in the other");
        assert_eq!(group(&ws, 1), pair("12", "2"));

        // Choosing a tab from elsewhere takes it in as a clone.
        ws.switch_to(0);
        assert_eq!(group(&ws, 1), pair("012", "0"));
        assert_eq!(ws.groups_holding(0), 2);
        assert_eq!(ws.groups_holding(2), 1);
        assert_eq!(ws.groups_holding(9), 0);
    }

    #[test]
    fn opening_a_file_puts_it_in_the_focused_group() {
        let path = std::env::temp_dir().join("aued_groups_open.txt");
        std::fs::write(&path, "file").unwrap();
        let mut ws = numbered(1);
        ws.split_right();
        ws.open(&path).unwrap();
        assert_eq!(group(&ws, 0), pair("0", "0"));
        assert_eq!(group(&ws, 1), pair("0file", "file"));
        // Open again from the first group: the same document, there too.
        ws.focus_view(0);
        ws.open(&path).unwrap();
        assert_eq!(ws.len(), 2);
        assert_eq!(group(&ws, 0), pair("0file", "file"));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn a_clone_is_one_document_with_a_cursor_in_each_group() {
        let mut ws = numbered(2);
        ws.split_right();
        ws.split_right();
        ws.focus_view(0);
        ws.switch_to(0); // group 0 on "0", at its start
        ws.active_mut().set_cursor(0);
        assert!(ws.clone_to_group(0, 2));
        assert_eq!(ws.focused_view(), 2);
        assert_eq!(group(&ws, 2), pair("01", "0"));
        ws.active_mut().move_line_end();
        ws.active_mut().insert("!");
        assert_eq!(ws.view_caret(0).unwrap().cursor, 0, "its own cursor");
        ws.focus_view(0);
        assert_eq!(ws.active().text(), "0!", "the same text");
        assert!(!ws.clone_to_group(0, 9));

        // Closing a clone leaves the document open in the other group.
        assert!(!ws.close_in_group(0, 0));
        assert_eq!(ws.len(), 2);
        assert_eq!(group(&ws, 0), pair("1", "1"), "the next one instead");
        assert_eq!(ws.groups_holding(0), 1);
    }

    #[test]
    fn a_moved_tab_leaves_its_group_and_keeps_its_cursor() {
        let mut ws = numbered(3); // "0", "1", "2"; "2" active
        ws.split_right();
        ws.focus_view(0);
        ws.switch_to(1);
        ws.active_mut().set_cursor(0);
        assert!(ws.move_to_group(0, 1, 1));
        assert_eq!(ws.focused_view(), 1);
        assert_eq!(group(&ws, 1), pair("12", "1"));
        assert_eq!(ws.active().cursor(), 0, "where it was");
        assert_eq!(group(&ws, 0), pair("02", "2"), "the next one shows");
        assert!(!ws.move_to_group(0, 1, 1), "not in group 0 any more");
        assert!(!ws.move_to_group(1, 1, 1));

        // Moving a group's only tab out closes the group.
        ws.focus_view(0);
        ws.close_in_group(0, 0); // "2" is at 1 now
        assert!(ws.move_to_group(0, 1, 1));
        assert_eq!(ws.view_count(), 1);
        assert_eq!(ws.columns(), [1]);
        assert_eq!(group(&ws, 0), pair("12", "2"));
    }

    #[test]
    fn a_tab_moves_or_is_cloned_to_a_new_group() {
        let mut ws = numbered(3);
        assert!(ws.move_to_new_group(0, 0, GroupSide::Below));
        assert_eq!(ws.columns(), [2]);
        assert_eq!((ws.focused_view(), ws.active().text()), (1, "0".into()));
        assert_eq!(group(&ws, 0), pair("12", "2"));
        assert!(ws.clone_to_new_group(2, GroupSide::Right));
        assert_eq!(ws.columns(), [2, 1]);
        assert_eq!(group(&ws, 2), pair("2", "2"));
        assert_eq!(ws.groups_holding(2), 2);
        assert!(!ws.move_to_new_group(2, 0, GroupSide::Right), "not there");
    }

    #[test]
    fn closing_the_last_copy_closes_the_document_and_an_empty_group_goes() {
        let mut ws = numbered(2);
        ws.split_right();
        ws.new_tab(); // only in group 1
        assert!(ws.close_in_group(1, 2));
        assert_eq!(ws.len(), 2);
        assert_eq!(group(&ws, 1), pair("1", "1"));
        // Group 1's last tab, a clone: the group goes, the tab stays.
        assert!(!ws.close_in_group(1, 1));
        assert_eq!(ws.view_count(), 1);
        assert_eq!((ws.focused_view(), ws.active_index()), (0, 1));
        assert_eq!(group(&ws, 0), pair("01", "1"));

        // The only group's only tab gives way to an empty one.
        let mut ws = Workspace::new();
        ws.active_mut().insert("x");
        assert!(ws.close_in_group(0, 0));
        assert_eq!((ws.len(), ws.active().text()), (1, String::new()));
        assert_eq!(ws.group_tabs(0), [0]);
    }

    #[test]
    fn when_the_focused_group_goes_the_one_before_takes_the_focus() {
        let mut ws = numbered(3);
        ws.split_right();
        ws.switch_to(0);
        ws.active_mut().set_cursor(1);
        ws.split_right(); // group 2, a clone of "0"
        ws.focus_view(1);
        ws.focus_view(2);
        ws.close_in_group(2, 0);
        assert_eq!(ws.view_count(), 2);
        assert_eq!(ws.focused_view(), 1);
        assert_eq!(ws.active().text(), "0");
        assert_eq!(ws.active().cursor(), 1, "with its own cursor");
    }

    #[test]
    fn unsplit_gathers_every_tab_in_the_focused_group() {
        let mut ws = numbered(2);
        ws.split_right();
        ws.new_tab();
        ws.split_down();
        ws.new_tab();
        ws.focus_view(0);
        ws.unsplit();
        assert_eq!(ws.view_count(), 1);
        assert_eq!(ws.columns(), [1]);
        assert_eq!(ws.group_tabs(0), [0, 1, 2, 3]);
        assert_eq!(ws.view_tab(0), Some(1));
    }
}
