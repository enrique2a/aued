// Mark, copy, paste and read-only in the app, with the real library and a
// stand-in for the system clipboard.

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
  String? clipboard;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    clipboard = null;
  });
  tearDown(() => ws.dispose());

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(
    WidgetTester tester,
    String text, {
    int cursor = 0,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboard = (call.arguments as Map)['text'] as String?;
          case 'Clipboard.getData':
            return clipboard == null ? null : {'text': clipboard};
        }
        return null;
      },
    );
    ws.insert(text);
    ws.cursor = cursor;
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool ctrl = false,
    bool shift = false,
    bool alt = false,
  }) async {
    final mods = [
      if (ctrl) LogicalKeyboardKey.controlLeft,
      if (shift) LogicalKeyboardKey.shiftLeft,
      if (alt) LogicalKeyboardKey.altLeft,
    ];
    for (final m in mods) {
      await tester.sendKeyDownEvent(m);
    }
    await tester.sendKeyEvent(key);
    for (final m in mods.reversed) {
      await tester.sendKeyUpEvent(m);
    }
    await tester.pumpAndSettle();
  }

  String status() =>
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data!;

  testWidgets('F8 marks, Ctrl+C copies to the clipboard and clears the '
      'mark, Ctrl+K cancels', (tester) async {
    await show(tester, 'hola mundo');
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(status(), 'Nothing marked (press F8/Ctrl+K to mark)');

    await press(tester, LogicalKeyboardKey.f8);
    expect(status(), endsWith('-- MARK --  Ctrl+C copy  F8/Ctrl+K cancel'));
    for (var i = 0; i < 4; i++) {
      await press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(ws.mark, 0, reason: 'plain moves keep a mark from F8');
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(clipboard, 'hola');
    expect(status(), 'Copied');
    expect(ws.mark, isNull);

    await press(tester, LogicalKeyboardKey.keyK, ctrl: true);
    expect(ws.mark, 4);
    await press(tester, LogicalKeyboardKey.keyK, ctrl: true);
    expect(ws.mark, isNull);
    expect(status(), '[Untitled]*');
  });

  testWidgets('a Shift selection copies too', (tester) async {
    await show(tester, 'hola mundo', cursor: 5);
    await press(tester, LogicalKeyboardKey.end, shift: true);
    expect(status(), '[Untitled]*', reason: 'no mark banner for a selection');
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(clipboard, 'mundo');
  });

  testWidgets('Alt+W, Alt+L and Alt+↑/↓ copy a word and lines', (tester) async {
    await show(tester, 'uno dos\ntres\ncuatro', cursor: 9);
    await press(tester, LogicalKeyboardKey.keyW, alt: true);
    expect((clipboard, status()), ('tres', 'Copied word'));
    await press(tester, LogicalKeyboardKey.keyL, alt: true);
    expect((clipboard, status()), ('tres\n', 'Copied line'));
    await press(tester, LogicalKeyboardKey.arrowUp, alt: true);
    expect((clipboard, status()), ('uno dos\n', 'Copied previous line'));
    await press(tester, LogicalKeyboardKey.arrowDown, alt: true);
    expect((clipboard, status()), ('cuatro\n', 'Copied next line'));

    ws.cursor = 0;
    await press(tester, LogicalKeyboardKey.arrowUp, alt: true);
    expect(status(), 'No previous line');
  });

  testWidgets('Alt+M, Alt+B and Alt+F move', (tester) async {
    await show(tester, 'abcdefgh ijk', cursor: 0);
    await press(tester, LogicalKeyboardKey.keyM, alt: true);
    expect(ws.cursor, 6);
    await press(tester, LogicalKeyboardKey.keyF, alt: true);
    expect(ws.cursor, greaterThan(6));
    final after = ws.cursor;
    await press(tester, LogicalKeyboardKey.keyB, alt: true);
    expect(ws.cursor, lessThan(after));
  });

  testWidgets('Ctrl+V pastes as one undo step, with line breaks as the '
      'document keeps them', (tester) async {
    await show(tester, 'ab', cursor: 1);
    clipboard = 'x\r\ny 你好';
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(ws.text, 'ax\ny 你好b');
    expect(ws.cursor, 7);
    ws.undo();
    expect(ws.text, 'ab');

    clipboard = null;
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(ws.text, 'ab');
  });

  testWidgets('Ctrl+L locks the tab: edits are blocked with a hint, moving, '
      'finding and copying still work', (tester) async {
    final s = await show(tester, 'uno dos');
    await press(tester, LogicalKeyboardKey.keyL, ctrl: true);
    expect(status(), 'Read-only mode');
    expect(find.byKey(const Key('tab-lock-0')), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(status(), '[READ-ONLY] [Untitled]*');

    s.updateEditingValueWithDeltas([
      const TextEditingDeltaInsertion(
        oldText: '',
        textInserted: 'x',
        insertionOffset: 0,
        selection: TextSelection.collapsed(offset: 1),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
    expect(status(), 'Read-only — Ctrl+L to unlock');
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.backspace,
      LogicalKeyboardKey.delete,
    ]) {
      await press(tester, key);
    }
    clipboard = 'pegado';
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(ws.text, 'uno dos');
    expect(status(), 'Read-only — Ctrl+L to unlock');

    // Ctrl+R stays out; find works.
    await press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    expect(s.search, isNull);
    await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
    await tester.enterText(find.byKey(const Key('find-field')), 'dos');
    await tester.pumpAndSettle();
    expect(ws.cursor, 4);
    await press(tester, LogicalKeyboardKey.escape);
    await press(tester, LogicalKeyboardKey.keyW, alt: true);
    expect(clipboard, 'dos');

    // Only this tab is locked.
    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, '\n');
    await press(tester, LogicalKeyboardKey.tab, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyL, ctrl: true);
    expect(status(), 'Editing enabled');
    expect(find.byKey(const Key('tab-lock-0')), findsNothing);
    await press(tester, LogicalKeyboardKey.end, ctrl: true);
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, 'uno dos\n');
  });

  testWidgets('the replace buttons are blocked in a locked tab', (
    tester,
  ) async {
    await show(tester, 'a a');
    await press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    await tester.enterText(find.byKey(const Key('find-field')), 'a');
    await tester.pumpAndSettle();
    ws.setTabReadOnly(0, true);
    await tester.tap(find.byKey(const Key('replace-all')));
    await tester.pumpAndSettle();
    expect(ws.text, 'a a');
    expect(status(), 'Read-only — Ctrl+L to unlock');
  });

  test('-r on the command line locks the files it opens', () {
    final ws2 = lib.newWorkspace();
    openFiles(ws2, tr, ['--read-only']);
    expect(ws2.tabReadOnly(0), isTrue, reason: 'the empty tab, as the console');
    ws2.dispose();

    openFiles(ws, tr, ['/tmp/aued-no-such-dir-x/a.txt', '-r']);
    expect(ws.tabCount, 1);
    expect(ws.tabReadOnly(0), isTrue);
    openFiles(ws, tr, ['/tmp/aued-no-such-dir-x/b.txt']);
    expect(ws.tabReadOnly(1), isFalse);
  });
}
