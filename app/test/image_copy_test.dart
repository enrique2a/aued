// Copy image and Save image as…: an image line's image on the system
// clipboard (through the runner's aued/clipboard channel), or in a file
// of its own; decrypted from an encrypted file, which asks before saving.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/clipboard_image.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/file_dialogs.dart';
import 'package:aued/src/paths.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show Key, MenuItemButton, PopupMenuItem;

import 'aued_ffi_test.dart' show loadLib;
import 'file_dialogs_test.dart' show FakeDialogs;
import 'menu_helper.dart';
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late List<MethodCall> copies;
  late bool clipboardTakes;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory.systemTemp.createTempSync('aued_image_copy_');
    copies = [];
    clipboardTakes = true;
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);
  const clipboard = MethodChannel('aued/clipboard');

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

  Future<EditorViewState> show(
    WidgetTester tester, [
    FileDialogs? dialogs,
  ]) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(clipboard, (
      call,
    ) async {
      if (call.method != 'copyImage') return null;
      copies.add(call);
      return clipboardTakes;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        clipboard,
        null,
      ),
    );
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory({}),
        fileDialogs: dialogs,
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  /// notes.txt with `image` on its second line, the cursor on it.
  void notes(Uint8List image) {
    Directory('${dir.path}/notes.images').createSync();
    File('${dir.path}/notes.images/a.png').writeAsBytesSync(image);
    File('${dir.path}/notes.txt')
        .writeAsStringSync('uno\n![](notes.images/a.png)\ndos');
    ws.open('${dir.path}/notes.txt');
    ws.cursor = 5;
  }

  bool editEnabled(WidgetTester tester, String key) =>
      tester.widget<MenuItemButton>(find.byKey(Key(key))).onPressed != null;

  test('an image is copied as its kind, and saved without .age', () {
    expect(imageType('/a/notes.images/shot.png'), 'png');
    expect(imageType('/a/notes.images/shot.PNG.age'), 'png');
    expect(imageType('photo.jpeg'), 'jpg');
    expect(imageType('noext'), '');
    expect(withoutAge('shot.png.age'), 'shot.png');
    expect(withoutAge('shot.png.AGE'), 'shot.png');
    expect(withoutAge('shot.png'), 'shot.png');
    expect(withoutAge('.age'), '.age');
  });

  testWidgets('Edit ▸ Copy image puts the cursor line\'s image on the '
      'clipboard; greyed on other lines', (tester) async {
    final image = await tester.runAsync(png);
    notes(image!);
    await show(tester);

    await pickMenu(tester, 'menu-group-edit', 'context-copy-image');
    await waitFor(tester, () => status() == 'Copied the image');
    final call = copies.single;
    expect((call.arguments as Map)['bytes'], image);
    expect((call.arguments as Map)['type'], 'png');
    expect(ws.isDirty, isFalse);

    ws.cursor = 0;
    await openMenu(tester, 'menu-group-edit');
    expect(editEnabled(tester, 'context-copy-image'), isFalse);
    expect(editEnabled(tester, 'context-save-image'), isFalse);
    await closeMenus(tester);
    ws.cursor = 5;
    await tester.pump();
    await openMenu(tester, 'menu-group-edit');
    expect(editEnabled(tester, 'context-copy-image'), isTrue);
    expect(editEnabled(tester, 'context-save-image'), isTrue);
    await closeMenus(tester);
  }, variant: desktop);

  testWidgets('a clipboard that doesn\'t take it says so', (tester) async {
    final image = await tester.runAsync(png);
    notes(image!);
    clipboardTakes = false;
    await show(tester);
    await pickMenu(tester, 'menu-group-edit', 'context-copy-image');
    await waitFor(tester, () => status().contains('didn\'t take'));
    expect(status(), 'The clipboard didn\'t take the image');
  }, variant: desktop);

  testWidgets('the right-click menu copies the clicked line\'s image', (
    tester,
  ) async {
    final image = await tester.runAsync(png);
    // The image line first, the cursor elsewhere.
    Directory('${dir.path}/notes.images').createSync();
    File('${dir.path}/notes.images/a.png').writeAsBytesSync(image!);
    File('${dir.path}/notes.txt')
        .writeAsStringSync('![](notes.images/a.png)\nuno\ndos');
    ws.open('${dir.path}/notes.txt');
    ws.cursor = ws.lengthChars;
    final s = await show(tester);
    Future<bool> rightClick(double y, String key) async {
      final g = await tester.startGesture(
        Offset(s.textLeft + 2, TabStrip.height + y),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      return tester
          .widget<PopupMenuItem<void Function()>>(find.byKey(Key(key)))
          .enabled;
    }

    expect(await rightClick(10, 'context-copy-image'), isTrue);
    expect(
      tester
          .widget<PopupMenuItem<void Function()>>(
            find.byKey(const Key('context-save-image')),
          )
          .enabled,
      isTrue,
    );
    await tester.tap(find.byKey(const Key('context-copy-image')));
    await tester.pumpAndSettle();
    await waitFor(tester, () => status() == 'Copied the image');
    expect((copies.single.arguments as Map)['bytes'], image);
    // Without the desktop's menu bar, as the other right-click tests.
  });

  testWidgets('Save image as… writes it where picked, named as it is', (
    tester,
  ) async {
    final image = await tester.runAsync(png);
    notes(image!);
    final out = '${dir.path}/copy.png';
    final dialogs = FakeDialogs([
      [out],
      const [],
    ]);
    await show(tester, dialogs);
    await pickMenu(tester, 'menu-group-edit', 'context-save-image');
    await waitFor(tester, () => status().startsWith('Saved the image'));
    expect(status(), 'Saved the image to copy.png');
    final call = dialogs.calls.single;
    expect(call['method'], 'save');
    expect(call['name'], 'a.png');
    expect(call['title'], 'Save image as');
    expect(call['folder'], dir.path);
    expect(File(out).readAsBytesSync(), image);

    await pickMenu(tester, 'menu-group-edit', 'context-save-image');
    await tester.pump();
    expect(status(), 'Image not saved');
  }, variant: desktop);

  testWidgets('from an encrypted file: copied decrypted, and saving asks '
      'first', (tester) async {
    final image = await tester.runAsync(png);
    ws.useKey('${dir.path}/settings');
    ws.saveAsWithKey('${dir.path}/secret.txt.age');
    ws.addImage(image!, 'shot.png');
    ws.cursor = 0;
    final out = '${dir.path}/shot.png';
    final dialogs = FakeDialogs([
      [out],
    ]);
    await show(tester, dialogs);

    await pickMenu(tester, 'menu-group-edit', 'context-copy-image');
    await waitFor(tester, () => status() == 'Copied the image');
    expect((copies.single.arguments as Map)['bytes'], image);
    expect((copies.single.arguments as Map)['type'], 'png');

    await pickMenu(tester, 'menu-group-edit', 'context-save-image');
    await tester.pumpAndSettle();
    expect(
      find.textContaining('The saved image is not encrypted'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('no')));
    await tester.pumpAndSettle();
    expect(status(), 'Image not saved');
    expect(dialogs.calls, isEmpty);

    await pickMenu(tester, 'menu-group-edit', 'context-save-image');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('yes')));
    await tester.pump();
    await waitFor(tester, () => status().startsWith('Saved the image'));
    expect(dialogs.calls.single['name'], 'shot.png');
    expect(File(out).readAsBytesSync(), image);
  }, variant: desktop);
}
