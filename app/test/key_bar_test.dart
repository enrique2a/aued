// The key bar above a phone's keyboard: its keys, the sticky Ctrl, Alt
// and Shift, letters typed with them, the keyboard and panel buttons,
// and the View menu's setting.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'ime_helper.dart';
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Map<String, String> saved;
  String? clipboard;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    saved = {};
    clipboard = null;
  });
  tearDown(() => ws.dispose());

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester, String text) async {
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
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  final bar = find.byKey(const Key('key-bar'));
  Finder key(String id) => find.byKey(Key('bar:$id'));

  Future<void> tap(WidgetTester tester, String id) async {
    await tester.tap(key(id));
    await tester.pumpAndSettle();
  }

  /// A letter typed on the phone's keyboard.
  Future<void> type(WidgetTester tester, EditorViewState s, String text) async {
    imeCommit(s, text);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'phones start with it and without the edit panel; desktops without it',
    (tester) async {
      await show(tester, 'abc');
      final phone = defaultTargetPlatform == TargetPlatform.android;
      expect(bar, phone ? findsOneWidget : findsNothing);
      expect(find.byKey(const Key('panel-button')), findsNothing);

      await pickMenu(tester, 'menu-group-view', 'menu-key-bar');
      expect(bar, phone ? findsNothing : findsOneWidget);
      expect(saved['key_bar'], phone ? 'off' : 'on');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('arrows, Home, End and Esc act as the keys', (tester) async {
    await show(tester, 'abc\nabc');
    await tap(tester, 'keybar-right');
    expect(ws.cursor, 1);
    await tap(tester, 'keybar-down');
    expect(ws.cursorLineCol, (1, 1));
    await tap(tester, 'keybar-end');
    expect(ws.cursorLineCol, (1, 3));
    await tap(tester, 'keybar-home');
    expect(ws.cursorLineCol, (1, 0));
    await tap(tester, 'keybar-left');
    expect(ws.cursorLineCol, (0, 3));
  });

  testWidgets('holding an arrow repeats it', (tester) async {
    await show(tester, 'abcdefghij');
    final g = await tester.startGesture(tester.getCenter(key('keybar-right')));
    await tester.pump(const Duration(milliseconds: 400 + 60 * 3 + 10));
    await g.up();
    await tester.pumpAndSettle();
    expect(ws.cursor, greaterThanOrEqualTo(4), reason: '1 then repeats');
  });

  testWidgets('Shift is on for the next key, then off; held, it stays on', (
    tester,
  ) async {
    await show(tester, 'abcdef');
    await tap(tester, 'keybar-shift');
    await tap(tester, 'keybar-right');
    expect(ws.selectedText, 'a');
    await tap(tester, 'keybar-right');
    expect(
      ws.selectedText,
      isNull,
      reason: 'Shift was for one key: a plain move ends the selection',
    );

    await tester.longPress(key('keybar-shift'));
    await tester.pumpAndSettle();
    ws.cursor = 0;
    await tap(tester, 'keybar-right');
    await tap(tester, 'keybar-right');
    expect(ws.selectedText, 'ab', reason: 'locked: both shifted');
    await tap(tester, 'keybar-shift');
    await tap(tester, 'keybar-right');
    expect(ws.selectedText, isNull, reason: 'a tap turned it off');
  });

  testWidgets('Ctrl then a typed letter runs the command, not the letter', (
    tester,
  ) async {
    final s = await show(tester, 'abc\nabc');
    await tap(tester, 'keybar-ctrl');
    await type(tester, s, 'b');
    expect(ws.text, 'abc\nabc', reason: 'no b typed');
    expect(ws.hasBlock, isTrue, reason: 'Ctrl+B');
    await type(tester, s, 'x');
    expect(ws.text, 'xabc\nabc', reason: 'Ctrl was for one key');

    // Ctrl with an arrow: a word at a time; Alt+Shift: a column.
    await tap(tester, 'keybar-esc');
    ws.cursor = 0;
    await tap(tester, 'keybar-alt');
    await tap(tester, 'keybar-shift');
    await tap(tester, 'keybar-down');
    expect(ws.blockBounds, (0, 1, 0, 0));
  });

  testWidgets('a locked tab still takes Ctrl then L, which unlocks it', (
    tester,
  ) async {
    final s = await show(tester, 'abc');
    await tap(tester, 'keybar-ctrl');
    await type(tester, s, 'l');
    expect(ws.tabReadOnly(ws.activeTab), isTrue);
    expect(ws.cursor, 0, reason: 'the letter moved nothing');
    await type(tester, s, 'x');
    expect(ws.text, 'abc', reason: 'locked: nothing typed');
    await tap(tester, 'keybar-ctrl');
    await type(tester, s, 'l');
    expect(ws.tabReadOnly(ws.activeTab), isFalse);
    await type(tester, s, 'x');
    expect(ws.text, 'xabc');
  });

  testWidgets('Undo and Paste', (tester) async {
    final s = await show(tester, '');
    await type(tester, s, 'hola');
    await tap(tester, 'context-undo');
    expect(ws.text, '');
    clipboard = 'mundo';
    await tap(tester, 'context-paste');
    expect(ws.text, 'mundo');
  });

  testWidgets('⌨ brings the keyboard back, and hides it when it is up', (
    tester,
  ) async {
    await show(tester, 'abc');
    tester.testTextInput.hide();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    await tap(tester, 'keybar-keyboard');
    expect(tester.testTextInput.isVisible, isTrue);

    // With the keyboard up (it takes the bottom of the screen).
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tap(tester, 'keybar-keyboard');
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('the panel button opens the edit panel and folds it', (
    tester,
  ) async {
    await show(tester, 'abc');
    await tap(tester, 'menu-edit-panel');
    expect(find.byKey(const Key('panel-close')), findsOneWidget);
    expect(saved['edit_panel'], 'on');
    await tap(tester, 'menu-edit-panel');
    expect(find.byKey(const Key('panel-close')), findsNothing);
  });
}
