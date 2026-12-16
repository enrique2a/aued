// The list of open files, from the tab strip and the ⋮ menu.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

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

    // a.txt has changes: Cancel keeps it, Discard closes it.
    await tap(tester, 'open-file-close-0');
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    await tap(tester, 'save-changes-cancel');
    expect(ws.tabCount, 2);
    await tap(tester, 'open-file-close-0');
    await tap(tester, 'save-changes-discard');
    expect(ws.tabCount, 1);
    expect(list, findsOneWidget);
    expect(inRow(0, 'b.txt'), findsOneWidget);
    expect(row(1), findsNothing);
  });

  Finder filter = find.byKey(const Key('open-files-filter'));

  /// Whether the keys go to the filter field.
  bool filterFocused() {
    final focused = FocusManager.instance.primaryFocus?.context;
    return focused != null &&
        find
            .ancestor(
              of: find.byElementPredicate((e) => e == focused),
              matching: filter,
            )
            .evaluate()
            .isNotEmpty;
  }

  testWidgets('rows are numbered; the field filters them, ignoring case '
      'and accents, or by number', (tester) async {
    File('${dir.path}/Canción.txt').writeAsStringSync('song');
    // It takes the empty untitled tab's place: tab 3, active.
    ws.openOrNew('${dir.path}/Canción.txt');
    await show(tester);
    await tap(tester, 'tab-list');
    for (var i = 0; i < 3; i++) {
      expect(
        tester.widget<Text>(find.byKey(Key('open-file-number-$i'))).data,
        '${i + 1}',
      );
    }
    expect(find.text('Filter by name, folder or number'), findsOneWidget);
    expect(filterFocused(), isTrue, reason: 'it has the keys on a desktop');

    await tester.enterText(filter, 'CANCION');
    await tester.pumpAndSettle();
    expect(row(2), findsOneWidget);
    expect(row(0), findsNothing);
    expect(row(1), findsNothing);
    expect(
      find.byKey(const Key('open-file-number-2')),
      findsOneWidget,
      reason: 'a row keeps its number',
    );

    // Its number shows the tab (a folder with that digit would too).
    await tester.enterText(filter, '2');
    await tester.pumpAndSettle();
    expect(inRow(1, 'b.txt'), findsOneWidget);

    await tester.enterText(filter, 'zzqx');
    await tester.pumpAndSettle();
    expect(find.text('No tab matches'), findsOneWidget);
    expect(row(0), findsNothing);

    // Enter switches to the first row shown.
    await tester.enterText(filter, 'b.t');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    expect(ws.text, 'BBB');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the dialog clips its rows to its rounded corners', (
    tester,
  ) async {
    await show(tester);
    await tap(tester, 'tab-list');
    final dialog = tester.widget<Dialog>(
      find.ancestor(of: list, matching: find.byType(Dialog)),
    );
    expect(dialog.clipBehavior, Clip.antiAlias);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the list opens scrolled to the active tab', (tester) async {
    for (var i = 0; i < 40; i++) {
      File('${dir.path}/f$i.txt').writeAsStringSync('$i');
      ws.openOrNew('${dir.path}/f$i.txt');
    }
    await show(tester);
    await tap(tester, 'tab-list');
    final last = ws.tabCount - 1;
    final box = tester.getRect(find.byType(SingleChildScrollView).last);
    final active = tester.getRect(row(last));
    expect(box.contains(active.center), isTrue, reason: '$box $active');
    expect(
      box.contains(tester.getRect(row(0)).center),
      isFalse,
      reason: 'the first rows are scrolled away',
    );
  });

  testWidgets(
    'on a phone the field waits for a tap, so no keyboard covers the list',
    (tester) async {
      await show(tester);
      await tap(tester, 'tab-list');
      expect(filter, findsOneWidget);
      expect(filterFocused(), isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('the ⋮ menu opens the list too', (tester) async {
    await show(tester);
    await pickMenu(tester, 'menu-group-file', 'menu-open-files');
    expect(list, findsOneWidget);
    expect(row(2), findsOneWidget);
  });
}
