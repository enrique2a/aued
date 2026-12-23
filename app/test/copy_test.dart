// Mark, copy, paste and read-only in the app, with the real library and a
// stand-in for the system clipboard.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/tab_strip.dart';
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

  testWidgets('Ctrl+C with no mark and no selection copies the cursor\'s '
      'word, as Alt+W', (tester) async {
    await show(tester, 'hola mundo  ', cursor: 7);
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(clipboard, 'mundo');
    expect(status(), 'Copied word: mundo');
    expect(ws.cursor, 7, reason: 'the cursor stays');

    ws.cursor = 11;
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(status(), 'No word to copy');
    expect(clipboard, 'mundo');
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
    expect((clipboard, status()), ('tres', 'Copied line'));
    await press(tester, LogicalKeyboardKey.arrowUp, alt: true);
    expect((clipboard, status()), ('uno dos', 'Copied previous line'));
    await press(tester, LogicalKeyboardKey.arrowDown, alt: true);
    expect((clipboard, status()), ('cuatro', 'Copied next line'));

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

    imeCommit(s, 'x');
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

  bool enabled(WidgetTester tester, String key) => tester
      .widget<PopupMenuItem<void Function()>>(find.byKey(Key(key)))
      .enabled;

  /// A point on the first line, just after the boundary before `col`.
  Offset onText(WidgetTester tester, EditorViewState s, int col) =>
      Offset(s.textLeft + col * 15 + 2, TabStrip.height + 10);

  testWidgets('Ctrl+A selects all and Ctrl+X cuts it to the clipboard', (
    tester,
  ) async {
    await show(tester, 'uno dos');
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(status(), 'Nothing marked (press F8/Ctrl+K to mark)');
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    expect(ws.selectedText, 'uno dos');
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(clipboard, 'uno dos');
    expect(ws.text, '');
    expect(status(), 'Cut');
    await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(ws.text, 'uno dos', reason: 'one undo step');
  });

  testWidgets('a right-click shows the menu, greyed where it can\'t act', (
    tester,
  ) async {
    final s = await show(tester, 'uno dos');
    final g = await tester.startGesture(
      onText(tester, s, 1),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-cut')), findsOneWidget);
    expect(ws.cursor, 1, reason: 'moved where clicked');
    expect(enabled(tester, 'context-undo'), isTrue);
    expect(enabled(tester, 'context-redo'), isFalse);
    expect(enabled(tester, 'context-cut'), isFalse, reason: 'no selection');
    expect(enabled(tester, 'context-copy'), isTrue, reason: 'the word');
    expect(enabled(tester, 'context-paste'), isTrue);
    await tester.ensureVisible(find.byKey(const Key('context-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('context-select-all')));
    await tester.pumpAndSettle();
    expect(ws.selectedText, 'uno dos');

    // Inside the selection a right-click keeps it, so Cut acts on it.
    final g2 = await tester.startGesture(
      onText(tester, s, 2),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g2.up();
    await tester.pumpAndSettle();
    expect(enabled(tester, 'context-cut'), isTrue);
    await tester.tap(find.byKey(const Key('context-cut')));
    await tester.pumpAndSettle();
    expect(ws.text, '');
    expect(clipboard, 'uno dos');

    await g.down(onText(tester, s, 0));
    await g.up();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('context-paste')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('context-paste')));
    await tester.pumpAndSettle();
    expect(ws.text, 'uno dos');
  });

  testWidgets('a long press selects the word and shows the menu', (
    tester,
  ) async {
    final s = await show(tester, 'uno dos');
    final g = await tester.startGesture(
      onText(tester, s, 5),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await g.up();
    await tester.pumpAndSettle();
    expect(ws.selectedText, 'dos');
    expect(ws.cursor, 7, reason: 'the lift is not a tap');
    expect(enabled(tester, 'context-copy'), isTrue);
    await tester.tap(find.byKey(const Key('context-copy')));
    await tester.pumpAndSettle();
    expect(clipboard, 'dos');
  });

  testWidgets('the Menu key and Shift+F10 open the menu at the cursor; '
      'F10 alone is still help', (tester) async {
    final s = await show(tester, 'uno dos\ntres', cursor: 5);
    await press(tester, LogicalKeyboardKey.contextMenu);
    final word = find.byKey(const Key('context-copy-word'));
    expect(word, findsOneWidget);
    // Its left edge at the cursor, in "dos".
    final left = tester
        .getRect(find.byType(PopupMenuItem<void Function()>).first)
        .left;
    expect(left, closeTo(onText(tester, s, 5).dx, 16));
    await tester.tap(word);
    await tester.pumpAndSettle();
    expect((clipboard, status()), ('dos', 'Copied word'));

    await press(tester, LogicalKeyboardKey.f10, shift: true);
    expect(word, findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);
    expect(word, findsNothing);

    await press(tester, LogicalKeyboardKey.f10);
    expect(word, findsNothing);
    expect(find.text('This help'), findsOneWidget);
  });

  testWidgets('the menu copies the word and the line right-clicked', (
    tester,
  ) async {
    final s = await show(tester, 'uno dos\n\ntres');
    Future<void> menu(Offset at) async {
      final g = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
    }

    await menu(onText(tester, s, 5));
    await tester.tap(find.byKey(const Key('context-copy-word')));
    await tester.pumpAndSettle();
    expect((clipboard, status()), ('dos', 'Copied word'));

    await menu(onText(tester, s, 1));
    await tester.tap(find.byKey(const Key('context-copy-line')));
    await tester.pumpAndSettle();
    expect((clipboard, status()), ('uno dos', 'Copied line'));

    // The empty line: no word there, but a line.
    await menu(Offset(s.textLeft + 2, TabStrip.height + 21 + 10));
    expect(enabled(tester, 'context-copy-word'), isFalse);
    expect(enabled(tester, 'context-copy-line'), isTrue);
    await tester.tap(find.byKey(const Key('context-copy-line')));
    await tester.pumpAndSettle();
    expect(clipboard, '', reason: 'no line break, so nothing');

    // A locked tab copies all the same.
    ws.setTabReadOnly(0, true);
    await menu(onText(tester, s, 1));
    expect(enabled(tester, 'context-copy-word'), isTrue);
    await tester.tap(find.byKey(const Key('context-copy-word')));
    await tester.pumpAndSettle();
    expect(clipboard, 'uno');
  });

  testWidgets('a long press, then Copy word', (tester) async {
    final s = await show(tester, 'uno dos');
    final g = await tester.startGesture(
      onText(tester, s, 1),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await g.up();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('context-copy-word')));
    await tester.pumpAndSettle();
    expect(clipboard, 'uno');
  });

  testWidgets('in a locked tab the menu only copies and selects', (
    tester,
  ) async {
    final s = await show(tester, 'uno dos');
    ws.setTabReadOnly(0, true);
    ws.selectAll();
    final g = await tester.startGesture(
      onText(tester, s, 1),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    for (final key in ['undo', 'redo', 'cut', 'paste']) {
      expect(enabled(tester, 'context-$key'), isFalse, reason: key);
    }
    expect(enabled(tester, 'context-copy'), isTrue);
    expect(enabled(tester, 'context-select-all'), isTrue);
  });

  testWidgets('the menu selects the word or the line clicked', (tester) async {
    final s = await show(tester, 'uno dos\ntres');
    Future<void> menuAt(int col, String key) async {
      final g = await tester.startGesture(
        onText(tester, s, col),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    await menuAt(5, 'context-select-word');
    expect(ws.selectedText, 'dos');
    await menuAt(5, 'context-select-line');
    expect(ws.selectedText, 'uno dos\n');
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(ws.text, 'tres');
    expect(clipboard, 'uno dos\n');
  });

  testWidgets('the menus select from the cursor to the start or the end', (
    tester,
  ) async {
    final s = await show(tester, 'uno dos\ntres');
    Future<void> menuAt(int col, String key) async {
      final g = await tester.startGesture(
        onText(tester, s, col),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    await menuAt(4, 'context-select-to-start');
    expect(ws.selectedText, 'uno ');
    expect(ws.cursor, 4, reason: 'the cursor stays');
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(ws.text, 'dos\ntres');
    expect(clipboard, 'uno ');

    await menuAt(1, 'context-select-to-end');
    expect(ws.selectedText, 'os\ntres');
    await press(tester, LogicalKeyboardKey.delete);
    expect(ws.text, 'd');

    // The Edit menu does the same, at the cursor.
    ws.cursor = 1;
    await pickMenu(tester, 'menu-group-edit', 'context-select-to-start');
    expect(ws.selectedText, 'd');
    await press(tester, LogicalKeyboardKey.arrowRight);
    await pickMenu(tester, 'menu-group-edit', 'context-select-to-end');
    expect(ws.mark, isNull, reason: 'already at the end');
    await closeMenus(tester);
  });

  group('a selection is replaced', () {
    testWidgets('Backspace and Delete delete it as one undo step', (
      tester,
    ) async {
      await show(tester, 'uno dos');
      await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
      await press(tester, LogicalKeyboardKey.backspace);
      expect(ws.text, '');
      expect(ws.mark, isNull);
      await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
      expect(ws.text, 'uno dos');

      ws.cursor = 0;
      await press(tester, LogicalKeyboardKey.arrowRight, shift: true);
      await press(tester, LogicalKeyboardKey.arrowRight, shift: true);
      await press(tester, LogicalKeyboardKey.delete);
      expect(ws.text, 'o dos');
      await press(tester, LogicalKeyboardKey.delete);
      expect(ws.text, ' dos', reason: 'then one char at a time');
    });

    testWidgets('typing, Enter, a phone Backspace and pasting', (tester) async {
      final s = await show(tester, 'uno dos');
      await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
      imeCommit(s, 'x');
      await tester.pump();
      expect(ws.text, 'x');

      ws.insert(' tres');
      await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
      await press(tester, LogicalKeyboardKey.enter);
      expect(ws.text, '\n');

      ws.insert('cuatro');
      await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
      imeBackspace(s);
      await tester.pump();
      expect(ws.text, '', reason: 'the phone keyboard deletes it all');

      ws.insert('cinco');
      clipboard = 'seis';
      await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
      await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
      expect(ws.text, 'seis');
    });

    testWidgets('but not from the F8 mark', (tester) async {
      await show(tester, 'uno dos');
      await press(tester, LogicalKeyboardKey.f8);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await press(tester, LogicalKeyboardKey.backspace);
      expect(ws.text, 'uo dos');
      expect(ws.mark, 0, reason: 'still marked');
    });

    testWidgets('a locked tab keeps it', (tester) async {
      await show(tester, 'uno dos');
      await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
      ws.setTabReadOnly(0, true);
      await press(tester, LogicalKeyboardKey.backspace);
      expect(ws.text, 'uno dos');
      expect(ws.selectedText, 'uno dos');
    });
  });

  testWidgets('Copy line number: the line right-clicked', (tester) async {
    final s = await show(tester, 'uno\ndos\ntres\ncuatro');
    for (final row in [0, 2]) {
      final g = await tester.startGesture(
        Offset(s.textLeft + 2, TabStrip.height + row * 21 + 10),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('context-copy-line-number')));
      await tester.pumpAndSettle();
      expect(clipboard, '${row + 1}');
      expect(status(), 'Copied line number ${row + 1}');
    }
  });

  testWidgets('Copy line number of a selected line and of lines', (
    tester,
  ) async {
    final s = await show(tester, 'uno\ndos\ntres\ncuatro');
    Future<void> menu(int col, String key) async {
      final g = await tester.startGesture(
        Offset(s.textLeft + col * 15 + 2, TabStrip.height + 10),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    await menu(1, 'context-select-line');
    expect(ws.selectedText, 'uno\n');
    await menu(1, 'context-copy-line-number');
    expect(clipboard, '1', reason: 'the line break is still line 1');

    await menu(1, 'context-select-all');
    await menu(1, 'context-copy-line-number');
    expect(clipboard, '1-4');
    expect(status(), 'Copied line number 1-4');
  });
}
