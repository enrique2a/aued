import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'touch.dart';

/// One entry of the app's menus, described once and shown as a menu bar
/// on desktops and as the ⋮ button's submenus on phones.
sealed class MenuEntry {
  const MenuEntry();
}

/// A command: its label, the keys that also run it (shown beside it,
/// not on phones; the editor handles the keys itself), and a check
/// mark when it is a setting.
class MenuCommand extends MenuEntry {
  const MenuCommand(
    this.id,
    this.label,
    this.onPressed, {
    this.keys,
    this.checked,
  });

  /// Its widget key.
  final String id;
  final String label;

  /// Null greys it out.
  final VoidCallback? onPressed;
  final MenuSerializableShortcut? keys;

  /// Shown with a check mark (true), or with room for one (false).
  final bool? checked;
}

/// A line between entries.
class MenuLine extends MenuEntry {
  const MenuLine();
}

/// A submenu: File, Edit… at the top, or one inside them.
class MenuGroup extends MenuEntry {
  const MenuGroup(this.id, this.label, this.entries, {this.onOpen});

  /// Its widget key.
  final String id;
  final String label;
  final List<MenuEntry> entries;

  /// Called as it opens, to read what it lists afresh.
  final VoidCallback? onOpen;
}

Widget _entry(MenuEntry entry) => switch (entry) {
  MenuLine() => const Divider(height: 8),
  MenuGroup(:final id, :final label, :final entries, :final onOpen) =>
    SubmenuButton(
      key: Key(id),
      onOpen: onOpen,
      menuChildren: [for (final e in entries) _entry(e)],
      child: Text(label),
    ),
  MenuCommand(:final id, :final label, :final onPressed, :final keys) =>
    MenuItemButton(
      key: Key(id),
      onPressed: onPressed,
      // Phones seldom have keys to press.
      shortcut: touchPlatform ? null : keys,
      leadingIcon: switch (entry.checked) {
        null => null,
        true => const Icon(Icons.check, size: 20),
        false => const SizedBox(width: 20),
      },
      child: Text(label),
    ),
};

/// The menus as a bar across the top, for desktops.
class AppMenuBar extends StatelessWidget {
  const AppMenuBar({super.key, required this.groups});

  final List<MenuGroup> groups;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MenuBar(
      key: const Key('menu-bar'),
      style: MenuStyle(
        elevation: const WidgetStatePropertyAll(0),
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 4),
        ),
      ),
      children: [for (final g in groups) _entry(g)],
    );
  }
}

/// The menus behind a ⋮ button, for phones: a panel from the bottom,
/// one level at a time (File, Edit…, then a group's entries, then a
/// submenu's), within the screen's safe area (clear of the navigation
/// bar, the notch and the home indicator), scrolling when a level is
/// longer than the screen. Back, Esc or the header's ‹ go up a level.
class AppMenuButton extends StatelessWidget {
  const AppMenuButton({
    super.key,
    required this.groups,
    this.where,
    this.onOpening,
    this.onClosed,
  });

  /// The menus, built afresh as the panel changes (a group's onOpen may
  /// change what it lists).
  final List<MenuGroup> Function() groups;

  /// Where the commands act (the cursor's line and its start), shown at
  /// the panel's top.
  final String Function()? where;

  /// Called as the panel opens, with the part of the screen it may take
  /// from the bottom ([menuPanelShare]), so the text there can make way.
  final void Function(double share)? onOpening;

  /// Called once the panel has closed.
  final VoidCallback? onClosed;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const Key('menu'),
    // As narrow as the tab strip's buttons beside it.
    style: IconButton.styleFrom(
      fixedSize: const Size(40, 48),
      minimumSize: const Size(40, 48),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: const Icon(Icons.more_vert),
    tooltip: MaterialLocalizations.of(context).showMenuTooltip,
    onPressed: () {
      onOpening?.call(menuPanelShare);
      final screen = MediaQuery.sizeOf(context).height;
      showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        // At most half the screen, so the text it acts on shows above;
        // a light shade, so it can be read.
        constraints: BoxConstraints(maxHeight: screen * menuPanelShare),
        barrierColor: Theme.of(context).colorScheme.scrim
            .withValues(alpha: 0.08),
        builder: (context) => _MenuSheet(groups: groups, where: where),
      ).whenComplete(() => onClosed?.call());
    },
  );
}

/// The most of the screen's height the phone's menu panel takes.
const double menuPanelShare = 0.5;

class _MenuSheet extends StatefulWidget {
  const _MenuSheet({required this.groups, this.where});

  final List<MenuGroup> Function() groups;
  final String Function()? where;

  @override
  State<_MenuSheet> createState() => _MenuSheetState();
}

class _MenuSheetState extends State<_MenuSheet> {
  /// The ids of the groups opened, top first; empty shows File, Edit…
  final List<String> _path = [];

  /// The group open now, found again in the menus as they are now; null
  /// at the top (or if it went away).
  MenuGroup? _open() {
    MenuGroup? group;
    var entries = <MenuEntry>[...widget.groups()];
    for (final id in _path) {
      group = entries
          .whereType<MenuGroup>()
          .where((g) => g.id == id)
          .firstOrNull;
      if (group == null) return null;
      entries = group.entries;
    }
    return group;
  }

  void _enter(MenuGroup group) {
    group.onOpen?.call();
    setState(() => _path.add(group.id));
  }

  void _up() {
    if (_path.isEmpty) {
      Navigator.of(context).pop();
    } else {
      setState(_path.removeLast);
    }
  }

  void _run(VoidCallback action) {
    Navigator.of(context).pop();
    action();
  }

  Widget _row(MenuEntry entry) {
    switch (entry) {
      case MenuLine():
        return const Divider(height: 8);
      case MenuGroup():
        return ListTile(
          key: Key(entry.id),
          title: Text(entry.label),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _enter(entry),
        );
      case MenuCommand(:final onPressed):
        return ListTile(
          key: Key(entry.id),
          enabled: onPressed != null,
          leading: switch (entry.checked) {
            null => null,
            true => const Icon(Icons.check),
            false => const SizedBox(width: 24),
          },
          title: Text(entry.label),
          onTap: onPressed == null ? null : () => _run(onPressed),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final group = _open();
    if (group == null && _path.isNotEmpty) _path.clear();
    final entries = group?.entries ?? widget.groups();
    return PopScope(
      canPop: _path.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _up();
      },
      // The sheet's own safe area keeps it below the status bar; its
      // background reaches the bottom edge, its rows stop above the
      // navigation bar (or the home indicator).
      child: SafeArea(
        top: false,
        child: Focus(
          autofocus: true,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.escape) {
              _up();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Column(
            key: const Key('menu-sheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.where case final where?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: Text(
                    where(),
                    key: const Key('menu-where'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (group != null) ...[
                ListTile(
                  key: const Key('menu-back'),
                  leading: const Icon(Icons.chevron_left),
                  title: Text(
                    group.label,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  onTap: _up,
                ),
                const Divider(height: 1),
              ],
              Flexible(
                child: SingleChildScrollView(
                  key: const Key('menu-sheet-list'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final e in entries) _row(e)],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
