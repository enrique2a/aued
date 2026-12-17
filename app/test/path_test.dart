// The file's path: copied whole or up to its folder, and its folder
// opened in the file manager (never really, here), from File ▸ Path, a
// tab's right-click menu and Alt+P.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/open_folder.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';
import 'save_as_test.dart' show statusText;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;
  late String file;
  late List<List<String>> launched;
  String? clipboard;
  final realLauncher = launchFolder;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_path_')
          .resolveSymbolicLinksSync(),
    );
    file = '${dir.path}/notas.txt';
    File(file).writeAsStringSync('hola');
    launched = [];
    clipboard = null;
    launchFolder = (program, args) async => launched.add([program, ...args]);
  });
  tearDown(() {
    launchFolder = realLauncher;
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  const linux = TargetPlatformVariant({TargetPlatform.linux});

  /// The app with `file` open in the first tab, and an untitled second
  /// tab, active.
  Future<void> show(WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    ws.open(file);
    ws.newTab();
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pumpAndSettle();
  }

  String status() =>
      statusText(find.byKey(const Key('status')).evaluate().single.widget);

  Future<void> switchToFile(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(ws.tabPath(ws.activeTab), file);
  }

  bool enabled(WidgetTester tester, String key) =>
      tester.widget<MenuItemButton>(find.byKey(Key(key))).onPressed != null;

  testWidgets('File ▸ Path copies the full path or the folder, and is '
      'greyed for an untitled tab', (tester) async {
    await show(tester);
    await openMenu(tester, 'menu-group-file', ['menu-path']);
    for (final key in [
      'path-copy-full',
      'path-copy-folder',
      'path-open-folder',
    ]) {
      expect(enabled(tester, key), isFalse, reason: key);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await switchToFile(tester);
    await pickMenu(tester, 'menu-group-file', 'path-copy-full', ['menu-path']);
    expect(clipboard, file);
    expect(status(), 'Copied: $file');
    await pickMenu(tester, 'menu-group-file', 'path-copy-folder', [
      'menu-path',
    ]);
    expect(clipboard, dir.path);
    expect(status(), 'Copied: ${dir.path}');
    expect(launched, isEmpty);
  }, variant: linux);

  testWidgets('a tab\'s menu acts on that tab, active or not', (tester) async {
    await show(tester);
    expect(ws.activeTab, 1, reason: 'the untitled tab');
    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('tab-0'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tab-menu-path-copy-full')));
    await tester.pumpAndSettle();
    expect(clipboard, file);
    expect(ws.activeTab, 1, reason: 'still on the untitled tab');
  }, variant: linux);

  testWidgets('Open containing folder: xdg-open on the folder (Linux)', (
    tester,
  ) async {
    await show(tester);
    await switchToFile(tester);
    await pickMenu(tester, 'menu-group-file', 'path-open-folder', [
      'menu-path',
    ]);
    expect(launched, [
      ['xdg-open', dir.path],
    ]);
  }, variant: linux);

  testWidgets('a folder that cannot be opened is told', (tester) async {
    launchFolder = (program, args) async =>
        throw ProcessException(program, args, 'No such file or directory', 2);
    await show(tester);
    await switchToFile(tester);
    await pickMenu(tester, 'menu-group-file', 'path-open-folder', [
      'menu-path',
    ]);
    expect(status(), "Couldn't open the folder: No such file or directory");
  }, variant: linux);

  test('Windows and macOS select the file; Linux opens its folder; '
      'phones none', () {
    const f = r'C:\docs\mis notas.txt';
    List<String>? command(TargetPlatform p, String file) =>
        switch (revealCommand(p, file)) {
          (final program, final args) => [program, ...args],
          null => null,
        };
    expect(command(TargetPlatform.windows, f), ['explorer', '/select,', f]);
    expect(command(TargetPlatform.macOS, '/a/b.txt'), [
      'open',
      '-R',
      '/a/b.txt',
    ]);
    expect(command(TargetPlatform.linux, '/a/b.txt'), ['xdg-open', '/a']);
    expect(revealCommand(TargetPlatform.android, '/a/b.txt'), isNull);
    expect(revealCommand(TargetPlatform.iOS, '/a/b.txt'), isNull);
  });

  testWidgets('phones copy but have no Open containing folder', (tester) async {
    await show(tester);
    await switchToFile(tester);
    await openMenu(tester, 'menu-group-file', ['menu-path']);
    expect(find.byKey(const Key('path-copy-full')), findsOneWidget);
    expect(find.byKey(const Key('path-open-folder')), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('Alt+P opens the Path menu at the cursor; untitled says so', (
    tester,
  ) async {
    Future<void> altP() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
    }

    await show(tester);
    await altP();
    expect(status(), "This tab hasn't been saved yet");
    expect(find.byKey(const Key('path-copy-full')), findsNothing);

    await switchToFile(tester);
    await altP();
    expect(find.byKey(const Key('path-copy-folder')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(clipboard, dir.path, reason: 'the second entry');
    expect(ws.text, 'hola', reason: 'no "p" typed');
  }, variant: linux);
}
