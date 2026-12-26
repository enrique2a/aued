// Find in all tabs (Ctrl+Shift+F): the matches of every tab in a list, to
// go to with a click, Enter or F4; kept up to date while editing.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  const desktop = TargetPlatformVariant({TargetPlatform.linux});
  const phone = TargetPlatformVariant({TargetPlatform.android});

  /// Three tabs, the last one active: matches of "uno" in the first and
  /// the last.
  Future<EditorViewState> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ws.insert('uno\ndos\n  un Unó');
    ws.newTab();
    ws.insert('nada');
    ws.newTab();
    ws.insert('tres uno');
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool ctrl = false,
    bool shift = false,
  }) async {
    if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) =>
      press(tester, LogicalKeyboardKey.keyF, ctrl: true, shift: true);

  Future<void> look(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const Key('tab-search-field')), text);
    await press(tester, LogicalKeyboardKey.enter);
  }

  Finder match(int i) => find.byKey(Key('tab-search-match-$i'));
  final panel = find.byKey(const Key('tab-search'));
  String summary(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('tab-search-summary'))).data!;

  /// (tab, mark, cursor): what is selected, and where.
  (int, int?, int) at() => (ws.activeTab, ws.mark, ws.cursor);

  testWidgets('lists the matches by tab; Enter, ↑/↓ and a click go to them', (
    tester,
  ) async {
    final s = await show(tester);
    await open(tester);
    expect(panel, findsOneWidget);
    expect(summary(tester), '');
    await look(tester, 'uno');
    expect(summary(tester), 'Matches: 3 · Tabs: 2 of 3');
    expect(find.textContaining('[Untitled] (2)'), findsOneWidget);
    expect(find.textContaining('[Untitled] (1)'), findsOneWidget);
    expect(find.text('3: un Unó', findRichText: true), findsOneWidget);
    expect(at(), (2, null, 0), reason: 'nothing moved yet');

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(s.tabSearch!.selected, 1);
    await press(tester, LogicalKeyboardKey.enter);
    expect(at(), (0, 13, 16));
    expect(ws.selectedText, 'Unó');
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'editor');
    expect(panel, findsOneWidget, reason: 'it stays');

    await tester.tap(match(2));
    await tester.pumpAndSettle();
    expect(at(), (2, 5, 8));

    // Back to the list as it was, not a search for the selection.
    await open(tester);
    expect(s.tabSearch!.selected, 2);
    await press(tester, LogicalKeyboardKey.escape);
    expect(panel, findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'editor');
  }, variant: desktop);

  testWidgets('F4 and Shift+F4 go round the matches, from the text', (
    tester,
  ) async {
    await show(tester);
    await open(tester);
    await look(tester, 'uno');
    await press(tester, LogicalKeyboardKey.f4);
    expect(at(), (0, 0, 3), reason: 'the first one first');
    await press(tester, LogicalKeyboardKey.f4);
    expect(at(), (0, 13, 16));
    await press(tester, LogicalKeyboardKey.f4);
    await press(tester, LogicalKeyboardKey.f4);
    expect(at(), (0, 0, 3), reason: 'round');
    await press(tester, LogicalKeyboardKey.f4, shift: true);
    expect(at(), (2, 5, 8));
  }, variant: desktop);

  testWidgets('the list keeps up with edits and closed tabs', (tester) async {
    final s = await show(tester);
    await open(tester);
    await look(tester, 'uno');
    await tester.tap(match(0));
    await tester.pumpAndSettle();
    // Deleting the first match; going to the next before the list
    // catches up still finds its place.
    await press(tester, LogicalKeyboardKey.delete);
    expect(ws.lineText(0), '');
    await press(tester, LogicalKeyboardKey.f4);
    expect(ws.selectedText, 'uno');
    expect(s.tabSearch!.matches.length, 2);

    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    ws.insert('uno');
    await press(tester, LogicalKeyboardKey.keyD, ctrl: true); // twice
    await tester.pump(const Duration(seconds: 1));
    expect(summary(tester), 'Matches: 4 · Tabs: 3 of 4');
  }, variant: desktop);

  testWidgets('a tab folds; the arrows skip it', (tester) async {
    final s = await show(tester);
    await open(tester);
    await look(tester, 'uno');
    await tester.tap(find.byKey(Key('tab-search-tab-${ws.tabId(0)}')));
    await tester.pumpAndSettle();
    expect(match(0), findsNothing);
    expect(match(2), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(s.tabSearch!.selected, 2);
  }, variant: desktop);

  testWidgets('it takes the selected text, or the find bar\'s; the menu '
      'opens it; nothing found says so', (tester) async {
    await show(tester);
    ws.setMark(0);
    ws.cursor = 4;
    await pickMenu(tester, 'menu-group-search', 'menu-find-tabs');
    expect(summary(tester), 'Matches: 1 · Tabs: 1 of 3', reason: 'tres');
    await press(tester, LogicalKeyboardKey.escape);

    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    await tester.enterText(find.byKey(const Key('find-field')), 'dos');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('find-all-tabs')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('find-field')), findsNothing);
    expect(summary(tester), 'Matches: 1 · Tabs: 1 of 3');
    await look(tester, 'zzz');
    expect(summary(tester), 'No matches');
    await press(tester, LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.f4);
    expect(ws.activeTab, 2);
  }, variant: desktop);

  testWidgets('a match in another view\'s tab is shown there', (tester) async {
    await show(tester);
    // The last tab alone in a view of its own, the focused one.
    ws.moveToNewGroup(0, 2);
    await open(tester);
    await look(tester, 'uno');
    await tester.tap(match(0));
    await tester.pumpAndSettle();
    expect(ws.focusedView, 0);
    expect(at(), (0, 0, 3));
    expect(ws.groupTabs(1), [2], reason: 'not cloned into it');
  }, variant: desktop);

  testWidgets('its top edge drags to resize it', (tester) async {
    await show(tester);
    await open(tester);
    final before = tester.getSize(panel).height;
    await tester.drag(
      find.byKey(const Key('tab-search-edge')),
      const Offset(0, -80),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, greaterThan(before + 40));
    await tester.drag(
      find.byKey(const Key('tab-search-edge')),
      const Offset(0, 600),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).height, 120);
  }, variant: desktop);

  testWidgets('on a phone it covers the text, and going to a match '
      'uncovers it; back closes it', (tester) async {
    final s = await show(tester);
    await open(tester);
    await look(tester, 'uno');
    expect(tester.getSize(panel).width, 1000);
    expect(find.byKey(const Key('tab-search-edge')), findsNothing);
    await tester.tap(match(1));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(at(), (0, 13, 16));
    await open(tester);
    expect(s.tabSearch!.selected, 1, reason: 'the same list');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(s.tabSearch, isNull);
  }, variant: phone);
}
