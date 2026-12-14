// Encrypted (.age) files in the app, with the real library and a key in a
// temporary settings folder, never the user's own.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late String settings, keyPath;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_age_')
          .resolveSymbolicLinksSync(),
    );
    settings = '${dir.path}/aued/settings';
    keyPath = '${dir.path}/aued/key.txt';
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester) async {
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  /// Lets a dialog open or close.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> browse(
    WidgetTester tester,
    LogicalKeyboardKey key,
    String path,
  ) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.enterText(find.byKey(const Key('browser-field')), path);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
  }

  Future<void> saveAs(WidgetTester tester, String path) =>
      browse(tester, LogicalKeyboardKey.keyS, path);

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await settle(tester);
  }

  /// Types `password` in the dialog's field (and its second one, if any)
  /// and presses OK.
  Future<void> givePassword(
    WidgetTester tester,
    String password, {
    String? again,
  }) async {
    await tester.enterText(find.byKey(const Key('password-field')), password);
    final second = find.byKey(const Key('password-again-field'));
    if (second.evaluate().isNotEmpty) {
      await tester.enterText(second, again ?? password);
    }
    await tester.pump();
    await tap(tester, 'password-ok');
  }

  bool isPasswordFile(String path) =>
      String.fromCharCodes(File(path).readAsBytesSync().take(40))
          .contains('-> scrypt ');

  testWidgets('a .age name saves encrypted, makes the key once and says '
      'where; the tab shows a key', (tester) async {
    ws.useKey(settings);
    expect(ws.keyPath, keyPath);
    final s = await show(tester);
    ws.insert('secreto');

    final path = '${dir.path}/nota.age';
    await saveAs(tester, path);
    expect(find.byKey(const Key('encrypt-dialog')), findsOneWidget);
    await tap(tester, 'encrypt-with-key');
    expect(s.browser, isNull);
    expect(status(), startsWith('Saved encrypted as nota.age'));
    expect(status(), contains(keyPath));
    expect(File(keyPath).existsSync(), isTrue);
    final bytes = File(path).readAsBytesSync();
    expect(String.fromCharCodes(bytes.take(21)), 'age-encryption.org/v1');
    expect(String.fromCharCodes(bytes), isNot(contains('secreto')));
    expect(ws.tabIsEncrypted(0), isTrue);
    expect(find.byKey(const Key('tab-encrypted-0')), findsOneWidget);

    // Another .age file uses the same key: a plain "Saved as".
    ws.newTab();
    await tester.pump();
    ws.insert('otro');
    await saveAs(tester, '${dir.path}/otro.age');
    await tap(tester, 'encrypt-with-key');
    expect(status(), 'Saved as otro.age');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a .age name can save with a password, typed twice', (
    tester,
  ) async {
    ws.useKey(settings);
    final s = await show(tester);
    ws.insert('secreto');
    final path = '${dir.path}/nota.age';

    // Cancelled: nothing saved, still in the browser.
    await saveAs(tester, path);
    await tap(tester, 'encrypt-cancel');
    expect(status(), 'Not saved');
    expect(s.browser, isNotNull);
    expect(File(path).existsSync(), isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    await tap(tester, 'encrypt-with-password');
    expect(find.text('New password for nota.age'), findsOneWidget);
    expect(find.byKey(const Key('password-warning')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('password-field')), 'pw');
    await tester.enterText(find.byKey(const Key('password-again-field')), 'px');
    await tester.pump();
    expect(find.text("The passwords don't match"), findsOneWidget);
    final ok = find.byKey(const Key('password-ok'));
    expect(tester.widget<FilledButton>(ok).onPressed, isNull);
    await givePassword(tester, 'pw');

    expect(s.browser, isNull);
    expect(status(), 'Saved nota.age encrypted with a password');
    expect(isPasswordFile(path), isTrue);
    expect(File(keyPath).existsSync(), isFalse, reason: 'no key needed');
    expect(ws.tabHasPassword(0), isTrue);
    expect(find.byKey(const Key('tab-encrypted-0')), findsOneWidget);

    // Ctrl+S saves with it again, without asking.
    ws.insert('!');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.byKey(const Key('encrypt-dialog')), findsNothing);
    expect(status(), 'Saved');
    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    other.openWithPassword(path, 'pw');
    expect(other.text, 'secreto!');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('opening a password file asks for it, again when wrong', (
    tester,
  ) async {
    final path = '${dir.path}/nota.age';
    final maker = lib.newWorkspace();
    addTearDown(maker.dispose);
    maker.insert('secreto');
    maker.saveAsWithPassword(path, 'pw');

    final s = await show(tester);
    await browse(tester, LogicalKeyboardKey.keyO, path);
    expect(find.text('Password for nota.age'), findsOneWidget);
    await tap(tester, 'password-cancel');
    expect(status(), 'Not opened');
    expect(s.browser, isNotNull, reason: 'to pick another file');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    await givePassword(tester, 'wrong');
    expect(find.text('Wrong password; try again.'), findsOneWidget);
    await givePassword(tester, 'pw');
    expect(find.byKey(const Key('password-dialog')), findsNothing);
    expect(status(), 'Opened nota.age');
    expect(s.browser, isNull);
    expect(ws.text, 'secreto');
    expect(ws.tabHasPassword(ws.activeTab), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a password file from the command line is asked for at start', (
    tester,
  ) async {
    final path = '${dir.path}/nota.age';
    final maker = lib.newWorkspace();
    addTearDown(maker.dispose);
    maker.insert('secreto');
    maker.saveAsWithPassword(path, 'pw');

    final asked = <String>[];
    expect(openFiles(ws, tr, [path], needPassword: asked), isNull);
    expect(asked, [path]);
    expect(
      openFiles(ws, tr, [path]),
      "Can't open nota.age: it needs its password",
    );

    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, askPasswords: asked),
    );
    await settle(tester);
    expect(find.text('Password for nota.age'), findsOneWidget);
    await givePassword(tester, 'pw');
    expect(ws.text, 'secreto');
    expect(status(), 'Opened nota.age');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('Ctrl+S on a new .age file asks how to encrypt it', (
    tester,
  ) async {
    final path = '${dir.path}/nueva.age';
    ws.openOrNew(path);
    await show(tester);
    ws.insert('hola');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.byKey(const Key('encrypt-dialog')), findsOneWidget);
    // 2 picks the password, as in the console.
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await settle(tester);
    await givePassword(tester, 'pw');
    expect(status(), 'Saved nueva.age encrypted with a password');
    expect(isPasswordFile(path), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  test('an encrypted file opens again with the key, and not without', () {
    ws.useKey(settings);
    ws.insert('secreto');
    final path = '${dir.path}/nota.age';
    expect(ws.saveAs(path), isTrue);

    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    expect(
      () => other.open(path),
      throwsA(
        isA<AuedFileException>().having(
          (e) => e.status,
          'status',
          AuedStatus.noKey,
        ),
      ),
    );
    other.useKey(settings);
    final index = other.open(path);
    expect(other.text, 'secreto');
    expect(other.tabIsEncrypted(index), isTrue);
  });

  test('the reasons are told in the user\'s language', () {
    String open(AuedStatus status, {String? key}) => openErrorMessage(
      tr,
      '/x/nota.age',
      AuedFileException(status, 'system words'),
      keyPath: key,
    );
    expect(
      open(AuedStatus.noKey, key: keyPath),
      "Can't open nota.age: there is no key at $keyPath",
    );
    expect(open(AuedStatus.noKey), contains('no settings folder'));
    expect(open(AuedStatus.wrongKey), contains('another key'));
    expect(open(AuedStatus.damaged), contains('damaged'));
    expect(open(AuedStatus.decryptedNotUtf8), contains('not UTF-8'));
    expect(open(AuedStatus.badKey, key: keyPath), contains('no usable key'));
    expect(open(AuedStatus.needsPassword), endsWith('it needs its password'));
    expect(open(AuedStatus.wrongPassword), endsWith('wrong password'));
    expect(
      openErrorMessage(
        (key, [args = const {}]) => lib.translate('es', key, args),
        '/x/nota.age',
        AuedFileException(AuedStatus.wrongKey, ''),
      ),
      'No se puede abrir nota.age: se cifró con otra clave',
    );
  });
}
