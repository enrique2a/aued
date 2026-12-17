// Android: documents the system handed out (the picker, Open with) come
// back at the next start, in the views and with their unsaved changes,
// and in Open recent. A fake stands in for MainActivity.kt.

import 'dart:convert';
import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/recent.dart';
import 'package:aued/src/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'android_test.dart' show FakeStorage;
import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Directory dir;
  late String settings;
  late Map<String, String> saved;
  late RecentFiles recent;
  final workspaces = <Workspace>[];

  setUpAll(() => lib = loadLib());
  setUp(() {
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_picked_restart_')
          .resolveSymbolicLinksSync(),
    );
    settings = '${dir.path}/aued/settings';
    saved = {};
    recent = RecentFiles(lib, settings);
  });
  tearDown(() {
    for (final ws in workspaces) {
      ws.dispose();
    }
    workspaces.clear();
    dir.deleteSync(recursive: true);
  });

  const android = TargetPlatformVariant({TargetPlatform.android});

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  PickedDocument doc(String address, String name, String text) =>
      (address: address, name: name, bytes: utf8.encode(text));

  FakeStorage newStorage() =>
      FakeStorage(dir.path, dir.path, grant: false, picker: true);

  /// Starts the app on a new workspace (a new run).
  Future<Workspace> start(
    WidgetTester tester,
    FakeStorage storage, [
    void Function(Workspace)? before,
  ]) async {
    final ws = lib.newWorkspace()..useKey(settings);
    workspaces.add(ws);
    before?.call(ws);
    await tester.pumpWidget(
      EditorApp(
        key: UniqueKey(),
        workspace: ws,
        tr: tr,
        preferences: Preferences.memory(saved),
        openUnsaved: () => lib.openUnsaved(settings),
        storage: storage,
        recent: recent,
      ),
    );
    await tester.pumpAndSettle();
    return ws;
  }

  /// Closes the app, as quitting does (the last changes are written).
  Future<void> stop(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  List<String> names(Workspace ws) => [
    for (var i = 0; i < ws.tabCount; i++) ws.tabDisplayName(i),
  ];

  testWidgets('documents come back next time: in their views, with their '
      'changes, and one changed elsewhere says so', (tester) async {
    var storage = newStorage();
    storage.toOpen = [
      doc('content://d/a', 'a.txt', 'uno'),
      doc('content://d/b', 'b.txt', 'dos'),
    ];
    var ws = await start(tester, storage);
    await pickMenu(tester, 'menu-group-file', 'menu-open');
    expect(names(ws), ['a.txt', 'b.txt']);
    ws.insert('¡');
    await tester.pump();
    await stop(tester);

    // Next run: b changed elsewhere meanwhile.
    storage = newStorage();
    storage.stored['content://d/a'] = doc('content://d/a', 'a.txt', 'uno');
    storage.stored['content://d/b'] = doc('content://d/b', 'b.txt', 'DOS');
    ws = await start(tester, storage);
    expect(storage.reads, hasLength(1), reason: 'all read at once');
    expect(storage.reads.single.toSet(), {'content://d/a', 'content://d/b'});
    expect(names(ws), ['a.txt', 'b.txt']);
    expect(ws.tabIsDocument(0) && ws.tabIsDocument(1), isTrue);
    expect(ws.tabIsDirty(0), isFalse);
    expect(ws.tabIsDirty(1), isTrue);
    expect(ws.tabPath(ws.activeTab), 'content://d/b', reason: 'shown before');
    expect(ws.text, '¡dos', reason: 'the changes, on its old text');
    expect(find.byKey(const Key('restore-report')), findsOneWidget);
    expect(find.textContaining('b.txt'), findsWidgets);
    await tester.tap(find.byKey(const Key('restore-report-ok')));
    await tester.pumpAndSettle();
    // Access kept to what is open or recent only.
    expect(storage.tidied?.toSet(), {'content://d/a', 'content://d/b'});
  }, variant: android);

  testWidgets('one that can no longer be read: its changes come back '
      'untitled, a clean one is not reopened', (tester) async {
    var storage = newStorage();
    storage.toOpen = [
      doc('content://d/a', 'a.txt', 'uno'),
      doc('content://d/b', 'b.txt', 'dos'),
    ];
    var ws = await start(tester, storage);
    await pickMenu(tester, 'menu-group-file', 'menu-open');
    ws.insert('¡');
    await tester.pump();
    await stop(tester);

    storage = newStorage();
    ws = await start(tester, storage);
    expect(names(ws), ['b.txt'], reason: 'only the one with changes');
    expect(ws.tabIsDocument(0), isFalse);
    expect(ws.text, '¡dos');
    expect(find.byKey(const Key('restore-report')), findsOneWidget);
    await tester.tap(find.byKey(const Key('restore-report-ok')));
    await tester.pumpAndSettle();
    expect(status(), tr('unsaved-restored', {'count': '1'}));
  }, variant: android);

  testWidgets('nothing waits when no document is kept', (tester) async {
    final storage = newStorage();
    await start(tester, storage, (ws) => ws.insert('hola'));
    expect(storage.reads, isEmpty);
    expect(storage.tidied, isEmpty);
  }, variant: android);

  testWidgets('Open recent lists documents by name and reads them again; '
      'one gone leaves the list', (tester) async {
    final storage = newStorage();
    storage.toOpen = [doc('content://d/a', 'a.txt', 'uno')];
    var ws = await start(tester, storage);
    await pickMenu(tester, 'menu-group-file', 'menu-open');
    expect(recent.list(), [documentEntry('content://d/a', 'a.txt')]);
    // Saved as a new document: that one is recent too.
    storage.toCreate = (address: 'content://d/c', name: 'c.txt');
    await pickMenu(tester, 'menu-group-file', 'menu-save-as');
    expect(recent.list(), [
      documentEntry('content://d/c', 'c.txt'),
      documentEntry('content://d/a', 'a.txt'),
    ]);
    await stop(tester);

    storage.stored['content://d/a'] = doc('content://d/a', 'a.txt', 'UNO');
    saved.clear(); // No views to reopen.
    ws = await start(tester, storage);
    // c.txt, open last time, can't be read: the report says so.
    await tester.tap(find.byKey(const Key('restore-report-ok')));
    await tester.pumpAndSettle();
    await openMenu(tester, 'menu-group-file', ['menu-open-recent']);
    expect(find.byKey(const Key('recent-1')), findsOneWidget);
    expect(find.text('a.txt'), findsOneWidget);
    await closeMenus(tester);
    await closeMenus(tester);
    await pickMenu(tester, 'menu-group-file', 'recent-1', ['menu-open-recent']);
    expect(ws.tabPath(ws.activeTab), 'content://d/a');
    expect(ws.text, 'UNO');

    await pickMenu(tester, 'menu-group-file', 'recent-1', ['menu-open-recent']);
    expect(status(), tr('recent-missing', {'file': 'c.txt'}));
    expect(recent.list(), [documentEntry('content://d/a', 'a.txt')]);
  }, variant: android);

  testWidgets('a document sent at start opens after the restore; a '
      'read-only one stays out of the recent files', (tester) async {
    var storage = newStorage();
    storage.toOpen = [doc('content://d/a', 'a.txt', 'uno')];
    await start(tester, storage);
    await pickMenu(tester, 'menu-group-file', 'menu-open');
    await stop(tester);

    storage = newStorage();
    storage.stored['content://d/a'] = doc('content://d/a', 'a.txt', 'uno');
    storage.pending = [
      IncomingDocument(
        doc('content://mail/1', 'm.txt', 'correo'),
        writable: false,
      ),
    ];
    final ws = await start(tester, storage);
    expect(names(ws), ['a.txt', 'm.txt']);
    expect(ws.tabDisplayName(ws.activeTab), 'm.txt');
    expect(recent.list(), [documentEntry('content://d/a', 'a.txt')]);
    expect(storage.tidied?.toSet(), {'content://d/a', 'content://mail/1'});
  }, variant: android);
}
