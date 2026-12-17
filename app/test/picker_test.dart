// Android: documents opened and saved through the system's picker,
// which needs no permission. A fake stands in for MainActivity.kt.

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
          .createTempSync('aued_picker_')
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

  const strong = 'x7#Kq9!mPz2w';
  const android = TargetPlatformVariant({TargetPlatform.android});

  PickedDocument doc(String address, String name, String text) => (
    address: address,
    name: name,
    bytes: Uint8List.fromList(utf8.encode(text)),
  );

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr, storage: storage));
    await tester.pumpAndSettle();
  }

  Future<void> ctrl(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool shift = false,
  }) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  String written(String address) => utf8.decode(storage.written[address]!);

  Future<void> givePassword(WidgetTester tester, String password) async {
    await tester.enterText(find.byKey(const Key('password-field')), password);
    final again = find.byKey(const Key('password-again-field'));
    if (again.evaluate().isNotEmpty) await tester.enterText(again, password);
    await tester.pump();
    await tester.tap(find.byKey(const Key('password-ok')));
    await tester.pumpAndSettle();
  }

  testWidgets('Ctrl+O opens the picked documents; Ctrl+S writes them back', (
    tester,
  ) async {
    await show(tester);
    storage.toOpen = [
      doc('content://d/1', 'uno.txt', 'uno'),
      doc('content://d/2', 'dos.txt', 'dos'),
    ];
    await ctrl(tester, LogicalKeyboardKey.keyO);
    expect(ws.tabCount, 2, reason: 'the empty tab gave way to the first');
    expect(ws.tabDisplayName(0), 'uno.txt');
    expect(ws.text, 'dos');
    expect(
      find.text('dos.txt'),
      findsWidgets,
      reason: 'the tab shows its name',
    );
    expect(status(), 'Opened dos.txt');

    ws.insert('más ');
    await ctrl(tester, LogicalKeyboardKey.keyS);
    expect(written('content://d/2'), 'más dos');
    expect(ws.isDirty, isFalse);
    expect(status(), 'Saved');
    expect(storage.offered, isEmpty, reason: 'no picker for its own');

    // Picked again: its tab, not a second one.
    storage.toOpen = [doc('content://d/1', 'uno.txt', 'changed')];
    await ctrl(tester, LogicalKeyboardKey.keyO);
    expect(ws.tabCount, 2);
    expect(ws.text, 'uno');

    // Cancelled: nothing.
    storage.toOpen = [];
    await ctrl(tester, LogicalKeyboardKey.keyO);
    expect(ws.tabCount, 2);
  }, variant: android);

  testWidgets('Save as makes a document; cancelled, nothing; a failed write '
      'leaves the tab unsaved and takes the empty document away', (
    tester,
  ) async {
    await show(tester);
    ws.insert('nota');
    storage.toCreate = null;
    await ctrl(tester, LogicalKeyboardKey.keyS);
    expect(storage.offered, ['untitled.txt']);
    expect(status(), 'Not saved');
    expect(ws.isDirty, isTrue);

    storage.toCreate = (address: 'content://d/9', name: 'nota.txt');
    storage.failWrite = 'disk full';
    await ctrl(tester, LogicalKeyboardKey.keyS);
    expect(status(), 'Save failed: disk full');
    expect(ws.isDirty, isTrue);
    expect(ws.tabIsDocument(ws.activeTab), isFalse);
    expect(storage.deleted, ['content://d/9']);

    storage.failWrite = null;
    await ctrl(tester, LogicalKeyboardKey.keyS, shift: true);
    expect(written('content://d/9'), 'nota');
    expect(ws.isDirty, isFalse);
    expect(ws.tabDisplayName(ws.activeTab), 'nota.txt');
    expect(status(), 'Saved as nota.txt');
  }, variant: android);

  testWidgets('Save encrypted asks how first, then makes an .age document '
      'that opens again with its password', (tester) async {
    await show(tester);
    ws.insert('secreto');
    storage.toCreate = (address: 'content://d/s', name: 'nota.age');
    // The menu's Save encrypted… (File menu behind ⋮).
    final s = find.byKey(const Key('menu'));
    await tester.tap(s);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-group-file')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('menu-save-encrypted')));
    await tester.tap(find.byKey(const Key('menu-save-encrypted')));
    await tester.pumpAndSettle();
    expect(storage.offered, isEmpty, reason: 'asked before the picker');
    await tester.tap(find.byKey(const Key('encrypt-with-password')));
    await tester.pumpAndSettle();
    await givePassword(tester, strong);
    expect(storage.offered, ['untitled.txt.age']);
    final bytes = storage.written['content://d/s']!;
    expect(utf8.decode(bytes.sublist(0, 6)), 'age-en');
    expect(status(), 'Saved nota.age encrypted with a password');

    // Opened elsewhere: asks, again after a wrong one.
    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    ws.newTab();
    await tester.pumpAndSettle();
    storage.toOpen = [
      (address: 'content://d/t', name: 'nota.age', bytes: bytes),
    ];
    await ctrl(tester, LogicalKeyboardKey.keyO);
    expect(find.byKey(const Key('password-dialog')), findsOneWidget);
    await givePassword(tester, 'mal');
    expect(find.byKey(const Key('password-dialog')), findsOneWidget);
    await givePassword(tester, strong);
    expect(ws.text, 'secreto');
    expect(status(), 'Opened nota.age');
  }, variant: android);

  testWidgets('a document copies its name as its path; no folder', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await show(tester);
    storage.toOpen = [doc('content://d/1', 'uno.txt', 'uno')];
    await ctrl(tester, LogicalKeyboardKey.keyO);
    await tester.tap(find.byKey(const Key('menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-group-file')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('menu-path')));
    await tester.tap(find.byKey(const Key('menu-path')));
    await tester.pumpAndSettle();
    final folder = tester.widget<MenuItemButton>(
      find.byKey(const Key('path-copy-folder')),
    );
    expect(folder.onPressed, isNull);
    await tester.tap(find.byKey(const Key('path-copy-full')));
    await tester.pumpAndSettle();
    expect(clipboard, 'uno.txt');
  }, variant: android);
}
