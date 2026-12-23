// Backing up and restoring the encryption key in the app, with the real
// library and keys in temporary folders, never the user's own.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/file_dialogs.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'file_dialogs_test.dart' show FakeDialogs;
import 'menu_helper.dart';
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
          .createTempSync('aued_key_')
          .resolveSymbolicLinksSync(),
    );
    settings = '${dir.path}/aued/settings';
    keyPath = '${dir.path}/aued/key.txt';
    ws.useKey(settings);
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  const strong = 'x7#Kq9!mPz2w';
  const desktop = TargetPlatformVariant({TargetPlatform.linux});

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(
    WidgetTester tester, {
    FileDialogs? dialogs,
  }) async {
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, fileDialogs: dialogs),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await settle(tester);
  }

  /// Types `password` (twice for a new one) and presses OK.
  Future<void> givePassword(WidgetTester tester, String password) async {
    await tester.enterText(find.byKey(const Key('password-field')), password);
    final again = find.byKey(const Key('password-again-field'));
    if (again.evaluate().isNotEmpty) await tester.enterText(again, password);
    await tester.pump();
    await tap(tester, 'password-ok');
  }

  Future<void> keyMenu(WidgetTester tester, String item) =>
      pickMenu(tester, 'menu-group-file', item, ['menu-key']);

  /// Types `path` in the browser's field and presses Enter.
  Future<void> browseTo(WidgetTester tester, String path) async {
    await tester.enterText(find.byKey(const Key('browser-field')), path);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
  }

  bool isPasswordFile(String path) =>
      String.fromCharCodes(File(path).readAsBytesSync().take(80))
          .contains('-> scrypt ');

  /// A key made elsewhere (another "computer") and its backup, with
  /// `password`; returns the backup's path and the key file's.
  (String, String) keyElsewhere(String password) {
    final other = lib.newWorkspace();
    try {
      other.useKey('${dir.path}/other/settings');
      other.insert('secreto');
      other.saveAsWithKey('${dir.path}/other/a.age');
      final backup = '${dir.path}/backup.age';
      other.backUpKey(backup, password);
      return (backup, '${dir.path}/other/key.txt');
    } finally {
      other.dispose();
    }
  }

  testWidgets('a new key: a dialog says where and offers a backup, made '
      'through the system dialog with .age and a password', (tester) async {
    final dialogs = FakeDialogs([
      ['${dir.path}/nota'],
      ['${dir.path}/respaldo'],
    ]);
    await show(tester, dialogs: dialogs);
    ws.insert('secreto');
    await pickMenu(tester, 'menu-group-file', 'menu-save-encrypted');
    await tap(tester, 'encrypt-with-key');

    expect(find.byKey(const Key('key-created-dialog')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('key-created-dialog')),
        matching: find.textContaining(keyPath),
      ),
      findsOneWidget,
    );
    await tap(tester, 'key-created-back-up');
    expect(dialogs.calls.last['name'], 'aued-key-backup.age');
    expect(dialogs.calls.last['title'], 'Back up the key');
    await givePassword(tester, strong);
    final backup = '${dir.path}/respaldo.age';
    expect(isPasswordFile(backup), isTrue);
    expect(status(), startsWith('Key backed up to respaldo.age.'));

    // The key exists now: no dialog on the next save with it.
    ws.newTab();
    await tester.pump();
    ws.insert('otro');
    dialogs.answers.add(['${dir.path}/otro']);
    await pickMenu(tester, 'menu-group-file', 'menu-save-encrypted');
    await tap(tester, 'encrypt-with-key');
    expect(find.byKey(const Key('key-created-dialog')), findsNothing);
    expect(status(), 'Saved as otro.age');
  }, variant: desktop);

  testWidgets('Later closes the dialog; Back up key… goes through the '
      'browser; with no key it says so', (tester) async {
    await show(tester);
    await keyMenu(tester, 'menu-key-back-up');
    expect(status(), startsWith("There's no key yet"));

    await keyMenu(tester, 'menu-key-where');
    expect(find.byKey(const Key('key-where-dialog')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('key-where-dialog')),
        matching: find.textContaining("There's no key yet"),
      ),
      findsOneWidget,
    );
    expect(find.text(keyPath), findsOneWidget);
    await tap(tester, 'key-where-close');

    ws.insert('secreto');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await browseTo(tester, '${dir.path}/nota.age');
    await tap(tester, 'encrypt-with-key');
    await tap(tester, 'key-created-later');
    expect(find.byKey(const Key('key-created-dialog')), findsNothing);
    expect(status(), contains(keyPath), reason: 'still said where');

    final s = tester.state<EditorViewState>(find.byType(EditorView));
    await keyMenu(tester, 'menu-key-back-up');
    expect(s.browser, isNotNull);
    final field = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('browser-field')),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.controller.text, 'aued-key-backup.age');
    await browseTo(tester, '${dir.path}/copia');
    await givePassword(tester, strong);
    expect(s.browser, isNull);
    expect(isPasswordFile('${dir.path}/copia.age'), isTrue);

    // Again over it: asked first; No leaves it.
    final before = File('${dir.path}/copia.age').readAsBytesSync();
    await keyMenu(tester, 'menu-key-back-up');
    await browseTo(tester, '${dir.path}/copia.age');
    expect(find.byKey(const Key('question')), findsOneWidget);
    await tap(tester, 'no');
    expect(status(), 'Not saved');
    expect(File('${dir.path}/copia.age').readAsBytesSync(), before);
  }, variant: desktop);

  testWidgets('Restore key… on a new computer: asks the password, again '
      'when wrong, and its files open again', (tester) async {
    final (backup, _) = keyElsewhere(strong);
    final dialogs = FakeDialogs([
      [backup],
    ]);
    await show(tester, dialogs: dialogs);
    expect(ws.hasKey, isFalse);
    await keyMenu(tester, 'menu-key-restore');
    expect(dialogs.calls.single['title'], 'Restore a key');
    expect(find.byKey(const Key('password-dialog')), findsOneWidget);
    await givePassword(tester, 'nope');
    expect(find.text('Wrong password; try again.'), findsOneWidget);
    await givePassword(tester, strong);
    expect(find.byKey(const Key('password-dialog')), findsNothing);
    expect(status(), 'Key restored: the files encrypted with it open again.');
    expect(ws.hasKey, isTrue);
    ws.open('${dir.path}/other/a.age');
    expect(ws.text, 'secreto');

    // The same key again: nothing to do.
    dialogs.answers.add([backup]);
    await keyMenu(tester, 'menu-key-restore');
    await givePassword(tester, strong);
    expect(status(), 'That is already your key.');
  }, variant: desktop);

  testWidgets('a different key asks before it replaces the current one, '
      'which is kept; not a key is refused', (tester) async {
    final (_, otherKey) = keyElsewhere(strong);
    ws.insert('mío');
    ws.saveAsWithKey('${dir.path}/mio.age');
    final note = '${dir.path}/nota.txt';
    File(note).writeAsStringSync('hola');
    final dialogs = FakeDialogs([
      [otherKey],
      [otherKey],
      [note],
    ]);
    await show(tester, dialogs: dialogs);

    await keyMenu(tester, 'menu-key-restore');
    expect(find.byKey(const Key('question')), findsOneWidget);
    await tap(tester, 'no');
    expect(status(), 'Key not restored.');
    expect(File('${dir.path}/aued/key-old.txt').existsSync(), isFalse);

    await keyMenu(tester, 'menu-key-restore');
    await tap(tester, 'yes');
    expect(status(), 'Key restored. The previous one was kept as key-old.txt.');
    expect(File('${dir.path}/aued/key-old.txt').existsSync(), isTrue);

    await keyMenu(tester, 'menu-key-restore');
    expect(status(), 'nota.txt is not a key or a key backup.');
  }, variant: desktop);

  testWidgets('Restore key… through the browser', (tester) async {
    final (backup, _) = keyElsewhere(strong);
    final s = await show(tester);
    await keyMenu(tester, 'menu-key-restore');
    expect(s.browser, isNotNull);
    await browseTo(tester, backup);
    expect(s.browser, isNull);
    await givePassword(tester, 'not it');
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('password-field')))
          .controller!
          .text,
      'not it',
      reason: 'kept after a wrong one',
    );
    await givePassword(tester, strong);
    expect(ws.hasKey, isTrue);
    expect(status(), startsWith('Key restored'));
  }, variant: desktop);
}
