// Images in a text file: a line of its own `![](notes.images/a.png)`
// shows the image below its text, fitted to the view; ↓ and ↑ pass it in
// one step; a line that isn't one, or an image that can't be read,
// shows as text. An encrypted file's images are encrypted the same way,
// and shown decrypted in memory only.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/file_dialogs.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Key;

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
    dir = Directory.systemTemp.createTempSync('aued_images_');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

  /// A `width`×`height` PNG, as a screenshot would be.
  Future<Uint8List> png(int width, int height) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = const ui.Color(0xff3366cc),
    );
    final image = await recorder.endRecording().toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  /// Lets files be read and images decoded, which happen outside the
  /// test's clock.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
  }

  /// Opens `text` as notes.txt in `dir` (null: an untitled tab), and
  /// waits for its images.
  Future<EditorViewState> show(
    WidgetTester tester,
    String? text, {
    FileDialogs? dialogs,
  }) async {
    if (text != null) {
      final path = '${dir.path}/notes.txt';
      File(path).writeAsStringSync(text);
      ws.open(path);
      ws.cursor = 0;
    }
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory({}),
        fileDialogs: dialogs,
      ),
    );
    await tester.pump();
    await wait(tester);
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  /// Waits, outside the test's clock, until `done` (decrypting with a
  /// password takes about a second).
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(done(), isTrue, reason: 'in time');
  }

  /// Whether `bytes` are an age file, not the plain image.
  bool isAge(List<int> bytes) =>
      String.fromCharCodes(bytes.take(21)) == 'age-encryption.org/v1';

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  testWidgets('an image line shows its image below its text', (tester) async {
    final bytes = await tester.runAsync(() => png(200, 100));
    Directory('${dir.path}/notes.images').createSync();
    File('${dir.path}/notes.images/a.png').writeAsBytesSync(bytes!);
    final s = await show(tester, 'uno\n![](notes.images/a.png)\ndos');
    final row = s.lineHeight(0);
    expect(
      s.lineHeight(1),
      closeTo(row + 100 / tester.view.devicePixelRatio, 2),
      reason: 'its own size on this screen, as it fits',
    );
    expect(s.lineHeight(2), row);
  }, variant: desktop);

  testWidgets('a large image fits the view and a tall one is cut down', (
    tester,
  ) async {
    final wide = await tester.runAsync(() => png(4000, 1000));
    final tall = await tester.runAsync(() => png(100, 3000));
    Directory('${dir.path}/notes.images').createSync();
    File('${dir.path}/notes.images/wide.png').writeAsBytesSync(wide!);
    File('${dir.path}/notes.images/tall.png').writeAsBytesSync(tall!);
    final s = await show(
      tester,
      'uno\n![](notes.images/wide.png)\n![](notes.images/tall.png)',
    );
    final row = s.lineHeight(0);
    final view = tester.getSize(find.byType(EditorView)).width;
    final wideImage = s.lineHeight(1) - row;
    expect(wideImage, lessThan(view / 4 + 2), reason: 'fitted to the width');
    expect(wideImage, greaterThan(view / 8));
    expect(s.lineHeight(2), closeTo(row + 600, 2), reason: 'at most 600 high');
  }, variant: desktop);

  testWidgets('↓ and ↑ pass an image in one step', (tester) async {
    final bytes = await tester.runAsync(() => png(100, 400));
    Directory('${dir.path}/notes.images').createSync();
    File('${dir.path}/notes.images/a.png').writeAsBytesSync(bytes!);
    await show(tester, 'uno\n![](notes.images/a.png)\ndos');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(ws.cursorLineCol.$1, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(ws.cursorLineCol.$1, 2, reason: 'past the image');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(ws.cursorLineCol.$1, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(ws.cursorLineCol.$1, 0);
  }, variant: desktop);

  testWidgets('a missing image, a web one or other text show as text', (
    tester,
  ) async {
    File('${dir.path}/broken.png').writeAsStringSync('not an image');
    final s = await show(
      tester,
      'uno\n![](missing.png)\n![](https://example.com/a.png)\n'
      'see ![](broken.png)\n![](broken.png)',
    );
    final row = s.lineHeight(0);
    for (var line = 1; line <= 4; line++) {
      expect(s.lineHeight(line), row, reason: 'line $line');
    }
  }, variant: desktop);

  testWidgets('Edit ▸ Insert image… copies the image beside the file and '
      'shows it at the cursor', (tester) async {
    final bytes = await tester.runAsync(() => png(120, 90));
    final picked = '${dir.path}/Captura 1.png';
    File(picked).writeAsBytesSync(bytes!);
    final dialogs = FakeDialogs([
      [picked],
    ]);
    final s = await show(tester, 'uno', dialogs: dialogs);
    ws.cursor = 3;
    await pickMenu(tester, 'menu-group-edit', 'menu-insert-image');
    await wait(tester);
    expect(dialogs.calls.single['method'], 'open');
    expect(ws.text, 'uno\n![](notes.images/Captura-1.png)\n');
    expect(
      File('${dir.path}/notes.images/Captura-1.png').readAsBytesSync(),
      bytes,
    );
    expect(status(), 'Image added');
    // It is read on the frame that first lays its line out.
    await wait(tester);
    expect(s.lineHeight(1), greaterThan(s.lineHeight(0) + 20));
    // One step to undo; the copy stays, for redo.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(ws.text, 'uno');
  }, variant: desktop);

  testWidgets('a file that is not an image is not added', (tester) async {
    final picked = '${dir.path}/notes.pdf';
    File(picked).writeAsStringSync('%PDF');
    await show(
      tester,
      'uno',
      dialogs: FakeDialogs([
        [picked],
      ]),
    );
    await pickMenu(tester, 'menu-group-edit', 'menu-insert-image');
    await wait(tester);
    expect(status(), 'notes.pdf is not a PNG, JPEG, GIF, WebP or BMP image.');
    expect(ws.text, 'uno');
  }, variant: desktop);

  testWidgets('an untitled tab, or one to be encrypted, is saved first', (
    tester,
  ) async {
    final dialogs = FakeDialogs([const []]);
    await show(tester, null, dialogs: dialogs);
    await pickMenu(tester, 'menu-group-edit', 'menu-insert-image');
    await wait(tester);
    expect(dialogs.calls.single['method'], 'save', reason: 'Save as');

    ws.openOrNew('${dir.path}/secret.age');
    await tester.pump();
    await pickMenu(tester, 'menu-group-edit', 'menu-insert-image');
    await tester.pump();
    expect(
      find.text(lib.translate('en', 'encrypt-how')),
      findsOneWidget,
      reason: 'Save, which asks how to encrypt it',
    );
    expect(Directory('${dir.path}/secret.images').existsSync(), isFalse);
    expect(dialogs.calls, hasLength(1), reason: 'nothing picked');
  }, variant: desktop);

  testWidgets('an image in a file encrypted to the key is encrypted too, '
      'and shown', (tester) async {
    final bytes = await tester.runAsync(() => png(80, 60));
    ws.useKey('${dir.path}/settings');
    ws.saveAsWithKey('${dir.path}/notes.txt.age');
    final picked = '${dir.path}/shot.png';
    File(picked).writeAsBytesSync(bytes!);
    final s = await show(
      tester,
      null,
      dialogs: FakeDialogs([
        [picked],
      ]),
    );
    await pickMenu(tester, 'menu-group-edit', 'menu-insert-image');
    await wait(tester);
    expect(ws.text, '![](notes.txt.images/shot.png.age)\n');
    expect(status(), 'Image added');
    final saved = File('${dir.path}/notes.txt.images/shot.png.age');
    expect(isAge(saved.readAsBytesSync()), isTrue);
    expect(File('${dir.path}/notes.txt.images/shot.png').existsSync(), isFalse);
    await waitFor(tester, () => s.lineHeight(0) > s.lineHeight(1) + 20);
  }, variant: desktop);

  testWidgets('a screenshot in a file with a password is encrypted with it, '
      'and shown', (tester) async {
    final bytes = await tester.runAsync(() => png(60, 90));
    ws.saveAsWithPassword('${dir.path}/pw.age', 'caballo verde');
    final s = await show(tester, null);
    tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(SystemChannels.platform, (call) async => null)
      ..setMockMethodCallHandler(
        const MethodChannel('aued/clipboard'),
        (call) async => {'bytes': bytes, 'type': 'png'},
      );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await waitFor(tester, () => ws.text.isNotEmpty);
    final line = ws.lineText(0);
    expect(line, endsWith('.png.age)'));
    final file = ws.tabImagePath(ws.activeTab, line)!;
    expect(isAge(File(file).readAsBytesSync()), isTrue);
    // Decrypted with the password, off the app's thread.
    await waitFor(tester, () => s.lineHeight(0) > s.lineHeight(1) + 20);
  }, variant: desktop);

  group('Ctrl+V', () {
    /// The clipboard holds `text` and, on the runner's channel, `image`.
    void clipboard(WidgetTester tester, String? text, Uint8List? image) {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          return text == null ? null : {'text': text};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('aued/clipboard'),
        (call) async => image == null ? null : {'bytes': image, 'type': 'png'},
      );
    }

    Future<void> paste(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await wait(tester);
    }

    testWidgets('a screenshot pastes as an image, named for when', (
      tester,
    ) async {
      final bytes = await tester.runAsync(() => png(60, 30));
      final s = await show(tester, 'uno');
      ws.cursor = 3;
      clipboard(tester, null, bytes);
      await paste(tester);
      final line = ws.lineText(1);
      expect(
        line,
        matches(
          RegExp(
            r'^!\[\]\(notes\.images/screenshot-\d{4}-\d\d-\d\d-'
            r'\d\d-\d\d-\d\d\.png\)$',
          ),
        ),
      );
      final file = ws.tabImagePath(ws.activeTab, line)!;
      expect(File(file).readAsBytesSync(), bytes);
      await wait(tester);
      expect(s.lineHeight(1), greaterThan(s.lineHeight(0)));
    }, variant: desktop);

    testWidgets('text on the clipboard pastes as text, as before', (
      tester,
    ) async {
      final bytes = await tester.runAsync(() => png(60, 30));
      await show(tester, 'uno');
      ws.cursor = 3;
      clipboard(tester, ' dos', bytes);
      await paste(tester);
      expect(ws.text, 'uno dos');
      expect(Directory('${dir.path}/notes.images').existsSync(), isFalse);
    }, variant: desktop);

    testWidgets('nothing on it does nothing, even in an untitled tab', (
      tester,
    ) async {
      final dialogs = FakeDialogs([]);
      await show(tester, null, dialogs: dialogs);
      clipboard(tester, null, null);
      await paste(tester);
      expect(ws.text, '');
      expect(dialogs.calls, isEmpty, reason: 'no Save as');
    }, variant: desktop);
  });
}
