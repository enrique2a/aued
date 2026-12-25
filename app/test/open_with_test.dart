// Android: documents and text other apps send to aued (Open with,
// Share). A fake stands in for MainActivity.kt.

import 'dart:convert';
import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'android_test.dart' show FakeStorage;
import 'aued_ffi_test.dart' show loadLib;
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late FakeStorage storage;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_open_with_')
          .resolveSymbolicLinksSync(),
    );
    ws.useKey('${dir.path}/aued/settings');
    storage = FakeStorage(dir.path, dir.path, grant: false, picker: true);
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  const android = TargetPlatformVariant({TargetPlatform.android});

  IncomingDocument sent(
    String address,
    String name,
    List<int> bytes, {
    bool writable = true,
  }) => IncomingDocument((
    address: address,
    name: name,
    bytes: Uint8List.fromList(bytes),
  ), writable: writable);

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr, storage: storage));
    await tester.pumpAndSettle();
  }

  /// Sends `items` while the app runs, as onNewIntent does.
  Future<void> send(WidgetTester tester, List<Incoming> items) async {
    storage.handler!(items);
    await tester.pumpAndSettle();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  testWidgets('a document sent at start opens, after what was there', (
    tester,
  ) async {
    ws.insert('ya estaba');
    storage.pending = [sent('content://d/1', 'uno.txt', utf8.encode('uno'))];
    await show(tester);
    expect(ws.tabCount, 2);
    expect(ws.tabDisplayName(ws.activeTab), 'uno.txt');
    expect(ws.text, 'uno');
    expect(status(), 'Opened uno.txt');
    expect(ws.tabReadOnly(ws.activeTab), isFalse, reason: 'writable');
    expect(storage.pending, isEmpty);
  }, variant: android);

  testWidgets('sent while running: several at once; one already open '
      'switches to its tab', (tester) async {
    await show(tester);
    await send(tester, [
      sent('content://d/1', 'uno.txt', utf8.encode('uno')),
      sent('content://d/2', 'dos.txt', utf8.encode('dos')),
    ]);
    expect(ws.tabCount, 2);
    expect(ws.text, 'dos');
    await send(tester, [sent('content://d/1', 'uno.txt', utf8.encode('x'))]);
    expect(ws.tabCount, 2);
    expect(ws.text, 'uno');
  }, variant: android);

  testWidgets('read-only when the sender allows no changes: locked, and '
      'Ctrl+S makes a copy with Save as', (tester) async {
    await show(tester);
    await send(tester, [
      sent(
        'content://mail/1',
        'adjunto.txt',
        utf8.encode('hola'),
        writable: false,
      ),
    ]);
    expect(ws.tabReadOnly(ws.activeTab), isTrue);
    expect(status(), startsWith('Opened adjunto.txt read-only'));

    // Unlocked and changed, Ctrl+S still doesn't write it back.
    ws.setTabReadOnly(ws.activeTab, false);
    ws.insert('¡');
    storage.toCreate = (address: 'content://d/copia', name: 'adjunto.txt');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(storage.offered, ['adjunto.txt'], reason: 'the picker, for a copy');
    expect(storage.written.keys, ['content://d/copia']);
    expect(utf8.decode(storage.written['content://d/copia']!), '¡hola');
    expect(ws.isDirty, isFalse);

    // The copy is its own: Ctrl+S writes it in place.
    ws.insert('!');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(storage.offered, hasLength(1));
    expect(utf8.decode(storage.written['content://d/copia']!), '¡!hola');
  }, variant: android);

  testWidgets('shared text opens in a new tab, unsaved', (tester) async {
    ws.insert('mío');
    await show(tester);
    await send(tester, [const IncomingText('un párrafo')]);
    expect(ws.tabCount, 2);
    expect(ws.text, 'un párrafo');
    expect(ws.isDirty, isTrue);
    expect(ws.tabPath(ws.activeTab), isNull);
    expect(status(), 'Received text');
  }, variant: android);

  testWidgets('a password document asks it; a binary one or a failed read '
      'says so', (tester) async {
    await show(tester);
    // A document made with a password, the way the picker saves one.
    final maker = lib.newWorkspace();
    addTearDown(maker.dispose);
    maker.insert('secreto');
    final made = maker.prepareSave(
      address: 'content://d/s',
      name: 's.age',
      how: DocumentSave.password,
      password: 'x7#Kq9!mPz2w',
    );
    await send(tester, [sent('content://d/s', 's.age', made.bytes)]);
    expect(find.byKey(const Key('password-dialog')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('password-field')),
      'x7#Kq9!mPz2w',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('password-ok')));
    await tester.pumpAndSettle();
    expect(status(), 'Opened s.age');
    expect(ws.text, 'secreto');

    await send(tester, [
      sent('content://d/b', 'foto.jpg', [0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]),
    ]);
    expect(status(), contains('foto.jpg'));
    expect(ws.tabDisplayName(ws.activeTab), 's.age', reason: 'not opened');

    await send(tester, [const IncomingError('gone')]);
    expect(status(), "Couldn't read the document: gone");
  }, variant: android);
}
