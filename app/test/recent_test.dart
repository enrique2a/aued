// The ⋮ menu's file entries and Open recent, with the real library; the
// recent list lives in a temporary folder, never the real settings one.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/recent.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late RecentFiles recent;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_recent_')
          .resolveSymbolicLinksSync(),
    );
    recent = RecentFiles(lib, '${dir.path}/aued/settings');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  String file(String name, [String text = 'hola']) {
    final path = '${dir.path}/$name';
    File(path).writeAsStringSync(text);
    return path;
  }

  Future<EditorViewState> show(WidgetTester tester) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr, recent: recent));
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> pick(WidgetTester tester, String key) =>
      pickMenu(tester, 'menu-group-file', key);

  Future<void> pickRecent(WidgetTester tester, int i) =>
      pickMenu(tester, 'menu-group-file', 'recent-$i', ['menu-open-recent']);

  test('the list is kept next to the settings, newest first', () {
    expect(recent.list(), isEmpty);
    recent.add('/a.txt');
    recent.add('/b.txt');
    recent.add('/a.txt');
    expect(recent.list(), ['/a.txt', '/b.txt']);
    expect(File('${dir.path}/aued/recent').existsSync(), isTrue);
    recent.remove('/a.txt');
    expect(recent.list(), ['/b.txt']);
  });

  testWidgets('Open recent opens a file from the list', (tester) async {
    final a = file('a.txt', 'uno');
    final b = file('b.txt', 'dos');
    recent.add(a);
    recent.add(b);
    await show(tester);
    await openMenu(tester, 'menu-group-file', ['menu-open-recent']);
    expect(find.text('b.txt — ${dir.path}'), findsOneWidget);
    await closeMenus(tester);
    await closeMenus(tester);
    await pickRecent(tester, 1);
    expect(ws.tabPath(ws.activeTab), a);
    expect(ws.text, 'uno');
    expect(recent.list(), [a, b], reason: 'opened, so newest');
  });

  testWidgets('a file that is gone leaves the list, with a message', (
    tester,
  ) async {
    final a = file('a.txt');
    recent.add(a);
    File(a).deleteSync();
    await show(tester);
    await pickRecent(tester, 0);
    expect(find.text(tr('recent-missing', {'file': 'a.txt'})), findsOneWidget);
    expect(recent.list(), isEmpty);
    expect(ws.tabPath(ws.activeTab), isNull);
  });

  testWidgets('with no recent files it says so', (tester) async {
    await show(tester);
    await openMenu(tester, 'menu-group-file', ['menu-open-recent']);
    expect(find.text(tr('recent-none')), findsOneWidget);
  });

  testWidgets('saving puts the file first in the list', (tester) async {
    final a = file('a.txt');
    final b = file('b.txt');
    ws.openOrNew(a);
    recent.add(b);
    await show(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(recent.list(), [a, b]);
    // The menu reads the list as File opens.
    await openMenu(tester, 'menu-group-file', ['menu-open-recent']);
    expect(find.text('a.txt — ${dir.path}'), findsOneWidget);
  });

  testWidgets('the file entries of the menu', (tester) async {
    final s = await show(tester);
    await pick(tester, 'menu-new-tab');
    expect(ws.tabCount, 2);
    await pick(tester, 'menu-close-tab');
    expect(ws.tabCount, 1);
    await pick(tester, 'menu-open');
    expect(s.browser, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await pick(tester, 'menu-save');
    expect(s.browser, isNotNull, reason: 'untitled, so Save as');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await pick(tester, 'menu-save-as');
    expect(s.browser, isNotNull);
  });

  testWidgets('without a recent list there is no Open recent', (tester) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pump();
    await openMenu(tester, 'menu-group-file');
    expect(find.byKey(const Key('menu-open-recent')), findsNothing);
    expect(find.byKey(const Key('menu-open')), findsOneWidget);
  });
}
