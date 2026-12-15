// One way in for keys: the keyboard's and the coming key bar's run the
// same commands through EditorViewState.runKey.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/key_press.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  group('a character typed with the key bar\'s Ctrl or Alt', () {
    test('is the key that types it', () {
      final s = KeyPress.forCharacter('s', ctrl: true)!;
      expect(s.key, LogicalKeyboardKey.keyS);
      expect((s.ctrl, s.shift, s.alt), (true, false, false));
      expect(KeyPress.forCharacter('9')!.key, LogicalKeyboardKey.digit9);
      expect(KeyPress.forCharacter('=')!.key, LogicalKeyboardKey.equal);
      expect(KeyPress.forCharacter('-')!.key, LogicalKeyboardKey.minus);
      expect(KeyPress.forCharacter('+')!.key, LogicalKeyboardKey.add);
    });

    test('an uppercase letter means Shift', () {
      final s = KeyPress.forCharacter('S', ctrl: true)!;
      expect(s.key, LogicalKeyboardKey.keyS);
      expect(s.shift, isTrue);
    });

    test('anything else is typed as usual', () {
      expect(KeyPress.forCharacter('ñ'), isNull);
      expect(KeyPress.forCharacter('你'), isNull);
      expect(KeyPress.forCharacter('ab'), isNull);
      expect(KeyPress.forCharacter(''), isNull);
    });
  });

  group('runKey', () {
    late AuedLib lib;
    late Workspace ws;

    setUpAll(() => lib = loadLib());
    setUp(() => ws = lib.newWorkspace());
    tearDown(() => ws.dispose());

    String tr(String key, [Map<String, String> args = const {}]) =>
        lib.translate('en', key, args);

    Future<EditorViewState> show(WidgetTester tester, String text) async {
      ws.insert(text);
      ws.cursor = 0;
      await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
      await tester.pump();
      return tester.state<EditorViewState>(find.byType(EditorView));
    }

    Future<bool> run(
      WidgetTester tester,
      EditorViewState s,
      KeyPress press,
    ) async {
      final done = s.runKey(press);
      await tester.pumpAndSettle();
      return done;
    }

    testWidgets('moves, selects and edits as the keys do', (tester) async {
      final s = await show(tester, 'abc\nabc');
      expect(
        await run(tester, s, const KeyPress(LogicalKeyboardKey.end)),
        isTrue,
      );
      expect(ws.cursor, 3);
      await run(
        tester,
        s,
        const KeyPress(LogicalKeyboardKey.home, shift: true),
      );
      expect(ws.selectedText, 'abc', reason: 'Shift selects');
      await run(tester, s, const KeyPress(LogicalKeyboardKey.backspace));
      expect(ws.text, '\nabc');
      await run(tester, s, KeyPress.forCharacter('z', ctrl: true)!);
      expect(ws.text, 'abc\nabc', reason: 'Ctrl + z undoes');
    });

    testWidgets('Ctrl + b starts a column selection, Alt + Shift + arrows '
        'draw one', (tester) async {
      final s = await show(tester, 'abc\nabc');
      await run(tester, s, KeyPress.forCharacter('b', ctrl: true)!);
      expect(ws.hasBlock, isTrue);
      await run(tester, s, const KeyPress(LogicalKeyboardKey.escape));
      expect(ws.hasBlock, isFalse);
      await run(
        tester,
        s,
        const KeyPress(LogicalKeyboardKey.arrowDown, alt: true, shift: true),
      );
      expect(ws.blockBounds, (0, 1, 0, 0));
    });

    testWidgets('tab keys work too: Ctrl + t opens a tab', (tester) async {
      final s = await show(tester, 'abc');
      expect(
        await run(tester, s, KeyPress.forCharacter('t', ctrl: true)!),
        isTrue,
      );
      expect(ws.tabCount, 2);
    });

    testWidgets('a plain character is left to the input method', (
      tester,
    ) async {
      final s = await show(tester, 'abc');
      expect(await run(tester, s, KeyPress.forCharacter('x')!), isFalse);
      expect(ws.text, 'abc');
    });
  });
}
