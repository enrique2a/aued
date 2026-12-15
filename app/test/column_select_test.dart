// Column selection in the app: keys, the mouse, the menus and the edit
// panel, with the real library and a stand-in for the system clipboard.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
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

  /// Text typed through the input method, as a keyboard or a phone does.
  Future<void> type(WidgetTester tester, EditorViewState s, String text) async {
    s.updateEditingValueWithDeltas([
      TextEditingDeltaInsertion(
        oldText: '',
        textInserted: text,
        insertionOffset: 0,
        selection: TextSelection.collapsed(offset: text.length),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
  }

  String status() =>
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data!;

  testWidgets('Alt+Shift+arrows draw one; typing and Backspace act on every '
      'line; Esc ends it', (tester) async {
    final s = await show(tester, 'abc\nabc\nabc');
    await press(tester, LogicalKeyboardKey.arrowDown, alt: true, shift: true);
    await press(tester, LogicalKeyboardKey.arrowDown, alt: true, shift: true);
    expect(ws.blockBounds, (0, 2, 0, 0));
    expect(
      status(),
      endsWith(
        '-- COLUMNS --  type on every line  '
        'Ctrl+C copy  Esc cancel',
      ),
    );

    await type(tester, s, '- ');
    expect(ws.text, '- abc\n- abc\n- abc');
    await press(tester, LogicalKeyboardKey.backspace);
    expect(ws.text, '-abc\n-abc\n-abc');
    await press(tester, LogicalKeyboardKey.delete);
    expect(ws.text, '-bc\n-bc\n-bc');

    await press(tester, LogicalKeyboardKey.escape);
    expect(ws.hasBlock, isFalse);
    await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(ws.text, '-abc\n-abc\n-abc', reason: 'Delete was one step');
  });

  testWidgets('Ctrl+B and the arrows; Ctrl+C copies, Ctrl+X cuts', (
    tester,
  ) async {
    await show(tester, 'abcd\nefgh\nijkl', cursor: 1);
    await press(tester, LogicalKeyboardKey.keyB, ctrl: true);
    expect(ws.hasBlock, isTrue);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(ws.blockBounds, (0, 1, 1, 3));
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(clipboard, 'bc\nfg');
    expect(status(), 'Copied');
    expect(ws.hasBlock, isFalse);

    // Again, down to the last line, and cut.
    ws.cursor = 1;
    await press(tester, LogicalKeyboardKey.keyB, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(clipboard, 'b\nf\nj');
    expect(ws.text, 'acd\negh\nikl');
    expect(status(), 'Cut');

    // A plain Shift move ends it and selects as usual.
    await press(tester, LogicalKeyboardKey.arrowRight, shift: true);
    expect(ws.hasBlock, isFalse);
    expect(ws.mark, isNotNull);
  });

  testWidgets('Ctrl+V puts one line on each, or the same on every line', (
    tester,
  ) async {
    await show(tester, 'a\nb\nc');
    clipboard = '1\n2\n3';
    await press(tester, LogicalKeyboardKey.keyB, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(ws.text, '1a\n2b\n3c');
    expect(ws.hasBlock, isFalse);

    clipboard = '#';
    ws.cursor = 0;
    await press(tester, LogicalKeyboardKey.keyB, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(ws.text, '#1a\n#2b\n3c');
  });

  testWidgets('Enter ends it and breaks the line as usual', (tester) async {
    await show(tester, 'ab\nab', cursor: 1);
    await press(tester, LogicalKeyboardKey.arrowDown, alt: true, shift: true);
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.hasBlock, isFalse);
    expect(ws.text, 'ab\na\nb');
  });

  testWidgets(
    'Alt+drag with the mouse draws one, past the end of short lines',
    (tester) async {
      final s = await show(tester, 'abcdef\nab\nabcdef');
      Offset at(int line, int col) =>
          Offset(s.textLeft + col * 15 + 2, TabStrip.height + 10 + line * 21);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      final g = await tester.startGesture(
        at(0, 1),
        kind: PointerDeviceKind.mouse,
      );
      await g.moveTo(at(2, 4));
      await g.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(ws.blockBounds, (0, 2, 1, 4));
      expect(ws.blockText, 'bcd\nb\nbcd');

      // Past the end of the short line: its columns count.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      final h = await tester.startGesture(
        at(1, 4),
        kind: PointerDeviceKind.mouse,
      );
      await h.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(ws.blockBounds, (1, 1, 4, 4));

      // A plain click ends it.
      await tester.tapAt(at(0, 0), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(ws.hasBlock, isFalse);
    },
  );

  testWidgets('the Edit menu, the right-click menu and the panel start it', (
    tester,
  ) async {
    await show(tester, 'abc\nabc');
    await pickMenu(tester, 'menu-group-edit', 'context-column-select');
    expect(ws.hasBlock, isTrue);
    await pickMenu(tester, 'menu-group-edit', 'context-column-select');
    expect(ws.hasBlock, isFalse);

    final g = await tester.startGesture(
      tester.getCenter(find.byType(EditorView)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('context-column-select')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('context-column-select')));
    await tester.pumpAndSettle();
    expect(ws.hasBlock, isTrue);

    await press(tester, LogicalKeyboardKey.escape);
    ws.cursor = 0; // the right-click moved it
    // On a phone the key bar's button opens the panel.
    await tester.tap(find.byKey(const Key('bar:menu-edit-panel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('panel-section-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('panel:context-column-select')));
    await tester.pumpAndSettle();
    expect(ws.hasBlock, isTrue);
    // The panel's arrows grow it.
    await tester.tap(find.byKey(const Key('panel-section-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('panel:panel-right')));
    await tester.pumpAndSettle();
    expect(ws.blockBounds, (0, 0, 0, 1));
  });

  testWidgets('a locked document can be selected and copied, not changed', (
    tester,
  ) async {
    final s = await show(tester, 'ab\nab');
    ws.setTabReadOnly(0, true);
    await press(tester, LogicalKeyboardKey.arrowDown, alt: true, shift: true);
    await press(tester, LogicalKeyboardKey.arrowRight, alt: true, shift: true);
    await type(tester, s, 'x');
    await press(tester, LogicalKeyboardKey.backspace);
    expect(ws.text, 'ab\nab');
    await press(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(clipboard, 'a\na');
  });
}
