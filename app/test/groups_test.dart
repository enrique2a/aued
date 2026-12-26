// Groups (views) on a desktop: columns of them, each with groups one
// above the other and its own tab strip; F6 going round them; a clone
// closing without asking.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/layout.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Map<String, String> saved;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    saved = {};
  });
  tearDown(() => ws.dispose());

  /// The views as kept for next time.
  SavedLayout? layout() =>
      SavedLayout.decode(saved['layout'], maxColumns: 5, maxRows: 3);

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<void> show(WidgetTester tester, String text) async {
    // Wide enough for the strip's buttons and several tabs beside them.
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ws.insert(text);
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
  }

  Future<void> key(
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

  Future<void> ctrlBackslash(WidgetTester tester) =>
      key(tester, LogicalKeyboardKey.backslash, ctrl: true);

  /// `key` in group `view`.
  Finder inGroup(int view, String key) => find.descendant(
    of: find.byKey(ValueKey('group-${ws.groupId(view)}')),
    matching: find.byKey(Key(key)),
  );

  const desktop = TargetPlatformVariant({TargetPlatform.linux});

  testWidgets('Ctrl+\\ adds columns, up to five; Split down stacks up to '
      'three; narrow strips keep + only', (tester) async {
    await show(tester, 'uno');
    for (var i = 0; i < 4; i++) {
      await ctrlBackslash(tester);
    }
    expect(ws.groupColumns, [1, 1, 1, 1, 1]);
    await ctrlBackslash(tester);
    expect(ws.viewCount, 5, reason: 'five columns at most');
    expect(layout()!.columns, [1, 1, 1, 1, 1], reason: 'kept');
    expect(find.byKey(const Key('tab-strip-bar')), findsNWidgets(5));
    expect(inGroup(0, 'tab-new'), findsOneWidget);
    expect(inGroup(0, 'tab-open'), findsNothing, reason: 'in the menu');
    expect(inGroup(0, 'tab-list'), findsNothing);

    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    expect(ws.groupColumns, [1, 1, 1, 1, 3]);
    expect(ws.groupPlace(ws.focusedView), (4, 2));
    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    expect(ws.viewCount, 7, reason: 'three in a column at most');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await pickMenu(tester, 'menu-group-view', 'menu-unsplit');
    expect(ws.viewCount, 1);
    expect(layout()!.columns, [1]);
  }, variant: desktop);

  testWidgets('each group has its own tabs; a click on another group\'s '
      'tab edits there', (tester) async {
    await show(tester, 'uno');
    await ctrlBackslash(tester);
    await key(tester, LogicalKeyboardKey.keyT, ctrl: true);
    expect(ws.focusedView, 1);
    expect(ws.groupTabs(0), [0]);
    expect(ws.groupTabs(1), [0, 1]);
    expect(inGroup(0, 'tab-1'), findsNothing);
    expect(inGroup(1, 'tab-1'), findsOneWidget);

    await tester.tap(inGroup(0, 'tab-0'));
    await tester.pumpAndSettle();
    expect((ws.focusedView, ws.activeTab), (0, 0));
    // Ctrl+Tab goes round this group's tabs: it has one.
    await key(tester, LogicalKeyboardKey.tab, ctrl: true);
    expect(ws.activeTab, 0);
    // + in the other group adds a tab there.
    await tester.tap(inGroup(1, 'tab-new'));
    await tester.pumpAndSettle();
    expect(ws.focusedView, 1);
    expect(ws.groupTabs(1), hasLength(3));
    expect(ws.groupTabs(0), [0]);
  }, variant: desktop);

  testWidgets('F6 and Shift+F6 go round the groups', (tester) async {
    await show(tester, 'uno');
    await ctrlBackslash(tester);
    await ctrlBackslash(tester);
    expect(ws.focusedView, 2);
    await key(tester, LogicalKeyboardKey.f6);
    expect(ws.focusedView, 0);
    await key(tester, LogicalKeyboardKey.f6, shift: true);
    expect(ws.focusedView, 2);
    await key(tester, LogicalKeyboardKey.f6);
    await key(tester, LogicalKeyboardKey.f6);
    expect(ws.focusedView, 1);
  }, variant: desktop);

  testWidgets('closing a clone doesn\'t ask; its last copy does', (
    tester,
  ) async {
    await show(tester, 'uno'); // unsaved
    await ctrlBackslash(tester);
    await tester.tap(inGroup(1, 'tab-close-0'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('save-changes')), findsNothing);
    expect(ws.viewCount, 1, reason: 'its only tab left it');
    expect(ws.tabCount, 1);

    await tester.tap(find.byKey(const Key('tab-close-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await tester.pumpAndSettle();
    expect(ws.text, 'uno');
  }, variant: desktop);

  testWidgets('a group keeps where it is scrolled while another is edited', (
    tester,
  ) async {
    await show(tester, List.generate(200, (i) => 'line $i').join('\n'));
    await ctrlBackslash(tester);
    final s = tester.state<EditorViewState>(find.byType(EditorView));
    await key(tester, LogicalKeyboardKey.pageDown);
    await key(tester, LogicalKeyboardKey.pageDown);
    final below = s.topLine;
    expect(below, greaterThan(0));
    await key(tester, LogicalKeyboardKey.f6);
    expect(s.topLine, 0, reason: 'the first group was at the top');
    await key(tester, LogicalKeyboardKey.f6);
    expect(s.topLine, below);
  }, variant: desktop);

  /// Right-clicks `finder`, a tab: its menu.
  Future<void> rightClick(WidgetTester tester, Finder finder) async {
    final g = await tester.startGesture(
      tester.getCenter(finder),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    // A long menu scrolls in the test's small window.
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('a tab\'s menu moves it to a new view, or clones it into '
      'another', (tester) async {
    await show(tester, 'uno');
    await key(tester, LogicalKeyboardKey.keyT, ctrl: true); // tab 1
    await rightClick(tester, find.byKey(const Key('tab-1')));
    await tapKey(tester, 'tab-menu-move-to');
    expect(find.byKey(const Key('group-choice-below')), findsOneWidget);
    await tapKey(tester, 'group-choice-right');
    expect(ws.groupColumns, [1, 1]);
    expect(ws.groupTabs(0), [0], reason: 'it left');
    expect(ws.groupTabs(1), [1]);
    expect((ws.focusedView, ws.activeTab), (1, 1));

    // Clone "uno" from the first view into the second.
    await rightClick(tester, inGroup(0, 'tab-0'));
    await tapKey(tester, 'tab-menu-clone-to');
    expect(find.text('Clone to'), findsOneWidget);
    expect(find.text('Right view: [Untitled]'), findsOneWidget);
    await tapKey(tester, 'group-choice-1');
    expect(ws.groupTabs(0), [0], reason: 'still there');
    expect(ws.groupTabs(1), [0, 1]);
    expect((ws.focusedView, ws.activeTab), (1, 0));
    expect(ws.groupsHolding(0), 2);
  }, variant: desktop);

  /// Closes an open menu, by a click outside it.
  Future<void> clickAway(WidgetTester tester) async {
    await tester.tapAt(const Offset(500, 595));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('group-choice-heading')), findsNothing);
  }

  testWidgets('the views to move or clone a tab to are named by where they '
      'are, numbered when several are on one side', (tester) async {
    await show(tester, 'uno');
    String choice(int g) => tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(Key('group-choice-$g')),
            matching: find.byType(Text),
          ),
        )
        .data!;
    Future<void> menuOf(int view, String item) async {
      await rightClick(tester, inGroup(view, 'tab-0'));
      await tapKey(tester, item);
    }

    // Side by side.
    await ctrlBackslash(tester);
    await menuOf(1, 'tab-menu-move-to');
    expect(find.text('Move to'), findsOneWidget);
    expect(choice(0), 'Left view: [Untitled]');
    await clickAway(tester);
    await menuOf(0, 'tab-menu-clone-to');
    expect(find.text('Clone to'), findsOneWidget);
    expect(choice(1), 'Right view: [Untitled]');
    await clickAway(tester);

    // Three columns, each wide enough to show its tab whole.
    tester.view.physicalSize = const Size(1600, 600);
    await tester.pumpAndSettle();
    await ctrlBackslash(tester);
    expect(ws.groupColumns, [1, 1, 1]);
    await menuOf(1, 'tab-menu-move-to');
    expect(choice(0), startsWith('Left view: '));
    expect(choice(2), startsWith('Right view: '));
    await clickAway(tester);
    await menuOf(2, 'tab-menu-move-to');
    expect(choice(0), startsWith('Left view 1: '));
    expect(choice(1), startsWith('Left view 2: '));
    await clickAway(tester);
  }, variant: desktop);

  testWidgets('stacked views are named above and below', (tester) async {
    await show(tester, 'uno');
    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    expect(ws.groupColumns, [2]);
    await rightClick(tester, inGroup(1, 'tab-0'));
    await tapKey(tester, 'tab-menu-move-to');
    expect(find.textContaining('View above: '), findsOneWidget);
    await clickAway(tester);
    await rightClick(tester, inGroup(0, 'tab-0'));
    await tapKey(tester, 'tab-menu-clone-to');
    expect(find.textContaining('View below: '), findsOneWidget);
    await clickAway(tester);
  }, variant: desktop);

  testWidgets('Esc closes Move to…, and typing goes back to the text', (
    tester,
  ) async {
    await show(tester, 'uno');
    bool typing() => FocusManager.instance.primaryFocus?.debugLabel == 'editor';
    await rightClick(tester, find.byKey(const Key('tab-0')));
    await tapKey(tester, 'tab-menu-move-to');
    expect(find.byKey(const Key('group-choice-heading')), findsOneWidget);
    expect(typing(), isFalse, reason: 'the menu has the keys');
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const Key('group-choice-heading')), findsNothing);
    expect(typing(), isTrue);
    expect(ws.viewCount, 1);
  }, variant: desktop);

  testWidgets('a tab dragged onto another view moves there', (tester) async {
    await show(tester, 'uno');
    await ctrlBackslash(tester);
    await key(tester, LogicalKeyboardKey.keyT, ctrl: true); // in view 2
    expect(ws.groupTabs(1), [0, 1]);
    final from = tester.getCenter(inGroup(1, 'tab-1'));
    final to = tester.getCenter(find.byKey(ValueKey('group-${ws.groupId(0)}')));
    final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump(const Duration(milliseconds: 20));
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(ws.groupTabs(0), [0, 1]);
    expect(ws.groupTabs(1), [0], reason: 'it left');
    expect((ws.focusedView, ws.activeTab), (0, 1));
  }, variant: desktop);

  /// Ends this run and starts aued again on the same settings, with a new
  /// workspace (as from a command line naming no files).
  Future<EditorViewState> restart(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    ws.dispose();
    ws = lib.newWorkspace();
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  String names(int view) =>
      [for (final i in ws.groupTabs(view)) ws.tabPath(i)?.split('/').last]
          .join(' ');

  testWidgets('the views and their files come back next time; a missing '
      'file is told', (tester) async {
    final dir = Directory.systemTemp.createTempSync('aued_groups_');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final name in ['a', 'b', 'c']) {
      File('${dir.path}/$name.txt').writeAsStringSync(name);
    }
    ws.open('${dir.path}/a.txt');
    ws.open('${dir.path}/b.txt');
    await show(tester, '');
    await ctrlBackslash(tester); // a clone of b.txt, to the right
    ws.open('${dir.path}/c.txt');
    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    await tester.drag(
      find.byKey(const Key('split-divider')).first,
      const Offset(-100, 0),
    );
    await tester.pumpAndSettle();
    final width = layout()!.widths.first;
    expect(width, lessThan(0.5));

    File('${dir.path}/a.txt').deleteSync();
    await restart(tester);
    expect(ws.groupColumns, [1, 2]);
    expect(names(0), 'b.txt', reason: 'a.txt is gone');
    expect(names(1), 'b.txt c.txt');
    expect(names(2), 'c.txt');
    expect(ws.focusedView, 2);
    expect(layout()!.widths.first, closeTo(width, 0.001));
    expect(
      find.text("Could not reopen 1 of the last session's files"),
      findsOneWidget,
    );
  }, variant: desktop);

  testWidgets('with Reopen files at start off, the views come back without '
      'their files', (tester) async {
    final dir = Directory.systemTemp.createTempSync('aued_groups_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/a.txt').writeAsStringSync('a');
    ws.open('${dir.path}/a.txt');
    await show(tester, '');
    await ctrlBackslash(tester);
    await pickMenu(tester, 'menu-group-view', 'menu-reopen-files');
    expect(saved['reopen_files'], 'off');

    final s = await restart(tester);
    expect(s.reopenFiles, isFalse);
    expect(ws.groupColumns, [1, 1]);
    expect(ws.tabCount, 1);
    expect(ws.tabPath(0), isNull, reason: 'an empty tab in both');
  }, variant: desktop);
}
