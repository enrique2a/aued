// Phones: the ⋮ menus as a panel from the bottom, one level at a time,
// within the safe area (clear of the navigation bar), scrolling when a
// level is longer than the screen.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  const android = TargetPlatformVariant({TargetPlatform.android});
  final sheet = find.byKey(const Key('menu-sheet'));

  /// A phone: 360x640, with a 48 px navigation bar and a 24 px status
  /// bar.
  Future<EditorViewState> show(WidgetTester tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 96);
    tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 96);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EditorApp(workspace: ws, tr: tr));
    await tester.pumpAndSettle();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('⋮ shows the menus; one opens in their place, and ‹, Esc or '
      'Back go up a level', (tester) async {
    await show(tester);
    await tap(tester, 'menu');
    expect(sheet, findsOneWidget);
    expect(find.byKey(const Key('menu-group-file')), findsOneWidget);
    expect(find.byKey(const Key('menu-back')), findsNothing);

    await tap(tester, 'menu-group-view');
    expect(find.byKey(const Key('menu-group-file')), findsNothing);
    expect(find.byKey(const Key('menu-word-wrap')), findsOneWidget);
    await tap(tester, 'menu-theme');
    expect(find.byKey(const Key('theme-dark')), findsOneWidget);

    await tap(tester, 'menu-back');
    expect(find.byKey(const Key('menu-word-wrap')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('menu-group-file')), findsOneWidget);
    await tap(tester, 'menu-group-edit');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('menu-group-file')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing, reason: 'Back at the top closes it');
  }, variant: android);

  testWidgets('a command closes the panel and runs', (tester) async {
    final s = await show(tester);
    final wrap = s.wordWrap;
    await tap(tester, 'menu');
    await tap(tester, 'menu-group-view');
    await tap(tester, 'menu-word-wrap');
    expect(sheet, findsNothing);
    expect(s.wordWrap, !wrap);
  }, variant: android);

  testWidgets('a long level stays above the navigation bar and scrolls to '
      'its last entry', (tester) async {
    await show(tester);
    await tap(tester, 'menu');
    await tap(tester, 'menu-group-view');
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    const navigationBar = 48.0, statusBar = 24.0;
    final panel = tester.getRect(sheet);
    expect(panel.bottom, lessThanOrEqualTo(screen.height - navigationBar));
    expect(panel.top, greaterThanOrEqualTo(statusBar));

    // The last entry, scrolled to, shows within the panel.
    final last = find.byKey(const Key('menu-keyboard-suggestions'));
    expect(last, findsOneWidget);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    final row = tester.getRect(last);
    expect(row.bottom, lessThanOrEqualTo(screen.height - navigationBar));
    expect(row.top, greaterThanOrEqualTo(panel.top));
  }, variant: android);
}
