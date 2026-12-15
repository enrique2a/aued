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

/// The menus behind a ⋮ button, each a submenu, for phones.
class AppMenuButton extends StatelessWidget {
  const AppMenuButton({super.key, required this.groups});

  final List<MenuGroup> groups;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [for (final g in groups) _entry(g)],
    builder: (context, controller, _) => IconButton(
      key: const Key('menu'),
      // As narrow as the tab strip's buttons beside it.
      style: touchPlatform
          ? IconButton.styleFrom(
              fixedSize: const Size(40, 48),
              minimumSize: const Size(40, 48),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
      icon: const Icon(Icons.more_vert),
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      onPressed: () =>
          controller.isOpen ? controller.close() : controller.open(),
    ),
  );
}
