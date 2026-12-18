// Picks from the app's menus: the bar on a desktop, ⋮ on a phone.

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Opens the menu `group` (such as 'menu-group-file'), and then each
/// submenu in `then`.
Future<void> openMenu(
  WidgetTester tester,
  String group, [
  List<String> then = const [],
]) async {
  // A phone's menu panel left open (Esc goes up one level at a time)
  // closes first, so ⋮ opens it at the top.
  for (
    var i = 0;
    i < 5 && find.byKey(const Key('menu-sheet')).evaluate().isNotEmpty;
    i++
  ) {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }
  final more = find.byKey(const Key('menu'));
  if (more.evaluate().isNotEmpty) {
    await tester.tap(more);
    await tester.pumpAndSettle();
  }
  for (final key in [group, ...then]) {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }
}

/// Runs the entry `item` of the menu `group` (inside the submenus
/// `then`).
Future<void> pickMenu(
  WidgetTester tester,
  String group,
  String item, [
  List<String> then = const [],
]) async {
  await openMenu(tester, group, then);
  await tester.ensureVisible(find.byKey(Key(item)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key(item)));
  await tester.pumpAndSettle();
}

/// Closes open menus, as Esc does.
Future<void> closeMenus(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}
