// Unsaved changes kept between runs, with the real library and a
// temporary settings folder: written as you work, back at the next
// start, and quitting doesn't ask about them.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Directory dir;
  late String settings;
  late Map<String, String> saved;
  final workspaces = <Workspace>[];

  setUpAll(() => lib = loadLib());
  setUp(() {
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_unsaved_')
          .resolveSymbolicLinksSync(),
    );
    settings = '${dir.path}/aued/settings';
    saved = {};
  });
  tearDown(() {
    for (final ws in workspaces) {
      ws.dispose();
    }
    workspaces.clear();
    dir.deleteSync(recursive: true);
  });

  const desktop = TargetPlatformVariant({TargetPlatform.linux});

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  /// Starts the app on a new workspace (a new run), keeping unsaved
  /// changes beside `settings`.
  Future<(Workspace, EditorViewState)> start(WidgetTester tester) async {
    final ws = lib.newWorkspace()..useKey(settings);
    workspaces.add(ws);
    await tester.pumpWidget(
      EditorApp(
        key: UniqueKey(),
        workspace: ws,
        tr: tr,
        preferences: Preferences.memory(saved),
        openUnsaved: () => lib.openUnsaved(settings),
      ),
    );
    await tester.pump();
    return (ws, tester.state<EditorViewState>(find.byType(EditorView)));
  }

  /// Closes the app, as quitting does (the last changes are written).
  Future<void> stop(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// The copies of unsaved text kept now.
  List<String> copies() => [
    for (final f in Directory(
      '${dir.path}/aued/unsaved',
    ).listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.txt') || f.path.endsWith('.age'))
        f.uri.pathSegments.last,
  ];

  testWidgets('unsaved tabs come back next time, and quitting does not '
      'ask about them', (tester) async {
    final file = File('${dir.path}/a.txt')..writeAsStringSync('uno');
    var (ws, s) = await start(tester);
    expect(s.keepUnsaved, isTrue);
    ws.insert('una nota');
    ws.open(file.path);
    ws.cursor = 3;
    ws.insert(' más');
    await tester.pump();
    // Written within a few seconds.
    await tester.pump(const Duration(seconds: 4));
    expect(copies(), hasLength(2));

    var quits = false;
    s.confirmQuit().then((yes) => quits = yes);
    await settle(tester);
    expect(find.byKey(const Key('save-changes')), findsNothing);
    expect(quits, isTrue);
    await stop(tester);

    (ws, s) = await start(tester);
    expect(ws.tabCount, 2);
    expect(ws.text, 'uno más');
    expect(ws.isDirty, isTrue);
    expect(status(), 'Unsaved changes from last time are back (2 tabs)');
    ws.switchTab(0);
    expect(ws.text, 'una nota');
    expect(File(file.path).readAsStringSync(), 'uno', reason: 'not saved');
    await stop(tester);
  }, variant: desktop);

  testWidgets('Android: Back writes the changes and lets their folder go, '
      'so the next start in the same process finds them', (tester) async {
    final popped = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        popped.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final (ws, _) = await start(tester);
    ws.insert('sin guardar');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(popped, contains('SystemNavigator.pop'));

    // The old app is never disposed (Android kept the process); a new
    // start must still get the folder.
    final store = lib.openUnsaved(settings);
    addTearDown(store.dispose);
    final next = lib.newWorkspace();
    workspaces.add(next);
    expect(store.restore(next).tabs, 1);
    expect(next.text, 'sin guardar');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android: detached lets the folder go; brought back, it keeps '
      'again', (tester) async {
    final (ws, view) = await start(tester);
    ws.insert('uno');
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    var store = lib.openUnsaved(settings);
    final other = lib.newWorkspace();
    workspaces.add(other);
    expect(store.restore(other).tabs, 1, reason: 'written and let go');
    store.dispose();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    // The app holds its folder again: another start gets an empty one.
    store = lib.openUnsaved(settings);
    addTearDown(store.dispose);
    final third = lib.newWorkspace();
    workspaces.add(third);
    expect(store.restore(third).tabs, 0, reason: 'held by the app');
    expect(await view.confirmQuit(), isTrue, reason: 'kept, so not asked');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a password tab without a key is still asked about, alone; '
      'closing a tab still asks', (tester) async {
    var (ws, s) = await start(tester);
    ws.insert('libre');
    ws.newTab();
    ws.insert('secreto');
    ws.saveAsWithPassword('${dir.path}/p.age', 'x7#Kq9!mPz2w');
    ws.insert(' nuevo');
    await tester.pump();

    s.confirmQuit();
    await settle(tester);
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    expect(find.textContaining('p.age'), findsWidgets);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await settle(tester);

    // Ctrl+W on the kept untitled tab asks too.
    ws.switchTab(0);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-discard')));
    await settle(tester);
    expect(ws.tabCount, 1);
    await stop(tester);
  }, variant: desktop);

  testWidgets('files gone or changed since are told in a dialog', (
    tester,
  ) async {
    final gone = File('${dir.path}/gone.txt')..writeAsStringSync('x');
    final changed = File('${dir.path}/changed.txt')..writeAsStringSync('y');
    var (ws, _) = await start(tester);
    for (final f in [gone, changed]) {
      ws.open(f.path);
      ws.insert('nuevo ');
    }
    await tester.pump();
    await stop(tester);
    gone.deleteSync();
    changed.writeAsStringSync('changed elsewhere');

    (ws, _) = await start(tester);
    await settle(tester);
    expect(find.byKey(const Key('restore-report')), findsOneWidget);
    expect(find.byKey(const Key('unsaved-not-found')), findsOneWidget);
    expect(find.byKey(const Key('unsaved-changed')), findsOneWidget);
    expect(find.text('gone.txt'), findsWidgets);
    await tester.tap(find.byKey(const Key('restore-report-ok')));
    await settle(tester);
    expect(find.byKey(const Key('restore-report')), findsNothing);
    expect(ws.tabCount, 2);
    await stop(tester);
  }, variant: desktop);

  testWidgets('turning it off asks, deletes what was kept, and quitting '
      'asks again', (tester) async {
    final (ws, s) = await start(tester);
    ws.insert('una nota');
    await tester.pump(const Duration(seconds: 4));
    expect(copies(), hasLength(1));

    await pickMenu(tester, 'menu-group-view', 'menu-keep-unsaved');
    expect(find.byKey(const Key('question')), findsOneWidget);
    await tester.tap(find.byKey(const Key('no')));
    await settle(tester);
    expect(s.keepUnsaved, isTrue);

    await pickMenu(tester, 'menu-group-view', 'menu-keep-unsaved');
    await tester.tap(find.byKey(const Key('yes')));
    await settle(tester);
    expect(s.keepUnsaved, isFalse);
    expect(saved['keep_unsaved'], 'off');
    expect(copies(), isEmpty);
    s.confirmQuit();
    await settle(tester);
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await settle(tester);

    // On again: kept again.
    await pickMenu(tester, 'menu-group-view', 'menu-keep-unsaved');
    expect(s.keepUnsaved, isTrue);
    expect(copies(), hasLength(1));
    await stop(tester);
  }, variant: desktop);

  testWidgets('with Reopen files off, only tabs with changes come back', (
    tester,
  ) async {
    saved['reopen_files'] = 'off';
    final clean = File('${dir.path}/clean.txt')..writeAsStringSync('igual');
    var (ws, _) = await start(tester);
    ws.open(clean.path);
    ws.newTab();
    ws.insert('cambiado');
    await tester.pump();
    await stop(tester);

    (ws, _) = await start(tester);
    expect(ws.tabCount, 1);
    expect(ws.text, 'cambiado');
    await stop(tester);
  }, variant: desktop);

  testWidgets('a failed write is told once, and quitting asks then', (
    tester,
  ) async {
    final (ws, s) = await start(tester);
    final folder = Directory('${dir.path}/aued/unsaved')
        .listSync()
        .whereType<Directory>()
        .single;
    // The list of tabs can't be written there.
    Directory('${folder.path}/session').createSync();
    ws.insert('una nota');
    await tester.pump(const Duration(seconds: 4));
    expect(status(), startsWith("Couldn't keep unsaved changes:"));
    s.confirmQuit();
    await settle(tester);
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await settle(tester);
    Directory('${folder.path}/session').deleteSync();
    await stop(tester);
  }, variant: desktop);
}
