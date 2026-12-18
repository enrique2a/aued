// Undo and Redo buttons in the tab strip, after Open and Save: always on
// a desktop, on a phone or tablet only from 520 px wide; greyed out with
// nothing to undo or redo, or on a locked tab.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  final undo = find.byKey(const Key('tab-undo'));
  final redo = find.byKey(const Key('tab-redo'));

  Future<void> show(WidgetTester tester, {Size? size}) async {
    if (size != null) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
    }
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, Finder button) =>
      tester.widget<IconButton>(button).onPressed != null;

  Future<void> tap(WidgetTester tester, Finder button) async {
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('after Open and Save; they undo and redo, greyed out with '
      'nothing to do', (tester) async {
    ws.insert('hola');
    await show(tester);
    final x = [
      for (final k in ['tab-open', 'tab-save', 'tab-undo', 'tab-redo'])
        tester.getCenter(find.byKey(Key(k))).dx,
    ];
    expect(x, orderedEquals([...x]..sort()));
    expect(tester.widget<IconButton>(undo).tooltip, 'Undo (Ctrl+Z)');
    expect(tester.widget<IconButton>(redo).tooltip, 'Redo (Ctrl+Y)');

    expect(enabled(tester, undo), isTrue);
    expect(enabled(tester, redo), isFalse);
    await tap(tester, undo);
    expect(ws.text, '');
    expect(enabled(tester, undo), isFalse);
    expect(enabled(tester, redo), isTrue);
    await tap(tester, redo);
    expect(ws.text, 'hola');
    expect(enabled(tester, redo), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a locked tab greys them out', (tester) async {
    ws.insert('hola');
    await show(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(ws.tabReadOnly(ws.activeTab), isTrue);
    expect(enabled(tester, undo), isFalse);
    expect(enabled(tester, redo), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a phone shows them from 520 px wide, not in portrait', (
    tester,
  ) async {
    await show(tester, size: const Size(412, 900));
    expect(undo, findsNothing);
    expect(redo, findsNothing);
    expect(find.byKey(const Key('tab-open')), findsOneWidget);

    tester.view.physicalSize = const Size(900, 412);
    await tester.pumpAndSettle();
    expect(undo, findsOneWidget);
    expect(redo, findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
