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

  TextEditingDeltaInsertion typed(
    String old,
    String text, {
    bool compose = false,
  }) => TextEditingDeltaInsertion(
    oldText: old,
    textInserted: text,
    insertionOffset: old.length,
    selection: TextSelection.collapsed(offset: old.length + text.length),
    composing: compose
        ? TextRange(start: 0, end: old.length + text.length)
        : TextRange.empty,
  );

  group('typing', () {
    testWidgets('typed text goes into the document', (tester) async {
      final s = await show(tester, '');
      s.updateEditingValueWithDeltas([typed('', 'hola')]);
      await tester.pump();
      s.updateEditingValueWithDeltas([typed('', ' ñandú 🙂')]);
      await tester.pump();
      expect(ws.text, 'hola ñandú 🙂');
      expect(find.text('[Untitled]*'), findsOneWidget);
    });

    testWidgets('Chinese input: composing, then committing', (tester) async {
      final s = await show(tester, 'ab', cursor: 1);
      // Pinyin being typed: shown, not in the document.
      s.updateEditingValueWithDeltas([typed('', 'ni', compose: true)]);
      await tester.pump();
      s.updateEditingValueWithDeltas([typed('ni', 'hao', compose: true)]);
      await tester.pump();
      expect(s.preedit, 'nihao');
      expect(ws.text, 'ab');
      // A candidate is chosen: the pinyin is replaced and committed.
      s.updateEditingValueWithDeltas([
        const TextEditingDeltaReplacement(
          oldText: 'nihao',
          replacementText: '你好',
          replacedRange: TextRange(start: 0, end: 5),
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange.empty,
        ),
      ]);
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
      s.updateEditingValueWithDeltas([typed('', 'n', compose: true)]);
      await tester.pump();
      await press(tester, LogicalKeyboardKey.backspace);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(ws.text, 'ab');
      expect(ws.cursor, 1);
    });

    testWidgets('a phone keyboard deleting before its text deletes in the '
        'document', (tester) async {
      final s = await show(tester, 'abc', cursor: 3);
      s.updateEditingValueWithDeltas([
        const TextEditingDeltaDeletion(
          oldText: '',
          deletedRange: TextRange(start: 0, end: 1),
          selection: TextSelection.collapsed(offset: 0),
          composing: TextRange.empty,
        ),
      ]);
      await tester.pump();
      expect(ws.text, 'ab');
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
