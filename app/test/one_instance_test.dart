// One aued per screen or session (desktops), with the real library: a
// later launch on this screen hands its command line over (a fake stands
// in for the runner's channel), and at start an aued open in another
// session may be asked to close and bring its tabs here.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/instance.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'save_as_test.dart' show statusText;

/// The runner's channel: the test calls `handler` as a later launch would.
class FakeInstance implements Instance {
  void Function(List<String> args)? handler;

  @override
  void onOpen(void Function(List<String> args)? handle) => handler = handle;
}

void main() {
  late AuedLib lib;
  late Directory dir;
  late String settings;
  late Map<String, String> saved;
  late FakeInstance instance;
  late List<String> exits;
  final workspaces = <Workspace>[];
  final stores = <UnsavedStore>[];

  setUpAll(() => lib = loadLib());
  setUp(() {
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_one_instance_')
          .resolveSymbolicLinksSync(),
    );
    settings = '${dir.path}/aued/settings';
    saved = {};
    instance = FakeInstance();
    exits = [];
    final exit = EditorViewState.exitApp;
    EditorViewState.exitApp = () async => exits.add('exit');
    addTearDown(() => EditorViewState.exitApp = exit);
    final wait = EditorViewState.closeOthersWait;
    addTearDown(() => EditorViewState.closeOthersWait = wait);
  });
  tearDown(() {
    for (final store in stores) {
      store.dispose();
    }
    stores.clear();
    for (final ws in workspaces) {
      ws.dispose();
    }
    workspaces.clear();
    dir.deleteSync(recursive: true);
  });

  const desktop = TargetPlatformVariant({TargetPlatform.linux});

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Workspace newWorkspace() {
    final ws = lib.newWorkspace()..useKey(settings);
    workspaces.add(ws);
    return ws;
  }

  /// Starts the app (a new run) on `ws`.
  Future<EditorViewState> start(WidgetTester tester, Workspace ws) async {
    await tester.pumpWidget(
      EditorApp(
        key: UniqueKey(),
        workspace: ws,
        tr: tr,
        preferences: Preferences.memory(saved),
        openUnsaved: () => lib.openUnsaved(settings),
        otherSessions: OtherSessions(lib, settings),
        instance: instance,
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  /// An aued in another session: a store holding `text` as unsaved.
  (UnsavedStore, Workspace) elsewhere(String text) {
    final ws = newWorkspace()..insert(text);
    final store = lib.openUnsaved(settings)..keep(ws);
    stores.add(store);
    return (store, ws);
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  String file(String name, String text) =>
      (File('${dir.path}/$name')..writeAsStringSync(text)).path;

  test('relative paths are made absolute against the launch folder', () {
    expect(resolveArgs(['-r', 'a.txt', '/b.txt', ''], '/home/ana'), [
      '-r',
      '/home/ana/a.txt',
      '/b.txt',
      '',
    ]);
  });

  testWidgets('a later launch on this screen hands its files over', (
    tester,
  ) async {
    final ws = newWorkspace();
    await start(tester, ws);
    expect(find.byKey(const Key('other-session-dialog')), findsNothing);
    final a = file('a.txt', 'uno');
    final b = file('b.txt', 'dos');
    instance.handler!(['-r', a]);
    await settle(tester);
    expect(ws.tabPath(ws.activeTab), a);
    expect(ws.tabReadOnly(ws.activeTab), isTrue);
    expect(status(), 'Opened a.txt');

    instance.handler!([b]);
    await settle(tester);
    expect(ws.text, 'dos');
    instance.handler!([a]);
    await settle(tester);
    expect(ws.tabCount, 2, reason: 'already open: its tab');
    expect(ws.text, 'uno');

    instance.handler!([]);
    await settle(tester);
    expect(ws.tabCount, 2, reason: 'no files: only comes forward');
  }, variant: desktop);

  testWidgets('aued open in another session: its tabs come here when it '
      'closes', (tester) async {
    final (there, _) = elsewhere('allá');
    final ws = newWorkspace();
    await start(tester, ws);
    expect(find.byKey(const Key('other-session-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('other-session-bring')));
    await settle(tester);
    expect(there.quitRequested, isTrue);
    expect(status(), tr('other-session-closing'));

    // The other one sees it as it keeps, and closes.
    there.answerQuit(closing: true);
    stores.remove(there);
    there.dispose();
    await settle(tester);
    expect(ws.text, 'allá');
    expect(ws.tabIsDirty(ws.activeTab), isTrue);
    expect(exits, isEmpty);
  }, variant: desktop);

  testWidgets('one that refuses, or doesn\'t answer, is told; then another '
      'one opens here', (tester) async {
    final (there, _) = elsewhere('allá');
    final ws = newWorkspace();
    await start(tester, ws);
    await tester.tap(find.byKey(const Key('other-session-bring')));
    await settle(tester);
    there.answerQuit(closing: false);
    await settle(tester);
    expect(
      find.text(tr('other-session-refused')),
      findsOneWidget,
      reason: 'asked again, saying why',
    );

    EditorViewState.closeOthersWait = Duration.zero;
    await tester.tap(find.byKey(const Key('other-session-bring')));
    await settle(tester);
    expect(find.text(tr('other-session-no-answer')), findsOneWidget);

    await tester.tap(find.byKey(const Key('other-session-another')));
    await settle(tester);
    expect(find.byKey(const Key('other-session-dialog')), findsNothing);
    expect(ws.tabCount, 1);
    expect(ws.text, '', reason: 'its tabs stay there');
    expect(lib.unsavedOthers(settings), [
      1,
      2,
    ], reason: 'still open there, and this one in its own folder');
  }, variant: desktop);

  testWidgets('Cancel doesn\'t open', (tester) async {
    elsewhere('allá');
    await start(tester, newWorkspace());
    await tester.tap(find.byKey(const Key('other-session-cancel')));
    await settle(tester);
    expect(exits, ['exit']);
  }, variant: desktop);

  testWidgets('asked to close from another session: it keeps its changes '
      'and closes, unless one can\'t be kept', (tester) async {
    final ws = newWorkspace();
    await start(tester, ws);
    ws.insert('mío');
    await tester.pump(const Duration(seconds: 3));
    expect(lib.unsavedOthers(settings), [1]);

    // A password tab with no key: its changes can't be kept.
    ws.newTab();
    ws.insert('secreto');
    ws.saveAsWithPassword('${dir.path}/p.age', 'x7#Kq9!mPz2w');
    ws.insert(' nuevo');
    lib.askToQuit(settings, 1);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(lib.quitState(settings, 1), QuitState.refused);
    expect(status(), tr('quit-request-refused'));
    expect(exits, isEmpty);

    ws.closeTab(ws.activeTab);
    lib.askToQuit(settings, 1);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(exits, ['exit']);
    expect(lib.quitState(settings, 1), QuitState.closed);
    final store = lib.openUnsaved(settings);
    stores.add(store);
    final here = newWorkspace();
    expect(store.restore(here).tabs, 1);
    expect(here.text, 'mío');
  }, variant: desktop);
}
