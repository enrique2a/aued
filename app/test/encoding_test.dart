// Files in Windows-1252 or UTF-16 open, show their encoding in the status
// bar and are saved back in it; a character it can't hold asks first to
// save as UTF-8, and File ▸ Save as UTF-8 changes it on purpose.

import 'dart:convert';
import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Key;

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory.systemTemp.createTempSync('aued_encoding_');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

  /// Lines as in a MobaXterm session log, in Windows-1252: its box's `¦`
  /// is 0xA6, its bullets `•` 0x95.
  final banner = [
    ...latin1.encode('     '),
    0xa6,
    ...latin1.encode(' '),
    0x95,
    ...latin1.encode(' MobaXterm Personal Edition v25.3 '),
    0x95,
    ...latin1.encode(' '),
    0xa6,
    ...latin1.encode('\r\n'),
  ];

  late String path;

  Future<void> show(WidgetTester tester) async {
    path = '${dir.path}/log.txt';
    File(path).writeAsBytesSync(banner);
    ws.open(path);
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory({}),
      ),
    );
    await tester.pump();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  Future<void> save(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('a Windows-1252 file opens, says so and saves back in it', (
    tester,
  ) async {
    await show(tester);
    expect(ws.tabEncoding(ws.activeTab), TextEncoding.windows1252);
    expect(ws.text, '     ¦ • MobaXterm Personal Edition v25.3 • ¦\r\n');
    expect(status(), '[Windows-1252] log.txt');
    ws.cursor = ws.lengthChars;
    ws.insert('año €');
    await tester.pump();
    await save(tester);
    expect(status(), 'Saved');
    expect(File(path).readAsBytesSync(), [
      ...banner,
      ...latin1.encode('año '),
      0x80,
    ], reason: 'still Windows-1252');
  }, variant: desktop);

  testWidgets('a character it can\'t hold asks to save as UTF-8 first', (
    tester,
  ) async {
    await show(tester);
    ws.cursor = ws.lengthChars;
    ws.insert('中');
    await tester.pump();
    await save(tester);
    expect(
      find.textContaining('which can\'t hold “中”. Save it as UTF-8 instead?'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('no')));
    await tester.pumpAndSettle();
    expect(status(), 'Not saved');
    expect(File(path).readAsBytesSync(), banner, reason: 'untouched');
    expect(ws.isDirty, isTrue);

    await save(tester);
    await tester.tap(find.byKey(const Key('yes')));
    await tester.pumpAndSettle();
    expect(status(), 'Saved');
    expect(
      File(path).readAsStringSync(),
      '     ¦ • MobaXterm Personal Edition v25.3 • ¦\r\n中',
    );
    expect(ws.tabEncoding(ws.activeTab), TextEncoding.utf8);
    expect(ws.isDirty, isFalse);
  }, variant: desktop);

  testWidgets('File ▸ Save as UTF-8 changes it on purpose', (tester) async {
    await show(tester);
    await pickMenu(tester, 'menu-group-file', 'menu-save-utf8');
    await tester.pumpAndSettle();
    expect(status(), 'log.txt is saved as UTF-8 now');
    expect(
      File(path).readAsStringSync(),
      '     ¦ • MobaXterm Personal Edition v25.3 • ¦\r\n',
    );
    expect(ws.isDirty, isFalse);
  }, variant: desktop);
}
