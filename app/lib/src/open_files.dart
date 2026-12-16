import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;
import 'paths.dart';
import 'tab_strip.dart' show TabInfo;
import 'touch.dart';

/// Shows every open tab in a list: a sheet from the bottom on touch
/// screens, a dialog elsewhere. Each row has the tab's number (from 1,
/// as Ctrl+1 to Ctrl+8 and Go to tab… count), and the list opens
/// scrolled to the active tab. Tapping a row switches to that tab and
/// closes the list; × closes the tab and keeps the list open; a long
/// press (or a right-click) opens the tab's menu, `onMenu`.
///
/// The field at the top filters the rows: by name or folder, through
/// `matches` (ignoring case and accents, like the file browser), or by
/// number. Enter in it switches to the first row shown.
///
/// `tabs` and `active` are read again after each close, since closing
/// may be cancelled or move the active tab.
Future<void> showOpenFiles(
  BuildContext context, {
  required Translate tr,
  required List<TabInfo> Function() tabs,
  required int Function() active,
  required ValueChanged<int> onSelect,
  required Future<void> Function(int) onClose,
  required bool Function(String text, String filter) matches,
  Future<void> Function(int index, Offset at)? onMenu,
}) {
  Widget list(BuildContext context) => _OpenFiles(
    tr: tr,
    tabs: tabs,
    active: active,
    onSelect: (i) {
      Navigator.pop(context);
      onSelect(i);
    },
    onClose: onClose,
    onMenu: onMenu,
    matches: matches,
  );
  if (touchPlatform) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      // Above the keyboard, once the filter field is tapped.
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: list(context),
        ),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      // The selected row's background stays inside the rounded corners.
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: list(context),
        ),
      ),
    ),
  );
}

class _OpenFiles extends StatefulWidget {
  const _OpenFiles({
    required this.tr,
    required this.tabs,
    required this.active,
    required this.onSelect,
    required this.onClose,
    required this.matches,
    this.onMenu,
  });

  final bool Function(String text, String filter) matches;

  final Future<void> Function(int index, Offset at)? onMenu;
  final Translate tr;
  final List<TabInfo> Function() tabs;
  final int Function() active;
  final ValueChanged<int> onSelect;
  final Future<void> Function(int) onClose;

  @override
  State<_OpenFiles> createState() => _OpenFilesState();
}

class _OpenFilesState extends State<_OpenFiles> {
  final _filter = TextEditingController();

  /// The active tab's row, to scroll to when the list opens.
  final _activeRow = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _activeRow.currentContext;
      if (row != null && row.mounted) {
        Scrollable.ensureVisible(row, alignment: 0.5);
      }
    });
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _close(int i) async {
    await widget.onClose(i);
    if (mounted) setState(() {});
  }

  Future<void> _menu(int i, Offset at) async {
    await widget.onMenu?.call(i, at);
    if (mounted) setState(() {});
  }

  /// Whether tab `i` is shown with the filter typed: its name or folder
  /// contains it, or it is the tab's number.
  bool _shown(int i, TabInfo tab, String filter) {
    if (filter.isEmpty) return true;
    final path = tab.path;
    return widget.matches(tab.name, filter) ||
        (path != null && widget.matches(folderOf(path), filter)) ||
        filter == '${i + 1}';
  }

  /// The indexes of the tabs shown with the filter typed.
  List<int> _rows(List<TabInfo> tabs) {
    final filter = _filter.text.trim();
    return [
      for (final (i, tab) in tabs.indexed)
        if (_shown(i, tab, filter)) i,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tabs = widget.tabs();
    final active = widget.active();
    final shown = _rows(tabs);
    final numberStyle = theme.textTheme.labelLarge?.copyWith(
      color: scheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // Room for the widest number, so the icons line up.
    final numberWidth = 10.0 * '${tabs.length}'.length;

    Widget row(int i) {
      final tab = tabs[i];
      final path = tab.path;
      final tile = ListTile(
        key: Key('open-file-$i'),
        selected: i == active,
        selectedTileColor: scheme.secondaryContainer,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: numberWidth,
              child: Text(
                '${i + 1}',
                key: Key('open-file-number-$i'),
                textAlign: TextAlign.end,
                style: numberStyle,
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              tab.readOnly
                  ? Icons.lock_outline
                  : tab.encrypted
                  ? Icons.vpn_key_outlined
                  : Icons.description_outlined,
            ),
          ],
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                tab.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (tab.dirty)
              Padding(
                key: Key('open-file-dirty-$i'),
                padding: const EdgeInsets.only(left: 8),
                child: Icon(Icons.circle, size: 8, color: scheme.primary),
              ),
          ],
        ),
        subtitle: path == null
            ? null
            : Text(
                folderOf(path),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: IconButton(
          key: Key('open-file-close-$i'),
          icon: const Icon(Icons.close),
          tooltip: widget.tr('tab-close'),
          onPressed: () => _close(i),
        ),
        onTap: () => widget.onSelect(i),
      );
      return KeyedSubtree(
        key: i == active ? _activeRow : null,
        child: widget.onMenu == null
            ? tile
            : GestureDetector(
                onLongPressStart: (d) => _menu(i, d.globalPosition),
                onSecondaryTapUp: (d) => _menu(i, d.globalPosition),
                child: tile,
              ),
      );
    }

    return Column(
      key: const Key('open-files'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            widget.tr('open-files-title'),
            style: theme.textTheme.titleLarge,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            key: const Key('open-files-filter'),
            controller: _filter,
            // A phone's keyboard would cover the list it opens over.
            autofocus: !touchPlatform,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: widget.tr('open-files-filter'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
            // The rows read afresh: the text may be newer than the build.
            onSubmitted: (_) {
              final rows = _rows(widget.tabs());
              if (rows.isNotEmpty) widget.onSelect(rows.first);
            },
          ),
        ),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              widget.tr('open-files-none'),
              key: const Key('open-files-none'),
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          )
        else
          // Every row is built (there are seldom many tabs), so the list
          // can scroll to the active one however far down it is.
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final i in shown) row(i)],
              ),
            ),
          ),
      ],
    );
  }
}
