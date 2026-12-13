// The list of open files, from the tab strip and the ⋮ menu.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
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
          .createTempSync('aued_open_files_')
          .resolveSymbolicLinksSync(),
    );
    File('${dir.path}/a.txt').writeAsStringSync('AAA');
    File('${dir.path}/b.txt').writeAsStringSync('BBB');
    // a.txt, b.txt and an untitled tab, which is active.
    ws.openOrNew('${dir.path}/a.txt');
    ws.openOrNew('${dir.path}/b.txt');
    ws.newTab();
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  final list = find.byKey(const Key('open-files'));
  Finder row(int i) => find.byKey(Key('open-file-$i'));
  Finder inRow(int i, String text) =>
      find.descendant(of: row(i), matching: find.text(text));

  testWidgets(
    'the list shows every tab; a tap switches to it',
    (tester) async {
      await show(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('tab-list')),
          matching: find.text('3'),
        ),
        findsOneWidget,
        reason: 'the count on the button',
      );
      await tap(tester, 'tab-list');
      expect(list, findsOneWidget);
      expect(inRow(0, 'a.txt'), findsOneWidget);
      expect(inRow(0, dir.path), findsOneWidget, reason: 'its folder');
      expect(inRow(1, 'b.txt'), findsOneWidget);
      expect(inRow(2, '[Untitled]'), findsOneWidget);
      expect(tester.widget<ListTile>(row(2)).selected, isTrue);
      expect(tester.widget<ListTile>(row(0)).selected, isFalse);

      await tester.tap(row(0));
      await tester.pumpAndSettle();
      expect(list, findsNothing);
      expect(ws.activeTab, 0);
      expect(ws.text, 'AAA');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('× closes a tab and the list stays; unsaved asks first', (
    tester,
  ) async {
    ws.switchTab(0);
    ws.insert('x');
    await show(tester);
    await tap(tester, 'tab-list');
    expect(find.byKey(const Key('open-file-dirty-0')), findsOneWidget);
    expect(find.byKey(const Key('open-file-dirty-1')), findsNothing);

    await tap(tester, 'open-file-close-2');
    expect(ws.tabCount, 2);
    expect(list, findsOneWidget);
    expect(row(2), findsNothing);

    // a.txt has changes: No keeps it, Yes closes it.
    await tap(tester, 'open-file-close-0');
    expect(find.byKey(const Key('question')), findsOneWidget);
    await tap(tester, 'no');
    expect(ws.tabCount, 2);
    await tap(tester, 'open-file-close-0');
    await tap(tester, 'yes');
    expect(ws.tabCount, 1);
    expect(list, findsOneWidget);
    expect(inRow(0, 'b.txt'), findsOneWidget);
    expect(row(1), findsNothing);
  });

  testWidgets('the ⋮ menu opens the list too', (tester) async {
    await show(tester);
    await tap(tester, 'menu');
    await tester.ensureVisible(find.byKey(const Key('menu-open-files')));
    await tester.pumpAndSettle();
    await tap(tester, 'menu-open-files');
    expect(list, findsOneWidget);
    expect(row(2), findsOneWidget);
  });
}
