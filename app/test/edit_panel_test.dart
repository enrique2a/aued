// The floating edit panel: Move, Select and Edit buttons for fingers.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/touch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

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

  Future<void> show(WidgetTester tester, String text, {int cursor = 0}) async {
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
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, {int section = 0}) async {
    await tap(tester, 'panel-button');
    await tap(tester, 'panel-section-$section');
  }

  bool enabled(WidgetTester tester, String id) =>
      tester
          .widget<InkWell>(
            find.descendant(
              of: find.byKey(Key('panel:$id')),
              matching: find.byType(InkWell),
            ),
          )
          .onTap !=
      null;

  testWidgets('Move: the buttons move the cursor and the editor keeps the '
      'focus', (tester) async {
    await show(tester, 'uno dos\ntres');
    final focus = FocusManager.instance.primaryFocus;
    expect(focus, isNotNull);
    expect(find.byKey(const Key('edit-panel')), findsNothing);
    await open(tester);
    expect(find.byKey(const Key('edit-panel')), findsOneWidget);

    await tap(tester, 'panel:panel-right');
    expect(ws.cursor, 1);
    await tap(tester, 'panel:panel-word-right');
    expect(ws.cursor, 4, reason: 'the next word');
    await tap(tester, 'panel:panel-down');
    expect(ws.cursorLineCol, (1, 4));
    await tap(tester, 'panel:panel-line-start');
    expect(ws.cursorLineCol, (1, 0));
    await tap(tester, 'panel:panel-document-end');
    expect(ws.cursor, ws.lengthChars);
    await tap(tester, 'panel:panel-document-start');
    expect(ws.cursor, 0);
    expect(FocusManager.instance.primaryFocus, same(focus));

    await tap(tester, 'panel-close');
    expect(find.byKey(const Key('edit-panel')), findsNothing);
    expect(find.byKey(const Key('panel-button')), findsOneWidget);
  });

  testWidgets('an arrow repeats while held, as a key does', (tester) async {
    await show(tester, 'a' * 40);
    await open(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('panel:panel-right'))),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(ws.cursor, 1, reason: 'once at once');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 130));
    final held = ws.cursor;
    expect(held, greaterThan(2));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ws.cursor, held, reason: 'stops when let go');
  });

  testWidgets('Select and Edit: mark, copy, cut, paste, delete, undo', (
    tester,
  ) async {
    await show(tester, 'uno dos');
    await open(tester, section: 2);
    expect(enabled(tester, 'context-copy'), isFalse);
    expect(enabled(tester, 'context-cut'), isFalse);
    expect(enabled(tester, 'context-undo'), isTrue);

    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:panel-mark');
    expect(ws.mark, 0);
    await tap(tester, 'panel-section-0');
    await tap(tester, 'panel:panel-word-right');
    await tap(tester, 'panel-section-2');
    expect(enabled(tester, 'context-copy'), isTrue);
    await tap(tester, 'panel:context-copy');
    expect(clipboard, 'uno ', reason: 'to the next word');

    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:context-select-word');
    await tap(tester, 'panel-section-2');
    await tap(tester, 'panel:context-cut');
    expect(ws.text, 'uno ');
    await tap(tester, 'panel:context-paste');
    await tester.pumpAndSettle();
    expect(ws.text, 'uno dos');
    ws.cursor = 0;
    await tap(tester, 'panel:panel-delete');
    expect(ws.text, 'no dos');
    await tap(tester, 'panel:context-undo');
    expect(ws.text, 'uno dos');

    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:panel-copy-line');
    expect(clipboard, 'uno dos\n', reason: 'as Alt+L, with its break');
  });

  testWidgets('the panel is dragged by its handle', (tester) async {
    await show(tester, 'uno');
    await open(tester);
    final before = tester.getTopLeft(find.byKey(const Key('edit-panel')));
    await tester.drag(
      find.byKey(const Key('panel-handle')),
      const Offset(-100, -80),
    );
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(find.byKey(const Key('edit-panel')));
    // Less the slop the drag spends before it starts.
    expect(before.dx - after.dx, inInclusiveRange(70, 100));
    expect(before.dy - after.dy, inInclusiveRange(50, 80));
  });

  testWidgets(
    'the menu turns it off and on, saved; desktops start '
    'without it',
    (tester) async {
      await show(tester, 'uno');
      final desktop = !touchPlatform;
      final button = find.byKey(const Key('panel-button'));
      expect(button, desktop ? findsNothing : findsOneWidget);
      await tap(tester, 'menu');
      await tester.ensureVisible(find.byKey(const Key('menu-edit-panel')));
      await tester.pumpAndSettle();
      await tap(tester, 'menu-edit-panel');
      expect(button, desktop ? findsOneWidget : findsNothing);
      expect(saved['edit_panel'], desktop ? 'on' : 'off');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('a saved choice wins over the platform default', (tester) async {
    saved['edit_panel'] = 'off';
    await show(tester, 'uno');
    expect(find.byKey(const Key('panel-button')), findsNothing);
  });
}
