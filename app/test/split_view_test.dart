// Split views: Ctrl+\ and the View menu, the other view taking the focus
// from a tap or F6, a tab opened in the other view, the line between
// them, and the split kept for next time.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/layout.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'ime_helper.dart';
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Map<String, String> saved;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    saved = {};
  });
  tearDown(() => ws.dispose());

  /// The views as kept for next time.
  SavedLayout? layout() =>
      SavedLayout.decode(saved['layout'], maxColumns: 5, maxRows: 3);

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester, String text) async {
    ws.insert(text);
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> ctrlBackslash(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  final other = find.byKey(const Key('other-view'));
  final divider = find.byKey(const Key('split-divider'));

  testWidgets('Ctrl+\\ splits the window and unsplits it, saved', (
    tester,
  ) async {
    await show(tester, 'uno\ndos\ntres');
    expect(other, findsNothing);
    await ctrlBackslash(tester);
    expect(ws.viewCount, 2);
    expect(ws.focusedView, 1, reason: 'the new view is edited');
    expect(other, findsOneWidget);
    expect(divider, findsOneWidget);
    // A phone puts the other view above.
    expect(tester.getCenter(other).dy, lessThan(tester.getCenter(divider).dy));
    expect(layout()!.columns, [2], reason: 'kept for next time');

    await ctrlBackslash(tester);
    expect(ws.viewCount, 1);
    expect(other, findsNothing);
    expect(layout()!.columns, [1]);
  });

  testWidgets('a tap on the other view edits there, the cursor where it '
      'was tapped; F6 goes back', (tester) async {
    await show(tester, 'uno\ndos\ntres');
    await ctrlBackslash(tester);
    ws.cursor = 12; // in "tres", in the view being edited
    // Row 1 ("dos"), far right of its text: after "dos".
    await tester.tapAt(tester.getTopLeft(other) + const Offset(400, 21 + 10));
    await tester.pumpAndSettle();
    expect(ws.focusedView, 0);
    expect(ws.cursor, 7);
    expect(ws.viewCaret(1)!.$1, 12, reason: 'the other one stays');

    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    expect((ws.focusedView, ws.cursor), (1, 12));
  });

  testWidgets('typing in one view moves the other view on with its text', (
    tester,
  ) async {
    final s = await show(tester, 'uno\ndos');
    await ctrlBackslash(tester);
    ws.cursor = 4;
    imeCommit(s, '> ');
    await tester.pumpAndSettle();
    expect(ws.text, 'uno\n> dos');
    expect(ws.viewCaret(0)!.$1, 0, reason: 'before the edit: stays');
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    expect(ws.focusedView, 0);
    expect(ws.cursor, 0);
  });

  testWidgets('a tab opens in the other view from its menu; closing it '
      'there leaves that view, and a view without tabs goes', (tester) async {
    await show(tester, 'first');
    ws.newTab(); // empty: it closes without asking
    await tester.pumpAndSettle();
    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('tab-0'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tab-menu-other-view')));
    await tester.pumpAndSettle();
    expect(ws.viewCount, 2);
    expect(ws.activeTab, 0, reason: 'edited in the other view');
    expect(ws.viewTab(1 - ws.focusedView), 1);
    expect(ws.text, 'first');

    // The edited view's strip: "first", then the empty tab.
    Finder mine(String key) => find.descendant(
      of: find.byKey(ValueKey('group-${ws.groupId(ws.focusedView)}')),
      matching: find.byKey(Key(key)),
    );
    await tester.tap(mine('tab-close-0'));
    await tester.pumpAndSettle();
    expect(ws.tabCount, 2, reason: 'still open in the first view');
    expect(ws.viewCount, 2);
    await tester.tap(mine('tab-close-0'));
    await tester.pumpAndSettle();
    expect(ws.viewCount, 1, reason: 'its last tab closed');
    expect(other, findsNothing);
    expect(ws.tabCount, 2);
  });

  testWidgets(
    'desktops split right from the View menu; the line between drags, '
    'and a double click centers it',
    (tester) async {
      await show(tester, 'uno');
      await pickMenu(tester, 'menu-group-view', 'menu-split-right');
      expect(ws.viewCount, 2);
      expect(layout()!.columns, [1, 1]);
      final left = tester.getCenter(other).dx;
      expect(left, lessThan(tester.getCenter(divider).dx));
      final before = tester.getCenter(divider).dx;
      await tester.drag(divider, const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(tester.getCenter(divider).dx, closeTo(before + 100, 2));
      expect(layout()!.widths.first, greaterThan(0.5));

      await tester.tap(divider);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(divider);
      await tester.pumpAndSettle();
      expect(tester.getCenter(divider).dx, closeTo(before, 2));
      expect(layout()!.widths.first, 0.5);

      await pickMenu(tester, 'menu-group-view', 'menu-unsplit');
      expect(ws.viewCount, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('a split saved by an older version comes back', (tester) async {
    saved['split'] = 'down';
    await show(tester, 'uno');
    expect(ws.viewCount, 2);
    expect(other, findsOneWidget);
  });

  testWidgets('phones have no Split right', (tester) async {
    await show(tester, 'uno');
    expect(
      defaultTargetPlatform,
      TargetPlatform.android,
      reason: 'the tests run as a phone',
    );
    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    expect(find.byKey(const Key('menu-split-right')), findsNothing);
    expect(layout()!.columns, [2]);
  });
}
