import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi.dart';
import 'editor_app.dart' show EditorStyle, Translate;
import 'touch.dart';

/// Find in all tabs: what was looked for, what was found, and the match
/// chosen in the list. In memory only, as encrypted files are searched
/// too.
class TabSearch {
  String query = '';
  List<TabMatch> matches = const [];

  /// Whether there are more matches than listed.
  bool more = false;

  /// The chosen match, or -1 if there is none.
  int selected = -1;

  /// Whether the chosen match was gone to: F4 goes to it first if not.
  bool visited = false;

  /// The ids of the tabs whose matches are folded away.
  final folded = <int>{};

  /// How many tabs have matches.
  int get tabs => {for (final m in matches) m.tab}.length;

  /// Looks for `text`, choosing the first match.
  void find(Workspace ws, String text) {
    query = text;
    folded.clear();
    _load(ws);
    selected = matches.isEmpty ? -1 : 0;
    visited = false;
  }

  /// Finds the same again, after the tabs changed: the chosen match stays
  /// the same one of its tab, as far as it has that many.
  void refresh(Workspace ws) {
    final old = selected < 0 ? null : matches[selected];
    final nth = old == null
        ? 0
        : selected - matches.indexWhere((m) => m.tab == old.tab);
    _load(ws);
    if (matches.isEmpty) {
      selected = -1;
      return;
    }
    final first = matches.indexWhere((m) => m.tab == old?.tab);
    if (first < 0) {
      selected = selected.clamp(0, matches.length - 1);
      return;
    }
    final last = matches.lastIndexWhere((m) => m.tab == old!.tab);
    selected = math.min(first + nth, last);
  }

  void _load(Workspace ws) {
    final found = ws.findInTabs(query);
    matches = found.matches;
    more = found.more;
  }

  /// The match `delta` places on from the chosen one, round; skipping
  /// folded ones if `shown`. -1 if there is none.
  int step(int delta, {bool shown = false}) {
    final n = matches.length;
    for (var i = 1; i <= n; i++) {
      final at = (selected + delta * i) % n;
      if (!shown || !folded.contains(matches[at].tab)) return at;
    }
    return -1;
  }

  /// The list's rows: a tab's heading (its first match, `heading`), then
  /// its matches unless folded.
  List<({int match, bool heading})> rows() {
    final rows = <({int match, bool heading})>[];
    for (var i = 0; i < matches.length; i++) {
      final tab = matches[i].tab;
      if (i == 0 || matches[i - 1].tab != tab) {
        rows.add((match: i, heading: true));
      }
      if (!folded.contains(tab)) rows.add((match: i, heading: false));
    }
    return rows;
  }
}

/// The panel of Find in all tabs (Ctrl+Shift+F): the text to look for and
/// the matches by tab. It holds no search state, as [FindBar].
///
/// Keys in the field: Enter looks for the text, and once found goes to the
/// chosen match; ↑/↓ choose another; Esc closes.
class TabSearchPanel extends StatefulWidget {
  const TabSearchPanel({
    super.key,
    required this.tr,
    required this.search,
    required this.query,
    required this.focus,
    required this.tabCount,
    required this.nameOf,
    required this.folderOfTab,
    required this.matchColor,
    required this.onFind,
    required this.onSelect,
    required this.onOpen,
    required this.onFold,
    required this.onClose,
  });

  final Translate tr;
  final TabSearch search;
  final TextEditingController query;
  final FocusNode focus;
  final int tabCount;

  /// A tab's name and its folder ('' if it has none), by the tab's id.
  final String Function(int tab) nameOf;
  final String Function(int tab) folderOfTab;
  final Color matchColor;

  final VoidCallback onFind;
  final void Function(int match) onSelect;
  final void Function(int match) onOpen;
  final void Function(int tab) onFold;
  final VoidCallback onClose;

  @override
  State<TabSearchPanel> createState() => _TabSearchPanelState();
}

class _TabSearchPanelState extends State<TabSearchPanel> {
  final _scroll = ScrollController();
  (List<TabMatch>, int)? _revealed;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final composing = widget.query.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored; // the input method's
    }
    final search = widget.search;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter
          when widget.focus.hasFocus:
        if (widget.query.text != search.query || search.selected < 0) {
          widget.onFind();
        } else {
          widget.onOpen(search.selected);
        }
      case LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowUp:
        final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
        final to = search.step(down ? 1 : -1, shown: true);
        if (to >= 0) widget.onSelect(to);
      case LogicalKeyboardKey.escape:
        widget.onClose();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Scrolls the chosen match into view when it is another one.
  void _reveal(List<({int match, bool heading})> rows, double rowHeight) {
    final search = widget.search;
    final now = (search.matches, search.selected);
    if (now == _revealed) return;
    _revealed = now;
    final row = rows.indexWhere(
      (r) => !r.heading && r.match == search.selected,
    );
    if (row < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final at = _scroll.position;
      // The first match shows its tab's heading too.
      final top = math.max(0, row - 1) * rowHeight;
      final bottom = (row + 1) * rowHeight - at.viewportDimension;
      if (at.pixels > top) {
        _scroll.jumpTo(top);
      } else if (at.pixels < bottom) {
        _scroll.jumpTo(math.min(bottom, at.maxScrollExtent));
      }
    });
  }

  String _summary() {
    final search = widget.search;
    if (search.query.isEmpty) return '';
    if (search.matches.isEmpty) return widget.tr('find-no-matches');
    return widget.tr(
      search.more ? 'tab-search-summary-more' : 'tab-search-summary',
      {
        'count': '${search.matches.length}',
        'tabs': '${search.tabs}',
        'total': '${widget.tabCount}',
      },
    );
  }

  Widget _heading(TabMatch match, ThemeData theme) {
    final search = widget.search;
    final folded = search.folded.contains(match.tab);
    final count = search.matches.where((m) => m.tab == match.tab).length;
    final folder = widget.folderOfTab(match.tab);
    return InkWell(
      key: Key('tab-search-tab-${match.tab}'),
      canRequestFocus: false,
      onTap: () => widget.onFold(match.tab),
      child: Row(
        children: [
          Icon(folded ? Icons.chevron_right : Icons.expand_more, size: 20),
          const SizedBox(width: 4),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: '${widget.nameOf(match.tab)} ($count)',
                style: const TextStyle(fontWeight: FontWeight.w600),
                children: [
                  if (folder.isNotEmpty)
                    TextSpan(
                      text: '   $folder',
                      style: TextStyle(
                        fontWeight: FontWeight.normal,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _match(int index, ThemeData theme) {
    final scheme = theme.colorScheme;
    final match = widget.search.matches[index];
    final from = charToUtf16(match.text, match.from);
    final to = charToUtf16(match.text, match.to);
    return Material(
      color: index == widget.search.selected
          ? scheme.secondaryContainer
          : Colors.transparent,
      child: InkWell(
        key: Key('tab-search-match-$index'),
        canRequestFocus: false,
        onTap: () => widget.onOpen(index),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 28, end: 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text.rich(
              TextSpan(
                style: EditorStyle.body.copyWith(fontSize: 13, height: 1.2),
                children: [
                  TextSpan(
                    text: '${match.line + 1}: ',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  TextSpan(text: match.text.substring(0, from)),
                  TextSpan(
                    text: match.text.substring(from, to),
                    style: TextStyle(backgroundColor: widget.matchColor),
                  ),
                  TextSpan(text: match.text.substring(to)),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tr = widget.tr;
    final rows = widget.search.rows();
    final rowHeight = MediaQuery.textScalerOf(context)
        .scale(touchPlatform ? 48 : 26);
    _reveal(rows, rowHeight);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      // A click in the list leaves the field its keys.
      child: TextFieldTapRegion(
        child: Material(
          key: const Key('tab-search'),
          color: theme.colorScheme.surfaceContainerLow,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                child: Row(
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: TextField(
                          key: const Key('tab-search-field'),
                          controller: widget.query,
                          focusNode: widget.focus,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            isDense: true,
                            border: const OutlineInputBorder(),
                            labelText: tr('tab-search-label'),
                          ),
                          // A phone keyboard's Enter.
                          onSubmitted: (_) => widget.onFind(),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('tab-search-find'),
                      icon: const Icon(Icons.search),
                      tooltip: tr('tab-search-find'),
                      onPressed: widget.onFind,
                    ),
                    Expanded(
                      child: Text(
                        _summary(),
                        key: const Key('tab-search-summary'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    CloseButton(
                      key: const Key('tab-search-close'),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  controller: _scroll,
                  itemExtent: rowHeight,
                  itemCount: rows.length,
                  itemBuilder: (context, i) => rows[i].heading
                      ? _heading(widget.search.matches[rows[i].match], theme)
                      : _match(rows[i].match, theme),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
