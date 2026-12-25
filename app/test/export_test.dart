// File ▸ Export as HTML…: the text and its images in one page, saved where
// picked; an encrypted file asks first, as the page isn't encrypted.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/file_dialogs.dart';
import 'package:aued/src/paths.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show EditableText, Key;

import 'aued_ffi_test.dart' show loadLib;
import 'file_dialogs_test.dart' show FakeDialogs;
import 'menu_helper.dart';
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory.systemTemp.createTempSync('aued_export_');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

  Future<Uint8List> png() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      const ui.Rect.fromLTWH(0, 0, 4, 4),
      ui.Paint()..color = const ui.Color(0xff3366cc),
    );
    final image = await recorder.endRecording().toImage(4, 4);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  /// Waits, outside the test's clock, until `done`.
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(done(), isTrue, reason: 'in time');
  }

  Future<void> show(WidgetTester tester, FileDialogs? dialogs) async {
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory({}),
        fileDialogs: dialogs,
      ),
    );
    await tester.pump();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  test('the export is named after the file', () {
    expect(htmlName('notes.txt'), 'notes.html');
    expect(htmlName('/home/ana/notes.txt.age'), 'notes.html');
    expect(htmlName('secret.AGE'), 'secret.html');
    expect(htmlName('README'), 'README.html');
  });

  testWidgets('a file exports with its text and images in one page', (
    tester,
  ) async {
    final image = await tester.runAsync(png);
    Directory('${dir.path}/notes.images').createSync();
    File('${dir.path}/notes.images/a.png').writeAsBytesSync(image!);
    File('${dir.path}/notes.txt')
        .writeAsStringSync('uno <b>\n![](notes.images/a.png)\ndos');
    ws.open('${dir.path}/notes.txt');
    final out = '${dir.path}/out.html';
    final dialogs = FakeDialogs([
      [out],
    ]);
    await show(tester, dialogs);
    await pickMenu(tester, 'menu-group-file', 'menu-export-html');
    await waitFor(tester, () => status().startsWith('Exported to out.html'));
    final call = dialogs.calls.single;
    expect(call['method'], 'save');
    expect(call['name'], 'notes.html');
    expect(call['folder'], dir.path);
    final html = File(out).readAsStringSync();
    expect(html, contains('<title>notes.txt</title>'));
    expect(html, contains('<pre>uno &lt;b&gt;\n</pre>'));
    expect(
      html,
      contains('src="data:image/png;base64,${base64.encode(image)}"'),
    );
    expect(html, contains('<pre>dos\n</pre>'));
    expect(ws.isDirty, isFalse, reason: 'the file itself is untouched');
  }, variant: desktop);

  testWidgets('cancelling writes nothing', (tester) async {
    ws.insert('uno');
    final dialogs = FakeDialogs([const []]);
    await show(tester, dialogs);
    await pickMenu(tester, 'menu-group-file', 'menu-export-html');
    await tester.pump();
    expect(dialogs.calls.single['name'], 'untitled.html');
    expect(status(), 'Not exported');
    expect(dir.listSync(), isEmpty);
  }, variant: desktop);

  testWidgets('an encrypted file asks first, and exports decrypted', (
    tester,
  ) async {
    final image = await tester.runAsync(png);
    ws.useKey('${dir.path}/settings');
    ws.saveAsWithKey('${dir.path}/secret.txt.age');
    ws.addImage(image!, 'shot.png');
    final out = '${dir.path}/secret.html';
    final dialogs = FakeDialogs([
      [out],
    ]);
    await show(tester, dialogs);

    await pickMenu(tester, 'menu-group-file', 'menu-export-html');
    await tester.pumpAndSettle();
    expect(find.textContaining('The export is not encrypted'), findsOneWidget);
    await tester.tap(find.byKey(const Key('no')));
    await tester.pumpAndSettle();
    expect(status(), 'Not exported');
    expect(dialogs.calls, isEmpty, reason: 'nothing picked');

    await pickMenu(tester, 'menu-group-file', 'menu-export-html');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('yes')));
    await tester.pump();
    await waitFor(tester, () => status().startsWith('Exported to'));
    expect(dialogs.calls.single['name'], 'secret.html');
    final html = File(out).readAsStringSync();
    expect(html, contains('base64,${base64.encode(image)}'));
    expect(html, isNot(contains('shot.png.age')));
  }, variant: desktop);

  testWidgets('without system dialogs, the browser offers the name and asks '
      'before replacing a file', (tester) async {
    File('${dir.path}/notes.txt').writeAsStringSync('uno');
    ws.open('${dir.path}/notes.txt');
    await show(tester, null);
    final s = tester.state<EditorViewState>(find.byType(EditorView));
    Future<void> browseTo(String path) async {
      await tester.enterText(find.byKey(const Key('browser-field')), path);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    await pickMenu(tester, 'menu-group-file', 'menu-export-html');
    await tester.pump();
    expect(s.browser, isNotNull);
    final field = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('browser-field')),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.controller.text, 'notes.html');
    final out = '${dir.path}/notes.html';
    await browseTo(out);
    expect(s.browser, isNull);
    await waitFor(tester, () => status().startsWith('Exported to notes.html'));
    expect(File(out).readAsStringSync(), contains('<pre>uno\n</pre>'));

    // Again: there's a file now, so it asks; No keeps it.
    File(out).writeAsStringSync('kept');
    await pickMenu(tester, 'menu-group-file', 'menu-export-html');
    await tester.pump();
    await browseTo(out);
    await tester.tap(find.byKey(const Key('no')));
    await tester.pumpAndSettle();
    expect(status(), 'Not exported');
    expect(File(out).readAsStringSync(), 'kept');
  }, variant: desktop);
}
