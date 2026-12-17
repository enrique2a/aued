// Android only: the shared storage's access for the app's own browser
// (where there is no system picker), and the back button. A fake stands
// in for MainActivity.kt; folders are temporary ones. The picker has its
// own tests in picker_test.dart.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;

/// Grants access when asked if `grant` is set, and counts the asks. With
/// `picker`, the system's picker gives `toOpen` and makes `toCreate`,
/// recording what is written and deleted; without, there is none, as
/// MainActivity.kt not answering.
class FakeStorage implements Storage {
  FakeStorage(
    this.shared,
    this.app, {
    required this.grant,
    this.picker = false,
  });

  final String shared;
  final String app;
  final bool grant;
  final bool picker;
  bool access = false;
  int requests = 0;

  /// What the picker gives to open (empty: cancelled).
  List<PickedDocument> toOpen = [];

  /// Where the picker makes a new document (null: cancelled).
  NewDocument? toCreate;

  /// A write fails with this message.
  String? failWrite;

  final Map<String, Uint8List> written = {};
  final List<String> deleted = [];
  final List<String> offered = [];

  void _noPicker() {
    if (!picker) throw MissingPluginException('no picker');
  }

  @override
  Future<List<PickedDocument>> openDocuments() async {
    _noPicker();
    return toOpen;
  }

  @override
  Future<NewDocument?> createDocument(String name) async {
    _noPicker();
    offered.add(name);
    return toCreate;
  }

  @override
  Future<void> writeDocument(String address, Uint8List bytes) async {
    _noPicker();
    final failure = failWrite;
    if (failure != null) {
      throw PlatformException(code: 'write', message: failure);
    }
    written[address] = bytes;
  }

  /// The documents kept from earlier runs that can still be read, by
  /// address.
  final Map<String, PickedDocument> stored = {};

  /// The addresses asked for with readDocuments, each call's.
  final List<List<String>> reads = [];

  /// The addresses whose access was kept at the last tidyAccess.
  List<String>? tidied;

  @override
  Future<List<PickedDocument>> readDocuments(List<String> addresses) async {
    _noPicker();
    reads.add(addresses);
    return [for (final a in addresses) ?stored[a]];
  }

  @override
  Future<void> tidyAccess(List<String> keep) async {
    _noPicker();
    tidied = keep;
  }

  /// What other apps sent before the app asked.
  List<Incoming> pending = [];

  /// Where what is sent while the app runs goes.
  void Function(List<Incoming>)? handler;

  @override
  Future<List<Incoming>> incoming() async {
    _noPicker();
    final items = pending;
    pending = [];
    return items;
  }

  @override
  void onIncoming(void Function(List<Incoming>)? handle) => handler = handle;

  @override
  Future<void> deleteDocument(String address) async {
    _noPicker();
    deleted.add(address);
  }

  @override
  Future<bool> hasAccess() async => access;

  @override
  Future<bool> requestAccess() async {
    requests++;
    access = grant;
    return access;
  }

  @override
  Future<String> sharedFolder() async => shared;

  @override
  Future<String> appFolder() async => app;
}

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late String shared;
  late String app;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_android_')
          .resolveSymbolicLinksSync(),
    );
    shared = '${dir.path}/shared';
    app = '${dir.path}/app';
    Directory('$shared/Documents').createSync(recursive: true);
    Directory(app).createSync();
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester, Storage storage) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr, storage: storage));
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> ctrlO(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  final question = find.byKey(const Key('question'));

  testWidgets('without access, Open asks once; granted, it starts in the '
      'shared storage', (tester) async {
    final storage = FakeStorage(shared, app, grant: true);
    final s = await show(tester, storage);
    await ctrlO(tester);
    expect(find.text(tr('storage-access-question')), findsOneWidget);
    await tester.tap(find.byKey(const Key('yes')));
    await tester.pumpAndSettle();
    expect(storage.requests, 1);
    expect(s.browser?.dir, shared);
    expect(find.text('Documents/'), findsOneWidget);
  });

  testWidgets('refused, it starts in the app folder, says why, and does not '
      'ask again', (tester) async {
    final storage = FakeStorage(shared, app, grant: false);
    final s = await show(tester, storage);
    await ctrlO(tester);
    await tester.tap(find.byKey(const Key('no')));
    await tester.pumpAndSettle();
    expect(storage.requests, 0);
    expect(s.browser?.dir, app);
    expect(find.text(tr('storage-app-folder-only')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await ctrlO(tester);
    expect(question, findsNothing);
    expect(s.browser?.dir, app);
  });

  testWidgets('with access, or a file open, nothing is asked', (tester) async {
    final storage = FakeStorage(shared, app, grant: true)..access = true;
    final s = await show(tester, storage);
    await ctrlO(tester);
    expect(question, findsNothing);
    expect(s.browser?.dir, shared);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    storage.access = false;
    File('$app/nota.txt').writeAsStringSync('hola');
    ws.open('$app/nota.txt');
    await ctrlO(tester);
    expect(question, findsNothing, reason: "the file's folder is used");
    expect(s.browser?.dir, app);
  });

  testWidgets('back closes the browser, then find, then quits, asking if '
      'anything is unsaved', (tester) async {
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
    final storage = FakeStorage(shared, app, grant: true)..access = true;
    final s = await show(tester, storage);
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await ctrlO(tester);
    expect(s.browser, isNotNull);
    await back();
    expect(s.browser, isNull);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(s.search, isNotNull);
    await back();
    expect(s.search, isNull);

    ws.insert('x');
    await back();
    expect(find.byKey(const Key('save-changes')), findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await tester.pumpAndSettle();
    expect(popped, isNot(contains('SystemNavigator.pop')));

    await back();
    await tester.tap(find.byKey(const Key('save-changes-discard')));
    await tester.pumpAndSettle();
    expect(popped, contains('SystemNavigator.pop'));
  });
}
