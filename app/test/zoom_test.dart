// Zoom: the text's size, by keys, the View menu and Ctrl+wheel.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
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

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester) async {
    ws.insert('uno\ndos');
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pumpAndSettle();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  String status() =>
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data!;

  testWidgets(
    'Ctrl+=, Ctrl++, Ctrl+Shift+0, Ctrl+- and Ctrl+0 step the text size, saved',
    (tester) async {
      final s = await show(tester);
      expect(s.zoom, 100);
      expect(s.textStyle.fontSize, 15);

      await ctrl(tester, LogicalKeyboardKey.equal);
      expect(s.zoom, 110);
      expect(s.textStyle.fontSize, closeTo(16.5, 0.01));
      expect(status(), 'Zoom 110%');
      expect(saved['zoom'], '110');

      await ctrl(tester, LogicalKeyboardKey.numpadAdd);
      expect(s.zoom, 125);
      await ctrl(tester, LogicalKeyboardKey.minus);
      await ctrl(tester, LogicalKeyboardKey.numpadSubtract);
      await ctrl(tester, LogicalKeyboardKey.minus);
      expect(s.zoom, 90);
      await ctrl(tester, LogicalKeyboardKey.digit0);
      expect(s.zoom, 100);
      expect(saved['zoom'], '100');

      // "=" as Shift+0, as on a Spanish keyboard: in, not back to 100%.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(s.zoom, 110);
      // The "+" key of a Spanish keyboard, which types "+" itself.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.add,
        physicalKey: PhysicalKeyboardKey.bracketRight,
        character: '+',
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.add,
        physicalKey: PhysicalKeyboardKey.bracketRight,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(s.zoom, 125);
      await ctrl(tester, LogicalKeyboardKey.digit0);
      expect(s.zoom, 100);

      // The keys go on reaching the text.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(ws.text, 'uno\ndos\n');
    },
  );

  testWidgets('zoom stops at 50% and 300%', (tester) async {
    saved['zoom'] = '300';
    final s = await show(tester);
    expect(s.zoom, 300);
    await ctrl(tester, LogicalKeyboardKey.equal);
    expect(s.zoom, 300);
    expect(status(), 'Zoom 300%');
    for (var i = 0; i < 20; i++) {
      await ctrl(tester, LogicalKeyboardKey.minus);
    }
    expect(s.zoom, 50);
  });

  testWidgets('a bad saved zoom is 100%', (tester) async {
    saved['zoom'] = '123';
    final s = await show(tester);
    expect(s.zoom, 100);
  });

  testWidgets('Ctrl+wheel zooms; the wheel alone scrolls', (tester) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    Future<void> wheel(double dy) async {
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, dy)),
      );
      await tester.pumpAndSettle();
    }

    await wheel(-40);
    expect(s.zoom, 100);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(-40);
    expect(s.zoom, 110);
    await wheel(40);
    await wheel(40);
    expect(s.zoom, 90);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  });

  testWidgets('the View menu zooms, and shows the zoom on Reset', (
    tester,
  ) async {
    final s = await show(tester);
    await pickMenu(tester, 'menu-group-view', 'menu-zoom-in');
    expect(s.zoom, 110);
    await openMenu(tester, 'menu-group-view');
    expect(find.text('Reset zoom (110%)'), findsOneWidget);
    expect(find.text('Ctrl++'), findsOneWidget, reason: 'its keys');
    await tester.tap(find.byKey(const Key('menu-zoom-reset')));
    await tester.pumpAndSettle();
    expect(s.zoom, 100);
    await pickMenu(tester, 'menu-group-view', 'menu-zoom-out');
    expect(s.zoom, 90);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('200% is twice the text size', (tester) async {
    final s = await show(tester);
    // 110, 125, 150, 175, 200.
    for (var i = 0; i < 5; i++) {
      await ctrl(tester, LogicalKeyboardKey.equal);
    }
    expect(s.zoom, 200);
    expect(s.textStyle.fontSize, 30);
  });

  group('pinch', () {
    Offset middle(WidgetTester tester) =>
        tester.getCenter(find.byKey(const Key('scroll-bar'))) -
        const Offset(300, 0);

    testWidgets('two fingers parting zoom in, snapping to a step, saved', (
      tester,
    ) async {
      final s = await show(tester);
      final c = middle(tester);
      final a = await tester.startGesture(c - const Offset(50, 0));
      final b = await tester.startGesture(c + const Offset(50, 0));
      await tester.pump();
      // 100 px apart to 162: 162%.
      await a.moveBy(const Offset(-31, 0));
      await b.moveBy(const Offset(31, 0));
      await tester.pump();
      expect(s.zoom, closeTo(162, 1), reason: 'live, between steps');
      await b.up();
      await tester.pump();
      expect(s.zoom, 150, reason: 'the nearest step');
      expect(saved['zoom'], '150');
      expect(status(), 'Zoom 150%');

      // The finger left down doesn't scroll or tap.
      final cursor = ws.cursor;
      await a.moveBy(const Offset(0, 100));
      await a.up();
      await tester.pumpAndSettle();
      expect(ws.cursor, cursor);
    });

    testWidgets('closing fingers zoom out, down to 50%', (tester) async {
      final s = await show(tester);
      final c = middle(tester);
      final a = await tester.startGesture(c - const Offset(100, 0));
      final b = await tester.startGesture(c + const Offset(100, 0));
      await a.moveBy(const Offset(95, 0));
      await b.moveBy(const Offset(-95, 0));
      await tester.pump();
      expect(s.zoom, 50, reason: 'no smaller');
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      expect(s.zoom, 50);
    });

    testWidgets('one finger still taps and scrolls', (tester) async {
      final s = await show(tester);
      await tester.tapAt(middle(tester));
      await tester.pumpAndSettle();
      expect(s.zoom, 100);
    });
  });
}
