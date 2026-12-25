// Tabs in the app, with the real library and a temporary folder.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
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
          .createTempSync('aued_tabs_')
          .resolveSymbolicLinksSync(),
    );
    File('${dir.path}/a.txt').writeAsStringSync('AAA');
    File('${dir.path}/b.txt').writeAsStringSync('BBB');
    File(
      '${dir.path}/long.txt',
    ).writeAsStringSync([for (var i = 1; i <= 200; i++) 'line $i'].join('\n'));
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester) async {
    // Wide enough for the strip's buttons and several tabs beside them.
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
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
    await tester.pumpAndSettle();
  }

  /// The tab names in order, as the strip shows them.
  List<String> names() => [
    for (var i = 0; i < ws.tabCount; i++)
      (find
                  .descendant(
                    of: find.byKey(Key('tab-$i')),
                    matching: find.byType(Text),
                  )
                  .evaluate()
                  .first
                  .widget
              as Text)
          .data!,
  ];

  String status() =>
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data!;

  final question = find.byKey(const Key('save-changes'));

  testWidgets('Ctrl+T adds a tab; Ctrl+Tab, Ctrl+Shift+Tab and clicks '
      'switch', (tester) async {
    ws.open('${dir.path}/a.txt');
    await show(tester);
    expect(names(), ['a.txt']);
    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    expect(names(), ['a.txt', '[Untitled]']);
    expect(ws.activeTab, 1);

    await press(tester, LogicalKeyboardKey.tab, ctrl: true);
    expect(ws.activeTab, 0, reason: 'round to the first');
    await press(tester, LogicalKeyboardKey.tab, ctrl: true, shift: true);
    expect(ws.activeTab, 1);

    await tester.tap(find.byKey(const Key('tab-0')));
    await tester.pumpAndSettle();
    expect(ws.activeTab, 0);
    expect(status(), 'a.txt');

    // The new tab gets the keys: typing goes into it.
    await tester.tap(find.byKey(const Key('tab-new')));
    await tester.pumpAndSettle();
    expect(ws.tabCount, 3);
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, '\n');
    // It went right after a.txt, the active tab.
    expect(find.byKey(const Key('tab-dirty-1')), findsOneWidget);
    expect(find.byKey(const Key('tab-dirty-0')), findsNothing);
  });

  testWidgets('each tab keeps its own scroll position and cursor', (
    tester,
  ) async {
    ws.open('${dir.path}/long.txt');
    final s = await show(tester);
    for (var i = 0; i < 3; i++) {
      await press(tester, LogicalKeyboardKey.pageDown);
    }
    final top = s.topLine;
    final cursor = ws.cursor;
    expect(top, greaterThan(20));

    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    expect(s.topLine, 0, reason: 'a new tab starts at the top');
    await press(tester, LogicalKeyboardKey.tab, ctrl: true);
    expect(s.topLine, top);
    expect(ws.cursor, cursor);
  });

  testWidgets('Ctrl+O opens a file in a tab, switches to an open one, and '
      'a new name makes a new file', (tester) async {
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    expect(s.browser!.mode, BrowserMode.open);
    expect(status(), startsWith('↑↓ move  Enter open'));

    await tester.enterText(
      find.byKey(const Key('browser-field')),
      '${dir.path}/a.txt',
    );
    await press(tester, LogicalKeyboardKey.enter);
    expect(s.browser, isNull);
    expect(names(), ['a.txt'], reason: 'the empty tab was replaced');
    expect(status(), 'Opened a.txt');
    expect(ws.text, 'AAA');

    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    expect(s.browser!.dir, dir.path, reason: "starts in the file's folder");
    await tester.enterText(find.byKey(const Key('browser-field')), 'b.txt');
    await press(tester, LogicalKeyboardKey.arrowDown); // the matching file
    await press(tester, LogicalKeyboardKey.enter);
    expect(names(), ['a.txt', 'b.txt']);

    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    await tester.enterText(find.byKey(const Key('browser-field')), 'a.txt');
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(names(), ['a.txt', 'b.txt'], reason: 'already open: switched');
    expect(ws.activeTab, 0);

    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    await tester.enterText(find.byKey(const Key('browser-field')), 'nuevo.txt');
    await press(tester, LogicalKeyboardKey.enter); // "New file: nuevo.txt"
    expect(names(), ['a.txt', 'b.txt', 'nuevo.txt']);
    expect(status(), 'New file nuevo.txt');
    expect(File('${dir.path}/nuevo.txt').existsSync(), isFalse);
  });

  testWidgets('a folder or a binary file is refused and the browser stays', (
    tester,
  ) async {
    File('${dir.path}/foto.jpg').writeAsBytesSync([0xff, 0xd8, 0xff, 0x00]);
    final s = await show(tester);
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    await tester.enterText(
      find.byKey(const Key('browser-field')),
      '${dir.path}/foto.jpg',
    );
    await press(tester, LogicalKeyboardKey.enter);
    expect(
      status(),
      "Can't open foto.jpg: it isn't a text file (it holds binary data)",
    );
    expect(s.browser, isNotNull);
    expect(ws.tabCount, 1);
  });

  testWidgets('closing: a clean tab closes at once, an unsaved one asks', (
    tester,
  ) async {
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    await show(tester);
    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    expect(names(), ['a.txt']);

    await press(tester, LogicalKeyboardKey.enter); // an unsaved change
    await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    expect(question, findsOneWidget);
    expect(find.text('a.txt has unsaved changes'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape); // Cancel
    expect(names(), ['a.txt']);
    expect(ws.isDirty, isTrue);

    // The × button asks too; Discard closes, and the last tab leaves an
    // empty one.
    await tester.tap(find.byKey(const Key('tab-close-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save-changes-discard')));
    await tester.pumpAndSettle();
    expect(names(), ['[Untitled]']);
    expect(File('${dir.path}/a.txt').readAsStringSync(), 'AAA');

    // The editor has the keys back.
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, '\n');
  });

  group('the tab menu', () {
    Future<void> open4(WidgetTester tester) async {
      for (final n in ['a', 'b', 'c', 'd']) {
        File('${dir.path}/$n.txt').writeAsStringSync(n);
        ws.open('${dir.path}/$n.txt');
      }
      await show(tester);
    }

    Future<void> menu(WidgetTester tester, int tab, String item) async {
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(Key('tab-$tab'))),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      // A long menu scrolls in a small window.
      await tester.ensureVisible(find.byKey(Key('tab-menu-$item')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('tab-menu-$item')));
      await tester.pumpAndSettle();
    }

    bool enabled(WidgetTester tester, String item) => tester
        .widget<PopupMenuItem<void Function()>>(
          find.byKey(Key('tab-menu-$item')),
        )
        .enabled;

    testWidgets('closes the tab, the others, those right or left of it', (
      tester,
    ) async {
      await open4(tester);
      await menu(tester, 1, 'close');
      expect(names(), ['a.txt', 'c.txt', 'd.txt']);
      expect(ws.text, 'd', reason: 'the active tab stays');

      await menu(tester, 1, 'close-right');
      expect(names(), ['a.txt', 'c.txt']);
      await menu(tester, 1, 'close-left');
      expect(names(), ['c.txt']);
    });

    testWidgets('Close others; an unsaved tab asks, and Cancel stops there', (
      tester,
    ) async {
      await open4(tester);
      await tester.tap(find.byKey(const Key('tab-1')));
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.enter); // b.txt unsaved
      await menu(tester, 2, 'close-others');
      // a closed; b asks.
      expect(question, findsOneWidget);
      await tester.tap(find.byKey(const Key('save-changes-cancel')));
      await tester.pumpAndSettle();
      expect(names(), ['b.txt', 'c.txt', 'd.txt']);

      // Now c.txt is tab 1.
      await menu(tester, 1, 'close-others');
      await tester.tap(find.byKey(const Key('save-changes-discard')));
      await tester.pumpAndSettle();
      expect(names(), ['c.txt']);
    });

    testWidgets('moves a tab to the start or the end', (tester) async {
      await open4(tester);
      await menu(tester, 2, 'move-start');
      expect(names(), ['c.txt', 'a.txt', 'b.txt', 'd.txt']);
      await menu(tester, 0, 'move-end');
      expect(names(), ['a.txt', 'b.txt', 'd.txt', 'c.txt']);
      expect(ws.text, 'd', reason: 'the active tab stays');
    });

    testWidgets('entries that cannot act are greyed', (tester) async {
      await open4(tester);
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('tab-0'))),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      expect(enabled(tester, 'close-left'), isFalse);
      expect(enabled(tester, 'move-start'), isFalse);
      expect(enabled(tester, 'close-right'), isTrue);
      expect(enabled(tester, 'move-end'), isTrue);
    });

    testWidgets('goes to the first, the last or a numbered tab', (
      tester,
    ) async {
      await open4(tester);
      // From any tab's menu; it goes to a tab, not to the one clicked.
      await menu(tester, 2, 'first');
      expect(ws.text, 'a');
      await menu(tester, 1, 'last');
      expect(ws.text, 'd');

      await menu(tester, 0, 'goto');
      final field = find.byKey(const Key('goto-tab-field'));
      expect(field, findsOneWidget);
      expect(find.text('Tab 1 to 4'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, '4');
      await tester.enterText(field, '2');
      await press(tester, LogicalKeyboardKey.enter);
      expect(find.byKey(const Key('goto-tab-dialog')), findsNothing);
      expect(ws.text, 'b');

      // Past the last: the last.
      await menu(tester, 0, 'goto');
      await tester.enterText(field, '99');
      await tester.tap(find.byKey(const Key('goto-tab-ok')));
      await tester.pumpAndSettle();
      expect(ws.text, 'd');
    });

    testWidgets('First and Last are greyed on the first and the last tab', (
      tester,
    ) async {
      await open4(tester); // d.txt, the last, is active
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('tab-0'))),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      expect(enabled(tester, 'first'), isTrue);
      expect(enabled(tester, 'last'), isFalse);
      expect(enabled(tester, 'goto'), isTrue);
    });

    testWidgets('a long press in the list of open files shows it', (
      tester,
    ) async {
      await open4(tester);
      await tester.tap(find.byKey(const Key('tab-list')));
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(const Key('open-file-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tab-menu-close')));
      await tester.pumpAndSettle();
      expect(ws.tabCount, 3);
      expect(find.byKey(const Key('open-files')), findsOneWidget);
      expect(find.byKey(const Key('open-file-3')), findsNothing);
    });
  });

  group('a new tab', () {
    Future<void> doubleClickSpace(WidgetTester tester) async {
      // Near the right end of the strip, past the tabs.
      final strip = tester.getRect(find.byKey(const Key('tab-strip-space')));
      final at = Offset(strip.right - 10, strip.center.dy);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(at);
      await tester.pumpAndSettle();
    }

    testWidgets('a double-click on the empty space opens one after the '
        'active tab', (tester) async {
      ws.open('${dir.path}/a.txt');
      ws.open('${dir.path}/b.txt');
      await show(tester);
      await tester.tap(find.byKey(const Key('tab-0')));
      await tester.pumpAndSettle();
      await doubleClickSpace(tester);
      expect(names(), ['a.txt', '[Untitled]', 'b.txt']);
      expect(ws.activeTab, 1);

      // One click there does nothing.
      final strip = tester.getRect(find.byKey(const Key('tab-strip-space')));
      await tester.tapAt(Offset(strip.right - 10, strip.center.dy));
      await tester.pump(const Duration(seconds: 1));
      expect(ws.tabCount, 3);
    });

    testWidgets('Ctrl+T and + open it after the active tab too', (
      tester,
    ) async {
      ws.open('${dir.path}/a.txt');
      ws.open('${dir.path}/b.txt');
      await show(tester);
      await tester.tap(find.byKey(const Key('tab-0')));
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
      expect(names(), ['a.txt', '[Untitled]', 'b.txt']);
      await tester.tap(find.byKey(const Key('tab-new')));
      await tester.pumpAndSettle();
      expect(names(), ['a.txt', '[Untitled]', '[Untitled]', 'b.txt']);
      expect(ws.activeTab, 2);
    });
  });

  group('renaming a tab', () {
    Future<void> rename(WidgetTester tester, String name) async {
      expect(find.byKey(const Key('rename-dialog')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('rename-field')), name);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    Future<void> doubleClick(WidgetTester tester, int tab) async {
      await tester.tap(find.byKey(Key('tab-$tab')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(Key('tab-$tab')));
      await tester.pumpAndSettle();
    }

    testWidgets('a double-click names an untitled tab, offered on Save as', (
      tester,
    ) async {
      await show(tester);
      await doubleClick(tester, 0);
      final field = tester.widget<TextField>(
        find.byKey(const Key('rename-field')),
      );
      expect(field.controller!.text, '');
      await rename(tester, 'notas.txt');
      expect(names(), ['notas.txt']);
      expect(status(), 'Renamed to notas.txt');
      expect(ws.tabPath(0), isNull, reason: 'nothing on disk');

      await press(tester, LogicalKeyboardKey.keyS, ctrl: true);
      expect(
        (tester.widget<TextField>(find.byKey(const Key('browser-field'))))
            .controller!
            .text,
        'notas.txt',
      );
    });

    testWidgets('a file is renamed on disk, its name before the dot '
        'selected', (tester) async {
      ws.open('${dir.path}/a.txt');
      await show(tester);
      await press(tester, LogicalKeyboardKey.enter); // unsaved
      await doubleClick(tester, 0);
      final field = tester.widget<TextField>(
        find.byKey(const Key('rename-field')),
      );
      expect(
        field.controller!.selection,
        const TextSelection(baseOffset: 0, extentOffset: 1),
      );
      await rename(tester, 'z.txt');
      expect(names(), ['z.txt']);
      expect(File('${dir.path}/a.txt').existsSync(), isFalse);
      expect(File('${dir.path}/z.txt').readAsStringSync(), 'AAA');
      expect(ws.isDirty, isTrue);

      // A name taken, or a bad one, changes nothing.
      await doubleClick(tester, 0);
      await rename(tester, 'b.txt');
      expect(status(), 'b.txt already exists');
      expect(names(), ['z.txt']);
      await doubleClick(tester, 0);
      await rename(tester, 'x/y');
      expect(status(), "A name can't be empty or contain / or \\");
    });

    testWidgets('from the menu; a locked tab is not renamed', (tester) async {
      ws.open('${dir.path}/a.txt');
      await show(tester);
      Future<void> menu() async {
        final g = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('tab-0'))),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await g.up();
        await tester.pumpAndSettle();
      }

      await menu();
      await tester.tap(find.byKey(const Key('tab-menu-rename')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('rename-cancel')));
      await tester.pumpAndSettle();
      expect(names(), ['a.txt']);

      ws.setTabReadOnly(0, true);
      await menu();
      expect(
        tester
            .widget<PopupMenuItem<void Function()>>(
              find.byKey(const Key('tab-menu-rename')),
            )
            .enabled,
        isFalse,
      );
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      await doubleClick(tester, 0);
      expect(find.byKey(const Key('rename-dialog')), findsNothing);
      expect(status(), 'Read-only — Ctrl+L to unlock');
    });
  });

  testWidgets('Ctrl+1 to Ctrl+8 go to that tab, Ctrl+9 to the last', (
    tester,
  ) async {
    for (final name in 'cdefghij'.split('')) {
      File('${dir.path}/$name.txt').writeAsStringSync(name);
    }
    for (final name in 'abcdefghij'.split('')) {
      ws.openOrNew('${dir.path}/$name.txt');
    }
    await show(tester);
    expect(ws.tabCount, 10);

    await press(tester, LogicalKeyboardKey.digit1, ctrl: true);
    expect(ws.text, 'AAA');
    await press(tester, LogicalKeyboardKey.digit3, ctrl: true);
    expect(ws.text, 'c');
    await press(tester, LogicalKeyboardKey.numpad8, ctrl: true);
    expect(ws.text, 'h');
    await press(tester, LogicalKeyboardKey.digit9, ctrl: true);
    expect(ws.text, 'j', reason: 'the last, not the ninth');

    // Ctrl+5 with fewer tabs does nothing.
    for (var i = 0; i < 6; i++) {
      await press(tester, LogicalKeyboardKey.keyW, ctrl: true);
    }
    expect(ws.tabCount, 4);
    await press(tester, LogicalKeyboardKey.digit2, ctrl: true);
    expect(ws.text, 'BBB');
    await press(tester, LogicalKeyboardKey.digit5, ctrl: true);
    expect(ws.text, 'BBB');
  });

  testWidgets('the Window menu goes to the first, the last or a numbered '
      'tab', (tester) async {
    ws.openOrNew('${dir.path}/a.txt');
    ws.openOrNew('${dir.path}/b.txt');
    await show(tester);
    await pickMenu(tester, 'menu-group-window', 'menu-tab-first');
    expect(ws.text, 'AAA');
    await pickMenu(tester, 'menu-group-window', 'menu-tab-last');
    expect(ws.text, 'BBB');
    await pickMenu(tester, 'menu-group-window', 'menu-tab-goto');
    await tester.enterText(find.byKey(const Key('goto-tab-field')), '1');
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, 'AAA');
  });

  testWidgets('closing another tab keeps the active one', (tester) async {
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    await show(tester);
    await tester.tap(find.byKey(const Key('tab-close-0')));
    await tester.pumpAndSettle();
    expect(names(), ['b.txt']);
    expect(ws.text, 'BBB');
  });

  testWidgets(
    'dragging a tab moves it: at once with a mouse, after a long press on '
    'a phone',
    (tester) async {
      ws.open('${dir.path}/a.txt');
      ws.open('${dir.path}/b.txt');
      ws.newTab();
      await show(tester);
      expect(names(), ['a.txt', 'b.txt', '[Untitled]']);
      final touch = defaultTargetPlatform == TargetPlatform.android;
      final from = tester.getCenter(find.byKey(const Key('tab-0')));
      // Past the middle of the last tab.
      final to = tester.getRect(find.byKey(const Key('tab-2'))).centerRight;
      final gesture = await tester.startGesture(
        from,
        kind: touch ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
      );
      await tester.pump(
        touch ? kLongPressTimeout * 2 : const Duration(milliseconds: 50),
      );
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(names(), ['b.txt', '[Untitled]', 'a.txt']);
      expect(ws.activeTab, 1, reason: 'the untitled tab is still active');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.android,
    }),
  );

  testWidgets('on a phone a quick swipe scrolls instead of dragging a tab', (
    tester,
  ) async {
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    await show(tester);
    await tester.drag(find.byKey(const Key('tab-0')), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(names(), ['a.txt', 'b.txt']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('with many tabs the strip scrolls to the active one', (
    tester,
  ) async {
    await show(tester);
    for (var i = 0; i < 20; i++) {
      await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    }
    final width = tester.getSize(find.byType(EditorView)).width;
    final rect = tester.getRect(find.byKey(const Key('tab-20')));
    expect(rect.right, lessThanOrEqualTo(width));
    await press(
      tester,
      LogicalKeyboardKey.tab,
      ctrl: true,
    ); // round to the first
    expect(
      tester.getRect(find.byKey(const Key('tab-0'))).left,
      greaterThanOrEqualTo(0),
    );
  });

  testWidgets('quitting asks only if something is unsaved', (tester) async {
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    final s = await show(tester);
    expect(await s.confirmQuit(), isTrue);

    await press(tester, LogicalKeyboardKey.enter); // b.txt changed
    await press(tester, LogicalKeyboardKey.tab, ctrl: true); // to a.txt
    var answer = s.confirmQuit();
    await tester.pumpAndSettle();
    expect(ws.activeTab, 1, reason: 'the unsaved tab is shown');
    expect(find.text('b.txt has unsaved changes'), findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await tester.pumpAndSettle();
    expect(await answer, isFalse);

    answer = s.confirmQuit();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save-changes-discard')));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });

  test('the command line opens each file; a missing one is new', () {
    final message = openFiles(ws, tr, [
      '${dir.path}/a.txt',
      dir.path,
      '${dir.path}/b.txt',
      '${dir.path}/nuevo.txt',
    ]);
    expect(message, '${dir.path.split('/').last} is a folder');
    expect(ws.tabCount, 3);
    expect(ws.activeTab, 0, reason: 'the first file is shown');
    expect(ws.tabPath(2), '${dir.path}/nuevo.txt');
    expect(openFiles(ws, tr, []), isNull);
  });
}
