// The editing widget, with the real library. In tests every character is
// a square as wide as the font size (15 px), and a row is 15 * 1.4 = 21 px
// high, so positions on screen can be computed exactly.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'ime_helper.dart';

const double charW = 15;
const double rowH = 21;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  String Function(String, [Map<String, String>]) trIn(String lang) =>
      (key, [args = const {}]) => lib.translate(lang, key, args);

  /// Shows `text` in the editor with the cursor at `cursor` (default: 0).
  Future<EditorViewState> show(
    WidgetTester tester,
    String text, {
    int cursor = 0,
    String lang = 'en',
  }) async {
    ws.insert(text);
    ws.cursor = cursor;
    await tester.pumpWidget(EditorApp(workspace: ws, tr: trIn(lang)));
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  /// The screen point of the middle of `col`, `row` (0-based) of the text,
  /// which starts below the tab strip.
  Offset at(EditorViewState s, int col, int row) => Offset(
    s.textLeft + col * charW + charW / 2,
    TabStrip.height + row * rowH + rowH / 2,
  );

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
    await tester.pump();
  }

  group('typing', () {
    testWidgets('typed text goes into the document', (tester) async {
      final s = await show(tester, '');
      imeCommit(s, 'hola');
      await tester.pump();
      imeCommit(s, ' ñandú 🙂');
      await tester.pump();
      expect(ws.text, 'hola ñandú 🙂');
      expect(find.text('[Untitled]*'), findsOneWidget);
    });

    testWidgets('Chinese input: composing, then committing', (tester) async {
      final s = await show(tester, 'ab', cursor: 1);
      // Pinyin being typed: shown, not in the document.
      imeCompose(s, 'ni');
      await tester.pump();
      imeCompose(s, 'nihao');
      await tester.pump();
      expect(s.preedit, 'nihao');
      expect(ws.text, 'ab');
      expect(ws.cursor, 1);
      // A candidate is chosen: the pinyin is replaced and committed.
      imeCommit(s, '你好');
      await tester.pump();
      expect(s.preedit, '');
      expect(ws.text, 'a你好b');
      expect(ws.cursor, 3);
      ws.undo();
      expect(ws.text, 'ab', reason: 'one undo step');
    });

    testWidgets('keys are left to the input method while composing', (
      tester,
    ) async {
      final s = await show(tester, 'ab', cursor: 1);
      imeCompose(s, 'n');
      await tester.pump();
      await press(tester, LogicalKeyboardKey.backspace);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(ws.text, 'ab');
      expect(ws.cursor, 1);
    });

    testWidgets('the keyboard sees the line around the cursor, and follows '
        'the editor', (tester) async {
      final s = await show(tester, 'uno\ndos tres\ncuatro', cursor: 6);
      expect(imeValue(s).text, 'dos tres');
      expect(imeValue(s).selection, const TextSelection.collapsed(offset: 2));
      await press(tester, LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(tester.testTextInput.editingState?['text'], 'cuatro');
      await press(tester, LogicalKeyboardKey.arrowRight, shift: true);
      expect(imeValue(s).selection.isCollapsed, isFalse, reason: 'selected');
    });

    testWidgets('the input method is told which window the editor is in', (
      tester,
    ) async {
      // Windows refuses a client without one: no typing at all.
      await show(tester, 'abc', cursor: 3);
      expect(tester.testTextInput.setClientArgs?['viewId'], tester.view.viewId);
    });

    testWidgets('Backspace from the phone keyboard', (tester) async {
      final s = await show(tester, 'abc', cursor: 3);
      imeBackspace(s);
      await tester.pump();
      expect(ws.text, 'ab');
      expect(ws.cursor, 2);
    });

    testWidgets('a suggestion or a correction replaces the word before the '
        'cursor, as one undo step', (tester) async {
      final s = await show(tester, 'uno\nI saw teh ', cursor: 14);
      imeReplace(s, 6, 9, 'the', cursor: 10);
      await tester.pump();
      expect(ws.text, 'uno\nI saw the ');
      expect(ws.cursor, 14);
      ws.undo();
      expect(ws.text, 'uno\nI saw teh ');
    });

    testWidgets('a word the keyboard marks for suggestions stays in the '
        'document; the one chosen replaces it', (tester) async {
      final s = await show(tester, 'I saw teh cat', cursor: 8);
      imeMark(s, 6, 9);
      await tester.pump();
      expect(ws.text, 'I saw teh cat', reason: 'nothing changes');
      expect(s.preedit, '');
      expect(ws.cursor, 8);
      await tester.pump();
      expect(
        imeValue(s).composing,
        const TextRange(start: 6, end: 9),
        reason: 'still marked for the keyboard',
      );
      imeCommit(s, 'the'); // replaces the marked word
      await tester.pump();
      expect(ws.text, 'I saw the cat');
      expect(ws.cursor, 9);
      ws.undo();
      expect(ws.text, 'I saw teh cat');
    });

    testWidgets('a sentence from voice goes in at the cursor', (tester) async {
      final s = await show(tester, 'Hola. ', cursor: 6);
      imeCommit(s, '¿Cómo estás? 🙂');
      await tester.pump();
      expect(ws.text, 'Hola. ¿Cómo estás? 🙂');
      expect(ws.cursor, ws.lengthChars);
    });

    testWidgets('the keyboard moves the cursor (a swipe on the space bar)', (
      tester,
    ) async {
      final s = await show(tester, 'a🙂b\ncd', cursor: 0);
      imeMove(s, 3); // after 🙂, two UTF-16 units
      await tester.pump();
      expect(ws.cursor, 2);
    });

    testWidgets('the newline action inserts a line break', (tester) async {
      final s = await show(tester, 'ab', cursor: 1);
      s.performAction(TextInputAction.newline);
      expect(ws.text, 'a\nb');
    });
  });

  group('keys', () {
    testWidgets('editing and moving', (tester) async {
      await show(tester, 'uno dos', cursor: 7);
      await press(tester, LogicalKeyboardKey.backspace);
      expect(ws.text, 'uno do');
      await press(tester, LogicalKeyboardKey.home);
      await press(tester, LogicalKeyboardKey.delete);
      expect(ws.text, 'no do');
      await press(tester, LogicalKeyboardKey.end);
      await press(tester, LogicalKeyboardKey.enter);
      expect(ws.text, 'no do\n');
      await press(tester, LogicalKeyboardKey.arrowLeft, ctrl: true);
      expect(ws.cursor, 3, reason: 'Ctrl+← goes to the previous word');
      await press(tester, LogicalKeyboardKey.home, ctrl: true);
      expect(ws.cursor, 0);
      await press(tester, LogicalKeyboardKey.tab);
      expect(ws.text, 'no do\n', reason: 'Tab inserts nothing');
    });

    testWidgets('Ctrl+Z and Ctrl+Y undo and redo', (tester) async {
      await show(tester, 'abc', cursor: 3);
      await press(tester, LogicalKeyboardKey.backspace);
      await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
      expect(ws.text, 'abc');
      await press(tester, LogicalKeyboardKey.keyY, ctrl: true);
      expect(ws.text, 'ab');
      await press(tester, LogicalKeyboardKey.keyY, ctrl: true);
      expect(find.text('Nothing to redo'), findsOneWidget);
    });

    testWidgets('Ctrl+S on an untitled document opens Save as', (tester) async {
      final s = await show(tester, 'x', lang: 'es');
      await press(tester, LogicalKeyboardKey.keyS, ctrl: true);
      expect(s.browser, isNotNull);
      expect(find.textContaining('Escribe un nombre'), findsOneWidget);
    });

    testWidgets('↑/↓ keep the column across shorter lines', (tester) async {
      await show(tester, 'abcdef\nab\nabcdef', cursor: 5);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(ws.cursor, 9, reason: 'end of "ab"');
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(ws.cursor, 15, reason: 'back to column 5');
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(ws.cursor, 5);
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(ws.cursor, 5, reason: 'already on the first row');
    });

    testWidgets('↑/↓ move by wrapped row', (tester) async {
      final s = await show(tester, 'a' * 120, cursor: 3);
      final perRow = ((800 - s.textLeft - 8) / charW).floor();
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(ws.cursor, perRow + 3, reason: 'same line, next row');
    });

    testWidgets('Shift+arrows select; a plain move ends it', (tester) async {
      await show(tester, 'hola mundo', cursor: 0);
      await press(tester, LogicalKeyboardKey.arrowRight, shift: true);
      await press(
        tester,
        LogicalKeyboardKey.arrowRight,
        ctrl: true,
        shift: true,
      );
      expect(ws.mark, 0);
      expect(ws.selectedText, 'hola ');
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(ws.mark, isNull);
    });
  });

  group('pointer', () {
    testWidgets('a click moves the cursor', (tester) async {
      final s = await show(tester, 'hola mundo\nsegunda');
      await tester.tapAt(at(s, 3, 0) - const Offset(charW / 2 - 1, 0));
      await tester.pump();
      expect(ws.cursor, 3);
      await tester.tapAt(at(s, 2, 1));
      await tester.pump();
      expect(ws.cursor, 11 + 3, reason: 'nearest caret: after "seg"');
      await tester.tapAt(const Offset(400, 300));
      await tester.pump();
      expect(ws.cursor, ws.lengthChars, reason: 'below the text: the end');
    });

    testWidgets('a mouse drag selects', (tester) async {
      final s = await show(tester, 'hola mundo');
      await tester.dragFrom(
        at(s, 5, 0) - const Offset(charW / 2 - 1, 0),
        const Offset(5 * charW, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(ws.selectedText, 'mundo');
    });

    for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
      testWidgets('a double click selects a word (${kind.name})', (
        tester,
      ) async {
        final s = await show(tester, 'hola mundo');
        Future<void> click(Offset where, Duration time) async {
          final g = await tester.createGesture(
            kind: kind,
            buttons: kPrimaryButton,
          );
          await g.down(where, timeStamp: time);
          await g.up(timeStamp: time);
          await tester.pump();
        }

        // The press time counts for a mouse, the lift time for a finger;
        // both are the same here.
        await click(at(s, 7, 0), const Duration(seconds: 1));
        await click(at(s, 7, 0), const Duration(seconds: 1, milliseconds: 200));
        expect(ws.selectedText, 'mundo');
        await click(at(s, 1, 0), const Duration(seconds: 2));
        expect(ws.mark, isNull, reason: 'a click ends it');
        await click(at(s, 1, 0), const Duration(seconds: 3));
        expect(ws.mark, isNull, reason: 'too slow for a double click');
      });
    }

    testWidgets('a mouse click moves the cursor as soon as it goes down', (
      tester,
    ) async {
      final s = await show(tester, 'hola mundo');
      final g = await tester.startGesture(
        at(s, 3, 0) - const Offset(charW / 2 - 1, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(ws.cursor, 3);
      await g.up();
    });

    testWidgets('a finger drag scrolls instead of selecting', (tester) async {
      final s = await show(
        tester,
        List.generate(200, (i) => 'line $i').join('\n'),
      );
      await tester.dragFrom(
        const Offset(300, 400),
        const Offset(0, -10 * rowH),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(ws.mark, isNull);
      expect(s.topLine, greaterThanOrEqualTo(8));
    });

    testWidgets('the wheel scrolls and stops at the end', (tester) async {
      final s = await show(
        tester,
        List.generate(200, (i) => 'line $i').join('\n'),
      );
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(300, 300)));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 10 * rowH)));
      await tester.pump();
      expect(s.topLine, 10);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 1e6)));
      await tester.pump();
      expect(s.visibleLines().last, 199);
      expect(s.topLine, greaterThan(150), reason: 'not past the end');
    });
  });

  testWidgets('scrolling a long document keeps only the lines near the '
      'view laid out', (tester) async {
    final s = await show(
      tester,
      List.generate(5000, (i) => 'line $i').join('\n'),
    );
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(const Offset(300, 300)));
    for (var i = 0; i < 60; i++) {
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 80 * rowH)));
      await tester.pump();
    }
    expect(s.topLine, greaterThan(4000));
    expect(s.layoutCount, lessThanOrEqualTo(1000 + 100));
    expect(s.visibleLines().first, s.topLine, reason: 'still drawn');
  });

  group('view', () {
    testWidgets('the cursor stays in view', (tester) async {
      final s = await show(
        tester,
        List.generate(200, (i) => 'line $i').join('\n'),
      );
      expect(s.visibleLines().first, 0);
      await press(tester, LogicalKeyboardKey.end, ctrl: true);
      expect(s.visibleLines(), contains(199));
      await press(tester, LogicalKeyboardKey.pageUp);
      final (line, _) = ws.cursorLineCol;
      expect(s.visibleLines(), contains(line));
      expect(line, lessThan(199));
    });

    testWidgets('only the visible lines are laid out', (tester) async {
      final s = await show(
        tester,
        List.generate(5000, (i) => 'line $i').join('\n'),
      );
      expect(s.visibleLines().length, lessThan(40));
    });

    testWidgets('a message replaces the file name until the next action', (
      tester,
    ) async {
      ws.insert('x');
      await tester.pumpWidget(
        EditorApp(workspace: ws, tr: trIn('en'), message: 'Hello'),
      );
      expect(find.text('Hello'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(find.text('[Untitled]*'), findsOneWidget);
    });
  });
}
