import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;
import 'paths.dart';
import 'tab_strip.dart' show TabInfo;
import 'touch.dart';

/// Shows every open tab in a list: a sheet from the bottom on touch
/// screens, a dialog elsewhere. Tapping a row switches to that tab and
/// closes the list; × closes the tab and keeps the list open; a long
/// press (or a right-click) opens the tab's menu, `onMenu`.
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
  );
  if (touchPlatform) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: list(context),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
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
    this.onMenu,
  });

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
  Future<void> _close(int i) async {
    await widget.onClose(i);
    if (mounted) setState(() {});
  }

  Future<void> _menu(int i, Offset at) async {
    await widget.onMenu?.call(i, at);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tabs = widget.tabs();
    final active = widget.active();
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
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: tabs.length,
            itemBuilder: (context, i) {
              final tab = tabs[i];
              final path = tab.path;
              final tile = ListTile(
                key: Key('open-file-$i'),
                selected: i == active,
                selectedTileColor: scheme.secondaryContainer,
                leading: Icon(
                  tab.readOnly
                      ? Icons.lock_outline
                      : tab.encrypted
                      ? Icons.vpn_key_outlined
                      : Icons.description_outlined,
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
                        child: Icon(
                          Icons.circle,
                          size: 8,
                          color: scheme.primary,
                        ),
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
              if (widget.onMenu == null) return tile;
              return GestureDetector(
                onLongPressStart: (d) => _menu(i, d.globalPosition),
                onSecondaryTapUp: (d) => _menu(i, d.globalPosition),
                child: tile,
              );
            },
          ),
        ),
      ],
    );
  }
}
