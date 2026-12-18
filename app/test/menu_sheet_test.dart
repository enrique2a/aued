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

  testWidgets('the panel takes half the screen at most, and shows where '
      'it acts', (tester) async {
    ws.insert('uno\n  dos tres\n\ncuatro');
    ws.cursor = 6;
    await show(tester);
    await tap(tester, 'menu');
    expect(find.text('Line 2 · dos tres'), findsOneWidget);
    await tap(tester, 'menu-group-view');
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(
      tester.getRect(sheet).top,
      greaterThanOrEqualTo(screen.height * 0.5),
      reason: 'a long menu scrolls in its half',
    );
    await tester.binding.handlePopRoute();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    ws.cursor = 15;
    await tester.pump();
    await tap(tester, 'menu');
    expect(find.text('Line 3'), findsOneWidget, reason: 'an empty line');
  }, variant: android);

  testWidgets('opening it brings the cursor line into the text above it', (
    tester,
  ) async {
    ws.insert([for (var i = 1; i <= 60; i++) 'línea $i'].join('\n'));
    ws.cursor = 0;
    final s = await show(tester);
    // Down to a line low on the screen, where the panel would cover it.
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    while (s.caretOnScreen!.bottom < screen.height * 0.75) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    expect(s.topLine, 0, reason: 'no scrolling needed yet');
    await tap(tester, 'menu');
    expect(
      s.caretOnScreen!.bottom,
      lessThanOrEqualTo(screen.height * 0.5),
      reason: 'above the panel',
    );
    expect(s.topLine, greaterThan(0));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(s.caretOnScreen!.bottom, lessThanOrEqualTo(screen.height * 0.5));
  }, variant: android);

  testWidgets('the last line, at the bottom, comes above the panel too; '
      'closing it, the text ends at the bottom again', (tester) async {
    ws.insert([for (var i = 1; i <= 60; i++) 'línea $i'].join('\n'));
    final s = await show(tester);
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    final top = s.topLine;
    expect(s.caretOnScreen!.bottom, greaterThan(screen.height * 0.5));
    await tap(tester, 'menu');
    expect(s.caretOnScreen!.bottom, lessThanOrEqualTo(screen.height * 0.5));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(s.topLine, top, reason: 'no space left past the end');
  }, variant: android);

  testWidgets('closing it brings the keyboard back only if it showed as '
      'it opened', (tester) async {
    ws.insert('hola');
    await show(tester);
    // Hidden: it stays hidden.
    tester.testTextInput.hide();
    await tester.pump();
    await tap(tester, 'menu');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);

    // Shown (it takes the bottom of the screen): it comes back.
    tester.view.viewInsets = const FakeViewPadding(bottom: 500);
    await tester.pump();
    await tap(tester, 'menu');
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
  }, variant: android);
}
