// Keyboard space: room at the bottom for a phone's keyboard over remote
// desktop.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Map<String, String> saved;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    saved = {};
  });
  tearDown(() => ws.dispose());

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);
  final band = find.byKey(const Key('keyboard-space'));
  final status = find.byKey(const Key('status'));

  Future<void> show(WidgetTester tester) async {
    ws.insert('uno');
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory(saved),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, int percent) async {
    await tap(tester, 'menu');
    await tester.ensureVisible(find.byKey(const Key('menu-keyboard-space')));
    await tester.pumpAndSettle();
    await tap(tester, 'menu-keyboard-space');
    expect(find.text('Keyboard space'), findsOneWidget);
    await tap(tester, 'keyboard-space-$percent');
  }

  testWidgets('a size from the menu leaves that much of the window at the '
      'bottom, saved', (tester) async {
    await show(tester);
    final windowHeight = tester.getSize(find.byType(Scaffold)).height;
    expect(band, findsNothing);
    final bottom = tester.getBottomLeft(status).dy;

    await choose(tester, 33);
    expect(saved['keyboard_space'], '33');
    expect(tester.getSize(band).height, closeTo(windowHeight * 0.33, 0.5));
    expect(tester.getBottomLeft(band).dy, closeTo(windowHeight, 0.5));
    expect(
      tester.getBottomLeft(status).dy,
      lessThan(bottom - windowHeight * 0.3),
      reason: 'the text and status line sit above it',
    );
    expect(find.text('33% of the window'), findsNothing);

    await choose(tester, 0);
    expect(saved['keyboard_space'], '0');
    expect(band, findsNothing);
  }, variant: desktop);

  testWidgets('a saved size is there from the start; a tap hides the band '
      'until a size is chosen again', (tester) async {
    saved['keyboard_space'] = '25';
    await show(tester);
    final windowHeight = tester.getSize(find.byType(Scaffold)).height;
    expect(tester.getSize(band).height, closeTo(windowHeight * 0.25, 0.5));
    expect(find.text('Keyboard space — tap to hide'), findsOneWidget);

    await tester.tap(band);
    await tester.pumpAndSettle();
    expect(band, findsNothing);
    expect(saved['keyboard_space'], '25', reason: 'still on');

    await choose(tester, 50);
    expect(tester.getSize(band).height, closeTo(windowHeight * 0.5, 0.5));
  }, variant: desktop);

  testWidgets('the band shows while typing in the text or the find bar, not '
      'behind a dialog', (tester) async {
    saved['keyboard_space'] = '40';
    await show(tester);
    expect(band, findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(band, findsOneWidget, reason: 'typing in the find bar');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(band, findsNothing, reason: 'a dialog has the focus');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(band, findsOneWidget);
  }, variant: desktop);

  testWidgets('a bad saved value is Off', (tester) async {
    saved['keyboard_space'] = '77';
    await show(tester);
    expect(band, findsNothing);
  }, variant: desktop);

  testWidgets('phones have no Keyboard space: they make room themselves', (
    tester,
  ) async {
    saved['keyboard_space'] = '33';
    await show(tester);
    expect(band, findsNothing);
    await tap(tester, 'menu');
    expect(find.byKey(const Key('menu-keyboard-space')), findsNothing);
  });
}
