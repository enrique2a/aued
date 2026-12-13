// Save as in the app, with the real library and a temporary folder.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    // Canonical, as the browser shows canonical folders.
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_save_as_')
          .resolveSymbolicLinksSync(),
    );
    Directory('${dir.path}/docs').createSync();
    File('${dir.path}/existe.txt').writeAsStringSync('vieja');
    File('${dir.path}/base.txt').writeAsStringSync('base');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<EditorViewState> show(
    WidgetTester tester, {
    String lang = 'en',
  }) async {
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate(lang, key, args),
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  /// Opens base.txt in the temporary folder, as the only tab.
  void openBase() {
    ws.open('${dir.path}/base.txt');
    ws.closeTab(0);
  }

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

  Future<void> typeName(WidgetTester tester, String name) async {
    await tester.enterText(find.byKey(const Key('browser-field')), name);
    await tester.pump();
  }

  final question = find.byKey(const Key('question'));

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  testWidgets('Ctrl+S on an untitled document opens Save as', (tester) async {
    final s = await show(tester);
    ws.insert('hola');
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true);
    expect(s.saveBrowser, isNotNull);
    expect(status(), startsWith('Type a name'));

    // A typed full path saves there.
    final path = '${dir.path}/nueva ñ 你好.txt';
    await typeName(tester, path);
    await press(tester, LogicalKeyboardKey.enter);
    expect(File(path).readAsStringSync(), 'hola');
    expect(s.saveBrowser, isNull, reason: 'closed after saving');
    expect(status(), 'Saved as nueva ñ 你好.txt');
    expect(ws.tabPath(0), path);
    expect(ws.isDirty, isFalse);
  });

  testWidgets('Ctrl+Shift+S starts in the file\'s folder and saves a copy', (
    tester,
  ) async {
    openBase();
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    final b = s.saveBrowser!;
    expect(b.dir, dir.path);
    expect(b.rows.map((r) => r.text), ['', 'docs', 'base.txt', 'existe.txt']);
    await typeName(tester, 'copia.txt');
    expect(b.rows.first, const BrowserRow(RowKind.saveHere, 'copia.txt'));
    await press(tester, LogicalKeyboardKey.enter);
    expect(File('${dir.path}/copia.txt').readAsStringSync(), 'base');
    expect(ws.tabPath(0), '${dir.path}/copia.txt');
  });

  testWidgets('an existing file: No goes back, Yes overwrites', (tester) async {
    openBase();
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    await press(tester, LogicalKeyboardKey.end); // nothing: End is the field's
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown); // existe.txt
    await press(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(question, findsOneWidget);
    expect(find.text('existe.txt exists. Overwrite? (y/n)'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(question, findsNothing);
    expect(s.saveBrowser, isNotNull, reason: 'back to picking');
    expect(File('${dir.path}/existe.txt').readAsStringSync(), 'vieja');

    // No has the focus: Enter is no. Esc is no too.
    for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.escape]) {
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(question, findsOneWidget);
      await press(tester, key);
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(s.saveBrowser, isNotNull);
      expect(File('${dir.path}/existe.txt').readAsStringSync(), 'vieja');
    }

    // The field has the keys again.
    await press(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('yes')));
    await tester.pumpAndSettle();
    expect(File('${dir.path}/existe.txt').readAsStringSync(), 'base');
    expect(s.saveBrowser, isNull);
    expect(status(), 'Saved as existe.txt');
  });

  testWidgets('in Spanish, s answers yes', (tester) async {
    openBase();
    final s = await show(tester, lang: 'es');
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    await typeName(tester, 'existe.txt');
    await press(tester, LogicalKeyboardKey.arrowDown); // the matching file
    await press(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      find.text('existe.txt ya existe. ¿Reemplazarlo? (s/n)'),
      findsOneWidget,
    );
    expect(find.text('Sí'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(File('${dir.path}/existe.txt').readAsStringSync(), 'base');
    expect(s.saveBrowser, isNull);
    expect(status(), 'Guardado como existe.txt');
  });

  testWidgets('folders: Enter goes in, Backspace up; a folder name is '
      'refused', (tester) async {
    openBase();
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    await press(tester, LogicalKeyboardKey.arrowDown); // docs/
    await press(tester, LogicalKeyboardKey.enter);
    expect(s.saveBrowser!.dir, '${dir.path}/docs');
    await press(tester, LogicalKeyboardKey.backspace);
    expect(s.saveBrowser!.dir, dir.path);

    await typeName(tester, 'docs');
    await press(tester, LogicalKeyboardKey.enter); // "Save here as: docs"
    expect(status(), 'docs is a folder');
    expect(s.saveBrowser, isNotNull);
  });

  testWidgets('the up and close buttons', (tester) async {
    openBase();
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    await tester.tap(find.byKey(const Key('browser-up')));
    await tester.pump();
    expect(s.saveBrowser!.dir, dir.parent.path);
    await tester.tap(find.byKey(const Key('browser-close')));
    await tester.pumpAndSettle();
    expect(s.saveBrowser, isNull);
    expect(status(), 'base.txt');
  });

  testWidgets('a tap selects a row and a second tap acts on it', (
    tester,
  ) async {
    openBase();
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    await tester.tap(find.byKey(const Key('row-1')));
    await tester.pump();
    expect(s.saveBrowser!.selected, 1);
    expect(s.saveBrowser!.dir, dir.path);
    await tester.tap(find.byKey(const Key('row-1')));
    await tester.pump();
    expect(s.saveBrowser!.dir, '${dir.path}/docs');
  });

  testWidgets('Esc cancels and the editor gets the keys again', (tester) async {
    openBase();
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    await press(tester, LogicalKeyboardKey.escape);
    await tester.pump();
    expect(s.saveBrowser, isNull);
    expect(status(), 'base.txt');
    await press(tester, LogicalKeyboardKey.end);
    expect(ws.cursor, 4, reason: 'the editor has the focus back');
  });

  testWidgets('a failed save reports it and stays in the browser', (
    tester,
  ) async {
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true);
    await typeName(tester, '${dir.path}/no/such/folder/x.txt');
    await press(tester, LogicalKeyboardKey.enter);
    expect(status(), startsWith('Save failed: '));
    expect(s.saveBrowser, isNotNull);
  });
}

/// The text of a status widget: a Text, or the question's Row.
String statusText(Widget w) => switch (w) {
  Text(:final data) => data ?? '',
  _ => '',
};
