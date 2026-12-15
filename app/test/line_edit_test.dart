// Duplicate line (Ctrl+D) and Delete line (Ctrl+E): from the keys, the
// key bar's Ctrl, the Edit menu, the right-click menu and the edit panel;
// blocked in a locked tab.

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
import 'ime_helper.dart';
import 'menu_helper.dart';

const text = 'uno\ndos\ntres';

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  Future<EditorViewState> show(
    WidgetTester tester, {
    int cursor = 5,
    Map<String, String>? saved,
  }) async {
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

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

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
    await tap(tester, key);
  }

  testWidgets('Ctrl+D duplicates the line, Ctrl+E deletes it; each undoes '
      'in one step', (tester) async {
    await show(tester);
    await ctrl(tester, LogicalKeyboardKey.keyD);
    expect(ws.text, 'uno\ndos\ndos\ntres');
    expect(ws.cursorLineCol, (2, 1), reason: 'on the copy');
    await ctrl(tester, LogicalKeyboardKey.keyE);
    expect(ws.text, 'uno\ndos\ntres');
    expect(ws.cursorLineCol, (2, 1), reason: 'the same column below');
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(ws.text, 'uno\ndos\ndos\ntres');
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(ws.text, text);
  });

  testWidgets('the selected lines are duplicated, and stay selected', (
    tester,
  ) async {
    await show(tester, cursor: 0);
    await ctrl(tester, LogicalKeyboardKey.keyA);
    await ctrl(tester, LogicalKeyboardKey.keyD);
    expect(ws.text, '$text\n$text');
    expect(ws.selectedText, text, reason: 'the copy');
  });

  testWidgets('the key bar Ctrl then d or e acts the same', (tester) async {
    final s = await show(tester);
    await tap(tester, 'bar:keybar-ctrl');
    imeCommit(s, 'd');
    await tester.pumpAndSettle();
    expect(ws.text, 'uno\ndos\ndos\ntres', reason: 'no d typed');
    await tap(tester, 'bar:keybar-ctrl');
    imeCommit(s, 'e');
    await tester.pumpAndSettle();
    expect(ws.text, text);
  });

  testWidgets('in the Edit menu', (tester) async {
    await show(tester);
    await pickMenu(tester, 'menu-group-edit', 'context-duplicate-line');
    expect(ws.text, 'uno\ndos\ndos\ntres');
    await pickMenu(tester, 'menu-group-edit', 'context-delete-line');
    expect(ws.text, text);
  });

  testWidgets('in the right-click menu', (tester) async {
    final s = await show(tester);
    await contextMenu(tester, s, 'context-duplicate-line');
    expect(ws.text, 'uno\nuno\ndos\ntres', reason: 'the line clicked');
    await contextMenu(tester, s, 'context-delete-line');
    expect(ws.text, text);
  });

  testWidgets('in the edit panel', (tester) async {
    await show(tester, saved: {'edit_panel': 'on', 'key_bar': 'off'});
    await tap(tester, 'panel-button');
    await tap(tester, 'panel-section-2');
    await tap(tester, 'panel:context-duplicate-line');
    expect(ws.text, 'uno\ndos\ndos\ntres');
    await tap(tester, 'panel:context-delete-line');
    expect(ws.text, text);
  });

  testWidgets('a locked tab is left alone', (tester) async {
    await show(tester);
    ws.setTabReadOnly(ws.activeTab, true);
    await ctrl(tester, LogicalKeyboardKey.keyD);
    expect(ws.text, text);
    expect(status(), lib.translate('en', 'read-only-hint'));
    await ctrl(tester, LogicalKeyboardKey.keyE);
    expect(ws.text, text);
  });
}
