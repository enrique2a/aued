// Find, replace and go to line in the app, with the real library.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  Future<EditorViewState> show(
    WidgetTester tester,
    String text, {
    String lang = 'en',
  }) async {
    ws.insert(text);
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate(lang, key, args),
        lang: lang,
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

  Future<void> type(WidgetTester tester, String field, String text) async {
    await tester.enterText(find.byKey(Key(field)), text);
    await tester.pumpAndSettle();
  }

  String text(String key) =>
      (find.byKey(Key(key)).evaluate().single.widget as Text).data!;

  testWidgets('Ctrl+F highlights while typing, ignoring case and accents; '
      'Enter and Shift+Enter go round', (tester) async {
    final s = await show(tester, 'Café cafe\nCAFÉ x\nca');
    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    expect(s.search, isNotNull);
    expect(text('status'), 'Enter next, Esc cancel');

    await type(tester, 'find-field', 'cafe');
    expect(s.search!.$1, [(0, 4), (5, 9), (10, 14)]);
    expect(text('find-counter'), '1/3');
    expect(ws.cursor, 0);

    await press(tester, LogicalKeyboardKey.enter);
    expect((text('find-counter'), ws.cursor), ('2/3', 5));
    await press(tester, LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.enter);
    expect((text('find-counter'), ws.cursor), ('1/3', 0), reason: 'round');
    await press(tester, LogicalKeyboardKey.enter, shift: true);
    expect((text('find-counter'), ws.cursor), ('3/3', 10));

    // The buttons do the same.
    await tester.tap(find.byKey(const Key('find-next')));
    await tester.pumpAndSettle();
    expect(text('find-counter'), '1/3');

    await type(tester, 'find-field', 'zzz');
    expect(text('find-counter'), 'No matches');

    // Esc closes and leaves the cursor; the text has the keys again.
    await type(tester, 'find-field', 'x');
    await press(tester, LogicalKeyboardKey.escape);
    expect(s.search, isNull);
    expect(ws.cursor, 15);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(ws.cursor, 16);
  });

  testWidgets('typing finds from the cursor; Ctrl+F again keeps the query '
      'selected', (tester) async {
    final s = await show(tester, 'ab ab ab');
    ws.cursor = 4;
    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    await type(tester, 'find-field', 'ab');
    expect(s.search!.$2, 2, reason: 'the first match after the cursor');
    await press(tester, LogicalKeyboardKey.escape);

    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    final field = tester.widget<TextField>(find.byKey(const Key('find-field')));
    expect(
      field.controller!.selection,
      const TextSelection(baseOffset: 0, extentOffset: 2),
    );
    expect(s.search!.$1.length, 3, reason: 'the last query is found again');
  });

  testWidgets('Ctrl+R: Tab switches fields, Enter replaces and goes on, '
      'Ctrl+A replaces all as one undo step', (tester) async {
    final s = await show(tester, 'uno dos uno tres uno');
    await press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    expect(find.byKey(const Key('replace-field')), findsOneWidget);
    expect(text('status'), startsWith('Tab switch, Enter replace+next'));
    await type(tester, 'find-field', 'uno');
    await press(tester, LogicalKeyboardKey.tab);
    await type(tester, 'replace-field', '1');
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, '1 dos uno tres uno');
    expect(text('find-counter'), '1/2');
    expect(ws.cursor, 6, reason: 'on to the next match');

    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    expect(ws.text, '1 dos 1 tres 1');
    expect(text('status'), 'Replaced: 2');
    expect(text('find-counter'), 'No matches');
    ws.undo();
    expect(ws.text, '1 dos uno tres uno');

    // Tab goes back to the find field; Enter there only moves.
    await press(tester, LogicalKeyboardKey.tab);
    await tester.tap(find.byKey(const Key('replace-all')));
    await tester.pumpAndSettle();
    expect(ws.text, '1 dos 1 tres 1');
    await tester.tap(find.byKey(const Key('replace-one')));
    await tester.pumpAndSettle();
    expect(text('status'), 'No matches to replace');
    expect(s.search, isNotNull);
  });

  testWidgets('Ctrl+R in the find bar adds the replace row', (tester) async {
    await show(tester, 'a');
    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    expect(find.byKey(const Key('replace-field')), findsNothing);
    await press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    expect(find.byKey(const Key('replace-field')), findsOneWidget);
  });

  testWidgets('each tab keeps its own search', (tester) async {
    final s = await show(tester, 'one two one');
    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    await type(tester, 'find-field', 'one');
    await press(tester, LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    expect(s.search, isNull);
    await press(tester, LogicalKeyboardKey.tab, ctrl: true);
    expect(s.search!.$1, [(0, 3), (8, 11)]);
    expect(s.search!.$2, 1);
    expect(text('find-counter'), '2/2');
  });

  testWidgets('Ctrl+G goes to a line; past the end means the last', (
    tester,
  ) async {
    await show(
      tester,
      [for (var i = 1; i <= 100; i++) 'line $i'].join('\n'),
      lang: 'es',
    );
    await press(tester, LogicalKeyboardKey.keyG, ctrl: true);
    expect(find.text('Ir a la línea:'), findsOneWidget);
    expect(find.text('Línea 1 a 100'), findsOneWidget);
    await type(tester, 'goto-field', '42');
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.byKey(const Key('goto-dialog')), findsNothing);
    expect(ws.cursorLineCol, (41, 0));

    await press(tester, LogicalKeyboardKey.keyG, ctrl: true);
    await type(tester, 'goto-field', '9999');
    await tester.tap(find.byKey(const Key('goto-ok')));
    await tester.pumpAndSettle();
    expect(ws.cursorLineCol.$1, 99);

    // Esc cancels, and the text has the keys again.
    await press(tester, LogicalKeyboardKey.keyG, ctrl: true);
    await type(tester, 'goto-field', '1');
    await press(tester, LogicalKeyboardKey.escape);
    expect(ws.cursorLineCol.$1, 99);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(ws.cursorLineCol.$1, 98);
  });

  group('a big document', () {
    // Over a million chars: searches wait for a pause in typing.
    final big = List.generate(110000, (i) => 'line $i\n').join();

    testWidgets('searches once typing pauses, or at once when its matches '
        'are needed', (tester) async {
      final s = await show(tester, big);
      await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
      await tester.enterText(
        find.byKey(const Key('find-field')),
        'line 109999',
      );
      await tester.pump();
      expect(text('find-counter'), '…');
      await tester.pump(const Duration(milliseconds: 200));
      expect(text('find-counter'), '1/1');
      expect(s.search!.$1.length, 1);

      // Enter right after typing doesn't wait.
      await tester.enterText(find.byKey(const Key('find-field')), 'line 5000');
      await tester.pump();
      expect(text('find-counter'), '…');
      await press(tester, LogicalKeyboardKey.enter);
      expect(text('find-counter'), isNot('…'));
      expect(ws.lineText(ws.cursorLineCol.$1), startsWith('line 5000'));
    });
  });
}
