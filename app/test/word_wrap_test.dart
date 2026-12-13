// Word wrap off: long lines are one row each and the view scrolls
// sideways.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/scroll_bar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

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

  final long = 'a' * 200;
  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

  Future<EditorViewState> show(WidgetTester tester) async {
    ws.insert('$long\nshort\n$long');
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory(saved),
      ),
    );
    await tester.pumpAndSettle();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> key(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool alt = false,
  }) async {
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(key);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('Alt+Z turns wrap off and on, saved; ↓ then goes a line', (
    tester,
  ) async {
    final s = await show(tester);
    expect(s.wordWrap, isTrue);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(ws.cursorLineCol.$1, 0, reason: 'the next row of a wrapped line');

    ws.cursor = 0;
    await key(tester, LogicalKeyboardKey.keyZ, alt: true);
    expect(s.wordWrap, isFalse);
    expect(saved['word_wrap'], 'off');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(ws.cursorLineCol, (1, 0));

    await key(tester, LogicalKeyboardKey.keyZ, alt: true);
    expect(s.wordWrap, isTrue);
    expect(saved['word_wrap'], 'on');
  });

  testWidgets('a saved wrap off is off at the start', (tester) async {
    saved['word_wrap'] = 'off';
    final s = await show(tester);
    expect(s.wordWrap, isFalse);
  });

  testWidgets('the view follows the cursor sideways; a click lands on the '
      'right character', (tester) async {
    saved['word_wrap'] = 'off';
    final s = await show(tester);
    expect(s.scrollX, 0);
    await key(tester, LogicalKeyboardKey.end);
    expect(ws.cursorLineCol, (0, 200));
    final shown = s.scrollX;
    expect(shown, greaterThan(200 * 15 - 800));

    // A click at the text's left edge: the column scrolled to there.
    final top = tester.getTopLeft(find.byKey(const Key('scroll-bar'))).dy;
    await tester.tapAt(Offset(s.textLeft + 2, top + 10));
    await tester.pumpAndSettle();
    expect(ws.cursorLineCol.$2, closeTo(shown / 15, 1));

    await key(tester, LogicalKeyboardKey.home);
    expect(s.scrollX, 0);
  }, variant: desktop);

  testWidgets('Shift+wheel scrolls sideways, the wheel alone down', (
    tester,
  ) async {
    saved['word_wrap'] = 'off';
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    Future<void> wheel(double dy) async {
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, dy)),
      );
      await tester.pumpAndSettle();
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await wheel(120);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(s.scrollX, 120);
    await wheel(-500);
    expect(s.scrollX, 120, reason: 'the plain wheel scrolls down and up');

    // Not past the widest line in view.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await wheel(100000);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(s.scrollX, lessThan(200 * 15));
    expect(s.scrollX, greaterThan(200 * 15 - 800));
  }, variant: desktop);

  testWidgets('with wrap on nothing scrolls sideways', (tester) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    tester.binding.handlePointerEvent(
      PointerScrollEvent(position: at, scrollDelta: const Offset(0, 120)),
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(s.scrollX, 0);
  }, variant: desktop);

  testWidgets('a finger scrolls sideways', (tester) async {
    saved['word_wrap'] = 'off';
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await tester.dragFrom(at, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(s.scrollX, greaterThan(200));
    expect(ws.cursor, 0, reason: 'a drag is not a tap');
  });

  testWidgets('View ▸ Word wrap', (tester) async {
    final s = await show(tester);
    await pickMenu(tester, 'menu-group-view', 'menu-word-wrap');
    expect(s.wordWrap, isFalse);
    await openMenu(tester, 'menu-group-view');
    expect(find.text('Alt+Z'), findsOneWidget);
  }, variant: desktop);

  group('the sideways scroll bar', () {
    final bar = find.byKey(const Key('scroll-bar-x'));
    final thumb = find.byKey(const Key('scroll-thumb-x'));

    testWidgets('only with wrap off; no thumb when the lines fit', (
      tester,
    ) async {
      await show(tester);
      expect(bar, findsNothing);
      await key(tester, LogicalKeyboardKey.keyZ, alt: true);
      expect(bar, findsOneWidget);
      expect(thumb, findsOneWidget);
      expect(
        tester.getBottomLeft(find.byKey(const Key('scroll-bar'))).dy,
        greaterThanOrEqualTo(tester.getTopLeft(bar).dy),
      );

      // Everything deleted: nothing is wider than the view.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await key(tester, LogicalKeyboardKey.backspace);
      expect(ws.text, '');
      expect(bar, findsOneWidget);
      expect(thumb, findsNothing);
    }, variant: desktop);

    testWidgets('dragging the thumb scrolls sideways; the track pages', (
      tester,
    ) async {
      saved['word_wrap'] = 'off';
      final s = await show(tester);
      final width = tester.getSize(bar).width;
      await tester.drag(thumb, Offset(width, 0));
      await tester.pumpAndSettle();
      final end = s.scrollX;
      expect(end, greaterThan(200 * 15 - 800));
      expect(ws.cursor, 0, reason: 'the cursor stays');
      await tester.drag(thumb, Offset(-width, 0));
      await tester.pumpAndSettle();
      expect(s.scrollX, 0);

      // Pressing the track right of the thumb: a screen to the right.
      await tester.tapAt(tester.getBottomRight(bar) - const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(s.scrollX, greaterThan(300));
    }, variant: desktop);

    testWidgets('on touch it shows while scrolling, over the text', (
      tester,
    ) async {
      saved['word_wrap'] = 'off';
      await show(tester);
      DocumentScrollBarState state() => tester.state(bar);
      expect(state().shown, isFalse);
      await tester.dragFrom(
        tester.getCenter(find.byType(EditorView)),
        const Offset(-300, 0),
      );
      await tester.pump();
      expect(state().shown, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(state().shown, isFalse);
    });
  });
}
