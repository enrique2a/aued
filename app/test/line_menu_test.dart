// Go to line… and Copy line #… in the right-click (long-press) menu, and
// Copy line #… in the Edit menu and the edit panel: a number asked for,
// then the cursor goes there, or that line is copied with the cursor left
// where it was.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

const text = 'uno\ndos\ntres\ncuatro\ncinco';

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

  Future<EditorViewState> show(
    WidgetTester tester, {
    int cursor = 0,
    Map<String, String>? saved,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    ws.insert(text);
    ws.cursor = cursor;
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: saved == null ? null : Preferences.memory(saved),
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  String status() =>
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data!;

  /// A right-click on the first line, then the entry `key`.
  Future<void> contextMenu(
    WidgetTester tester,
    EditorViewState s,
    String key,
  ) async {
    final g = await tester.startGesture(
      Offset(s.textLeft + 2, TabStrip.height + 10),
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

  /// Types `number` in the open dialog `id` and presses OK, or Cancel.
  Future<void> answer(
    WidgetTester tester,
    String id,
    String number, {
    bool ok = true,
  }) async {
    expect(find.byKey(Key('$id-dialog')), findsOneWidget);
    await tester.enterText(find.byKey(Key('$id-field')), number);
    await tester.tap(
      ok
          ? find.byKey(Key('$id-ok'))
          : find.widgetWithText(TextButton, 'Cancel'),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Go to line from the menu moves the cursor', (tester) async {
    final s = await show(tester);
    await contextMenu(tester, s, 'context-goto-line');
    final field = tester.widget<TextField>(find.byKey(const Key('goto-field')));
    expect(field.controller!.text, '1', reason: 'the line clicked');
    await answer(tester, 'goto', '4');
    expect(ws.cursorLineCol.$1, 3);
  });

  testWidgets('Copy line # copies that line and leaves the cursor', (
    tester,
  ) async {
    final s = await show(tester, cursor: 5);
    await contextMenu(tester, s, 'context-copy-line-at');
    final cursor = ws.cursor;
    await answer(tester, 'copy-line', '3');
    expect(clipboard, 'tres', reason: 'without its line break');
    expect(status(), 'Copied line 3');
    expect(ws.cursor, cursor);
  });

  testWidgets('Copy line # keeps to the lines there are; Cancel copies '
      'nothing', (tester) async {
    final s = await show(tester);
    await contextMenu(tester, s, 'context-copy-line-at');
    await answer(tester, 'copy-line', '99');
    expect(clipboard, 'cinco', reason: 'the last line');

    clipboard = null;
    await contextMenu(tester, s, 'context-copy-line-at');
    await answer(tester, 'copy-line', '2', ok: false);
    expect(clipboard, isNull);
  });

  testWidgets('Copy line # in the Edit menu', (tester) async {
    await show(tester);
    await pickMenu(tester, 'menu-group-edit', 'context-copy-line-at');
    await answer(tester, 'copy-line', '2');
    expect(clipboard, 'dos');
  });

  testWidgets('Copy line # in the edit panel', (tester) async {
    await show(tester, saved: {'edit_panel': 'on', 'key_bar': 'off'});
    for (final key in ['panel-button', 'panel-section-1']) {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(
      find.byKey(const Key('panel:context-copy-line-at')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('panel:context-copy-line-at')));
    await tester.pumpAndSettle();
    await answer(tester, 'copy-line', '5');
    expect(clipboard, 'cinco');
  });
}
