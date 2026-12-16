// View ▸ System file dialogs (desktops): Open and Save as through the
// platform's dialogs (a stand-in here), and the app's file browser when
// they are off, missing or failing.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/file_dialogs.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

/// Answers each call with the next of `answers` (null: no dialog), and
/// keeps what it was asked.
class FakeDialogs implements FileDialogs {
  FakeDialogs(this.answers);

  final List<List<String>?> answers;
  final calls = <Map<String, String>>[];

  Future<List<String>?> _next(Map<String, String> call) async {
    calls.add(call);
    return answers.removeAt(0);
  }

  @override
  Future<List<String>?> open({
    required String folder,
    required String title,
    required String allFiles,
  }) => _next({
    'method': 'open',
    'folder': folder,
    'title': title,
    'all_files': allFiles,
  });

  @override
  Future<List<String>?> save({
    required String folder,
    required String name,
    required String title,
    required String allFiles,
  }) => _next({
    'method': 'save',
    'folder': folder,
    'name': name,
    'title': title,
    'all_files': allFiles,
  });
}

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late Map<String, String> saved;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    saved = {};
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_file_dialogs_')
          .resolveSymbolicLinksSync(),
    );
    File('${dir.path}/a.txt').writeAsStringSync('AAA');
    File('${dir.path}/b.txt').writeAsStringSync('BBB');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<EditorViewState> show(
    WidgetTester tester,
    FileDialogs? dialogs, {
    bool remote = false,
  }) async {
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory(saved),
        fileDialogs: dialogs,
        remoteSession: remote,
      ),
    );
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

  List<String?> tabs() => [
    for (var i = 0; i < ws.tabCount; i++) ws.tabPath(i)?.split('/').last,
  ];

  const desktop = TargetPlatformVariant({TargetPlatform.linux});

  testWidgets('Ctrl+O opens the files picked, each in a tab', (tester) async {
    final dialogs = FakeDialogs([
      ['${dir.path}/a.txt', '${dir.path}/b.txt'],
    ]);
    final s = await show(tester, dialogs);
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    expect(s.browser, isNull, reason: 'no browser');
    expect(tabs(), ['a.txt', 'b.txt'], reason: 'the empty tab gave way');
    expect(dialogs.calls.single, {
      'method': 'open',
      'folder': '',
      'title': 'Open',
      'all_files': 'All files',
    });
  }, variant: desktop);

  testWidgets('a cancelled dialog changes nothing', (tester) async {
    final dialogs = FakeDialogs([[], []]);
    final s = await show(tester, dialogs);
    ws.insert('hola');
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true);
    expect(s.browser, isNull);
    expect(tabs(), [null]);
    expect(ws.isDirty, isTrue);
    expect(dialogs.calls.map((c) => c['method']), ['open', 'save']);
  }, variant: desktop);

  testWidgets('Save on an untitled tab saves where the dialog says, '
      'offering its name', (tester) async {
    final path = '${dir.path}/nueva.txt';
    final dialogs = FakeDialogs([
      [path],
    ]);
    final s = await show(tester, dialogs);
    ws.insert('hola');
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true);
    expect(s.browser, isNull);
    expect(File(path).readAsStringSync(), 'hola');
    expect(ws.tabPath(0), path);
    expect(dialogs.calls.single['title'], 'Save as');
    expect(dialogs.calls.single['name'], '');
  }, variant: desktop);

  testWidgets('Save as starts in the file\'s folder with its name, and '
      'replaces a file without asking again', (tester) async {
    ws.open('${dir.path}/a.txt');
    final dialogs = FakeDialogs([
      ['${dir.path}/b.txt'],
    ]);
    await show(tester, dialogs);
    await press(tester, LogicalKeyboardKey.keyS, ctrl: true, shift: true);
    expect(dialogs.calls.single['folder'], dir.path);
    expect(dialogs.calls.single['name'], 'a.txt');
    expect(find.byKey(const Key('question')), findsNothing);
    expect(File('${dir.path}/b.txt').readAsStringSync(), 'AAA');
    expect(tabs(), ['b.txt']);
  }, variant: desktop);

  testWidgets('no dialog (or a failing one): the browser instead', (
    tester,
  ) async {
    final s = await show(tester, FakeDialogs([null]));
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    expect(s.browser?.mode, BrowserMode.open);
  }, variant: desktop);

  testWidgets('View ▸ System file dialogs off: the browser; saved', (
    tester,
  ) async {
    final dialogs = FakeDialogs([]);
    final s = await show(tester, dialogs);
    expect(s.systemFileDialogs, isTrue, reason: 'on at first');
    await pickMenu(tester, 'menu-group-view', 'menu-system-file-dialogs');
    expect(s.systemFileDialogs, isFalse);
    expect(saved['system_file_dialogs'], 'off');
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    expect(s.browser?.mode, BrowserMode.open);
    expect(dialogs.calls, isEmpty);
  }, variant: desktop);

  testWidgets('over remote desktop the browser is the default', (tester) async {
    final s = await show(tester, FakeDialogs([]), remote: true);
    expect(s.systemFileDialogs, isFalse);
  }, variant: desktop);

  testWidgets('without dialogs the menu has no such entry', (tester) async {
    await show(tester, null);
    await openMenu(tester, 'menu-group-view');
    expect(find.byKey(const Key('menu-system-file-dialogs')), findsNothing);
  }, variant: desktop);

  testWidgets('closing an untitled tab: Save goes through the dialog, and '
      'the tab closes once saved', (tester) async {
    final path = '${dir.path}/c.txt';
    final dialogs = FakeDialogs([
      [path],
    ]);
    await show(tester, dialogs);
    ws.insert('hola');
    await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
    await tester.tap(find.byKey(const Key('tab-close-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save-changes-save')));
    await tester.pumpAndSettle();
    expect(File(path).readAsStringSync(), 'hola');
    expect(ws.tabCount, 1);
  }, variant: desktop);

  test('the channel: no runner answering means no dialog', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('aued/dialogs');
    const native = NativeFileDialogs();
    expect(
      await native.open(folder: '', title: 'Open', allFiles: 'All files'),
      isNull,
    );
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => ['/x/a.txt', '/x/b.txt'],
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(
      await native.save(
        folder: '',
        name: 'a.txt',
        title: 'Save as',
        allFiles: 'All files',
      ),
      ['/x/a.txt'],
      reason: 'one path at most',
    );
  });
}
