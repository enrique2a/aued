// The other places with the selected text: highlighted a moment after the
// selection stops changing, ignoring case and accents, only for a
// selection on one line of 2 characters or more, not while the find bar
// is open, and not when View ▸ Highlight selection matches is off.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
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

  /// Shift+→ `n` times: selects `n` characters from the cursor.
  Future<void> select(WidgetTester tester, int n) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < n; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
  }

  testWidgets('a selected word shows everywhere it is, ignoring case and '
      'accents, once the selection stops changing', (tester) async {
    final s = await show(tester, 'uno dos UNO úno');
    await select(tester, 3);
    expect(ws.selectedText, 'uno');
    expect(s.selectionMatches, isEmpty, reason: 'not at once');
    await settle(tester);
    expect(s.selectionMatches, [(0, 3), (8, 11), (12, 15)]);
    expect(s.searchMarks, isNotEmpty, reason: 'on the scroll bar');

    // A plain move ends the selection, and the highlights with it.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(s.selectionMatches, isEmpty);
  });

  testWidgets('one character, more than one line, or only spaces: nothing', (
    tester,
  ) async {
    final s = await show(tester, 'ab\nab  ab  ');
    await select(tester, 1);
    await settle(tester);
    expect(s.selectionMatches, isEmpty, reason: 'one character');

    await select(tester, 3); // "ab\n" and on
    await settle(tester);
    expect(ws.selectedText, contains('\n'));
    expect(s.selectionMatches, isEmpty, reason: 'two lines');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    ws.cursor = 5; // the two spaces after the second "ab"
    await select(tester, 2);
    await settle(tester);
    expect(ws.selectedText, '  ');
    expect(s.selectionMatches, isEmpty, reason: 'only spaces');
  });

  testWidgets('the find bar shows its own matches instead', (tester) async {
    final s = await show(tester, 'uno uno');
    await select(tester, 3);
    await settle(tester);
    expect(s.selectionMatches, hasLength(2));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(s.selectionMatches, isEmpty);
  });

  testWidgets('View ▸ Highlight selection matches turns it off, saved', (
    tester,
  ) async {
    final s = await show(tester, 'uno uno');
    await pickMenu(tester, 'menu-group-view', 'menu-selection-matches');
    expect(saved['selection_matches'], 'off');
    ws.cursor = 0;
    await select(tester, 3);
    await settle(tester);
    expect(s.selectionMatches, isEmpty);
  });

  testWidgets('the other view of the same tab shows them too', (tester) async {
    final s = await show(tester, 'uno uno');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    ws.cursor = 0;
    await select(tester, 3);
    await settle(tester);
    expect(s.otherViewMatches, hasLength(2));
  });
}
