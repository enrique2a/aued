// Closing a tab or quitting with unsaved changes asks Cancel, Discard or
// Save: Cancel keeps everything, Discard closes, Save saves first (an
// untitled tab through Save as, the close going on once saved there).

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_save_changes_')
          .resolveSymbolicLinksSync(),
    );
    File('${dir.path}/a.txt').writeAsStringSync('AAA');
    File('${dir.path}/b.txt').writeAsStringSync('BBB');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<EditorViewState> show(WidgetTester tester) async {
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool ctrl = false,
  }) async {
    if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  Future<void> answer(WidgetTester tester, String choice) async {
    await tester.tap(find.byKey(Key('save-changes-$choice')));
    await tester.pumpAndSettle();
  }

  final question = find.byKey(const Key('save-changes'));

  String read(String name) => File('${dir.path}/$name').readAsStringSync();

  /// The tab names, by their paths' last part, or null for untitled.
  List<String?> tabs() => [
    for (var i = 0; i < ws.tabCount; i++) ws.tabPath(i)?.split('/').last,
  ];

  testWidgets('the question names the file and offers three answers', (
    tester,
  ) async {
    ws.open('${dir.path}/a.txt');
    await show(tester);
    ws.insert('x');
    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    expect(find.text('a.txt has unsaved changes'), findsOneWidget);
    expect(
      find.text('Do you want to save them before closing?'),
      findsOneWidget,
    );
    for (final (key, label) in [
      ('cancel', 'Cancel'),
      ('discard', 'Discard'),
      ('save', 'Save'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(Key('save-changes-$key')),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('Save saves the file, then closes the tab', (tester) async {
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    await show(tester);
    ws.cursor = 0;
    ws.insert('x');
    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    await answer(tester, 'save');
    expect(read('b.txt'), 'xBBB');
    expect(tabs(), ['a.txt']);
  });

  testWidgets('Enter saves; Esc cancels', (tester) async {
    ws.open('${dir.path}/a.txt');
    await show(tester);
    ws.cursor = 0;
    ws.insert('x');
    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    await press(tester, LogicalKeyboardKey.escape);
    expect(question, findsNothing);
    expect(tabs(), ['a.txt'], reason: 'Esc is Cancel');
    expect(read('a.txt'), 'AAA');

    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    await press(tester, LogicalKeyboardKey.enter);
    expect(read('a.txt'), 'xAAA', reason: 'Save has the focus');
    expect(tabs(), [null], reason: 'closed: an empty tab in its place');
  });

  testWidgets('Save on an untitled tab goes through Save as, and closes '
      'once saved there', (tester) async {
    final s = await show(tester);
    ws.insert('hola');
    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    expect(ws.tabCount, 2);
    await tester.tap(find.byKey(const Key('tab-close-0')));
    await tester.pumpAndSettle();
    await answer(tester, 'save');
    expect(s.browser, isNotNull, reason: 'Save as');
    expect(ws.tabCount, 2, reason: 'not closed yet');

    final path = '${dir.path}/nueva.txt';
    await tester.enterText(find.byKey(const Key('browser-field')), path);
    await press(tester, LogicalKeyboardKey.enter);
    expect(File(path).readAsStringSync(), 'hola');
    expect(s.browser, isNull);
    expect(ws.tabCount, 1, reason: 'closed once saved');
  });

  testWidgets('leaving Save as without saving keeps the tab', (tester) async {
    final s = await show(tester);
    ws.insert('hola');
    var closed = s.confirmQuit();
    await tester.pumpAndSettle();
    await answer(tester, 'save');
    expect(s.browser, isNotNull);
    await press(tester, LogicalKeyboardKey.escape);
    expect(s.browser, isNull);
    expect(await closed, isFalse, reason: 'nothing saved: no quitting');
    expect(ws.isDirty, isTrue);
  });

  testWidgets('a save that fails keeps the tab open', (tester) async {
    final sub = Directory('${dir.path}/sub')..createSync();
    File('${sub.path}/c.txt').writeAsStringSync('CCC');
    ws.open('${sub.path}/c.txt');
    await show(tester);
    ws.insert('x');
    sub.deleteSync(recursive: true);
    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    await answer(tester, 'save');
    expect(tabs(), ['c.txt']);
    expect(ws.isDirty, isTrue);
  });

  testWidgets('quitting asks about each unsaved tab in turn; Cancel stops '
      'there', (tester) async {
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    final s = await show(tester);
    for (final i in [0, 1]) {
      ws.switchTab(i);
      ws.cursor = 0;
      ws.insert('x');
    }
    ws.switchTab(1);

    var quitting = s.confirmQuit();
    await tester.pumpAndSettle();
    expect(find.text('b.txt has unsaved changes'), findsOneWidget);
    await answer(tester, 'save');
    expect(read('b.txt'), 'xBBB');
    expect(find.text('a.txt has unsaved changes'), findsOneWidget);
    expect(ws.activeTab, 0, reason: 'the tab asked about is shown');
    await answer(tester, 'cancel');
    expect(await quitting, isFalse);
    expect(read('a.txt'), 'AAA');

    quitting = s.confirmQuit();
    await tester.pumpAndSettle();
    expect(find.text('a.txt has unsaved changes'), findsOneWidget);
    await answer(tester, 'discard');
    expect(await quitting, isTrue);
    expect(read('a.txt'), 'AAA', reason: 'discarded');
  });
}
