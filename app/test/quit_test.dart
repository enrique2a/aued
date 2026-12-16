// Quit from the ⋮ menu and Ctrl+Q.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/touch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  late List<String> calls;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    calls = [];
  });
  tearDown(() => ws.dispose());

  final question = find.byKey(const Key('save-changes'));

  /// Whether the app asked the system to go: back on a phone, exit on a
  /// desktop.
  bool quit() =>
      calls.contains('SystemNavigator.pop') ||
      calls.contains('System.exitApplication');

  Future<void> show(WidgetTester tester) async {
    final exit = EditorViewState.exitApp;
    EditorViewState.exitApp = () async => calls.add('System.exitApplication');
    addTearDown(() => EditorViewState.exitApp = exit);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> menuQuit(WidgetTester tester) async {
    await pickMenu(tester, 'menu-group-file', 'menu-quit');
  }

  Future<void> ctrlQ(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  final phoneAndDesktop = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.linux,
  });

  testWidgets('Quit in the menu quits at once with nothing unsaved', (
    tester,
  ) async {
    await show(tester);
    await menuQuit(tester);
    expect(question, findsNothing);
    expect(quit(), isTrue);
    final desktop = !touchPlatform;
    expect(
      calls,
      contains(desktop ? 'System.exitApplication' : 'SystemNavigator.pop'),
    );
  }, variant: phoneAndDesktop);

  testWidgets('Ctrl+Q with unsaved changes asks: Cancel stays, Discard quits', (
    tester,
  ) async {
    await show(tester);
    ws.insert('x');
    await ctrlQ(tester);
    expect(question, findsOneWidget);
    await tester.tap(find.byKey(const Key('save-changes-cancel')));
    await tester.pumpAndSettle();
    expect(quit(), isFalse);

    await ctrlQ(tester);
    await tester.tap(find.byKey(const Key('save-changes-discard')));
    await tester.pumpAndSettle();
    expect(quit(), isTrue);
  }, variant: phoneAndDesktop);

  testWidgets('iOS has no Quit: apps there do not close themselves', (
    tester,
  ) async {
    await show(tester);
    await openMenu(tester, 'menu-group-file');
    expect(find.byKey(const Key('menu-quit')), findsNothing);
    expect(find.byKey(const Key('menu-close-tab')), findsOneWidget);
    await closeMenus(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
