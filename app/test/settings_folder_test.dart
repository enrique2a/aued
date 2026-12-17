// File ▸ Settings folder…: the folder's path and what it holds, opened in
// the system's file manager on desktops (never really, here) or copied.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/settings_folder.dart';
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
  late String folder;
  late List<List<String>> launched;
  String? clipboard;
  final realLauncher = launchFolder;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_settings_')
          .resolveSymbolicLinksSync(),
    );
    folder = '${dir.path}/aued';
    ws.useKey('$folder/settings');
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

  Future<void> show(WidgetTester tester, {Workspace? workspace}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await tester.pumpWidget(EditorApp(workspace: workspace ?? ws, tr: tr));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await settle(tester);
  }

  Finder dialog() => find.byKey(const Key('settings-folder-dialog'));

  Future<void> openDialog(WidgetTester tester) async {
    await pickMenu(tester, 'menu-group-file', 'menu-settings-folder');
    await settle(tester);
    expect(dialog(), findsOneWidget);
  }

  testWidgets('shows the folder and what it holds, opens it and copies it', (
    tester,
  ) async {
    await show(tester);
    await openDialog(tester);
    expect(find.text(folder), findsOneWidget);
    expect(
      find.descendant(of: dialog(), matching: find.textContaining('key.txt')),
      findsOneWidget,
    );
    await tap(tester, 'settings-folder-open');
    expect(launched, [
      ['xdg-open', folder],
    ]);
    expect(dialog(), findsNothing);

    await openDialog(tester);
    await tap(tester, 'settings-folder-copy');
    expect(clipboard, folder);
    expect(dialog(), findsNothing);
    expect(launched, hasLength(1));
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  testWidgets('a folder that cannot be opened is told, and the dialog stays', (
    tester,
  ) async {
    launchFolder = (program, args) async =>
        throw ProcessException(program, args, 'No such file or directory', 2);
    await show(tester);
    await openDialog(tester);
    await tap(tester, 'settings-folder-open');
    expect(dialog(), findsOneWidget);
    expect(
      statusText(find.byKey(const Key('status')).evaluate().single.widget),
      "Couldn't open the folder: No such file or directory",
    );
    await tap(tester, 'settings-folder-close');
    expect(dialog(), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  test('each desktop opens folders with its own program; phones none', () {
    expect(folderOpener(TargetPlatform.windows), 'explorer');
    expect(folderOpener(TargetPlatform.macOS), 'open');
    expect(folderOpener(TargetPlatform.linux), 'xdg-open');
    expect(folderOpener(TargetPlatform.android), isNull);
    expect(folderOpener(TargetPlatform.iOS), isNull);
  });

  testWidgets('Windows opens it with explorer', (tester) async {
    await show(tester);
    await openDialog(tester);
    await tap(tester, 'settings-folder-open');
    expect(launched, [
      ['explorer', folder],
    ]);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('phones show the folder without Open folder', (tester) async {
    await show(tester);
    await openDialog(tester);
    expect(find.text(folder), findsOneWidget);
    expect(find.byKey(const Key('settings-folder-open')), findsNothing);
    expect(find.byKey(const Key('settings-folder-copy')), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('without a settings folder there is no item', (tester) async {
    final bare = lib.newWorkspace();
    addTearDown(bare.dispose);
    await show(tester, workspace: bare);
    await openMenu(tester, 'menu-group-file');
    expect(
      find.byKey(const Key('menu-save-as')),
      findsOneWidget,
      reason: 'open',
    );
    expect(find.byKey(const Key('menu-settings-folder')), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
}
