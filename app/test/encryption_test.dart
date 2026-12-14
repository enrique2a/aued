// Encrypted (.age) files in the app, with the real library and a key in a
// temporary settings folder, never the user's own.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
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

  Future<void> saveAs(WidgetTester tester, String path) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.enterText(find.byKey(const Key('browser-field')), path);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
  }

  testWidgets('a .age name saves encrypted, makes the key once and says '
      'where; the tab shows a key', (tester) async {
    ws.useKey(settings);
    expect(ws.keyPath, keyPath);
    final s = await show(tester);
    ws.insert('secreto');

    final path = '${dir.path}/nota.age';
    await saveAs(tester, path);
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
    expect(status(), 'Saved as otro.age');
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
