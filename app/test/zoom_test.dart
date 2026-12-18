// Zoom: the text's size, each tab's own, by keys, the View menu,
// Ctrl+wheel and a pinch; new tabs open at the default.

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
    'Ctrl+=, Ctrl++, Ctrl+Shift+0, Ctrl+- and Ctrl+0 step the text size',
    (tester) async {
      final s = await show(tester);
      expect(s.zoom, 100);
      expect(s.textStyle.fontSize, 15);

      await ctrl(tester, LogicalKeyboardKey.equal);
      expect(s.zoom, 110);
      expect(s.textStyle.fontSize, closeTo(16.5, 0.01));
      expect(status(), 'Zoom 110%');
      expect(saved['zoom'], isNull, reason: 'the tab only');

      await ctrl(tester, LogicalKeyboardKey.numpadAdd);
      expect(s.zoom, 125);
      await ctrl(tester, LogicalKeyboardKey.minus);
      await ctrl(tester, LogicalKeyboardKey.numpadSubtract);
      await ctrl(tester, LogicalKeyboardKey.minus);
      expect(s.zoom, 90);
      await ctrl(tester, LogicalKeyboardKey.digit0);
      expect(s.zoom, 100);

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

  group('each tab', () {
    Future<void> newTab(WidgetTester tester) =>
        ctrl(tester, LogicalKeyboardKey.keyT);

    testWidgets('keeps its own zoom; new tabs open at the default', (
      tester,
    ) async {
      final s = await show(tester);
      await ctrl(tester, LogicalKeyboardKey.equal);
      await ctrl(tester, LogicalKeyboardKey.equal);
      expect(s.zoom, 125);

      await newTab(tester);
      expect(ws.tabCount, 2);
      expect(s.zoom, 100, reason: 'the default');
      expect(s.textStyle.fontSize, 15);
      await ctrl(tester, LogicalKeyboardKey.minus);
      expect(s.zoom, 90);

      await ctrl(tester, LogicalKeyboardKey.tab);
      expect(ws.activeTab, 0);
      expect(s.zoom, 125);
      expect(s.textStyle.fontSize, closeTo(18.75, 0.01));
      await ctrl(tester, LogicalKeyboardKey.tab);
      expect(s.zoom, 90);
      expect(s.textStyle.fontSize, closeTo(13.5, 0.01));
    });

    testWidgets('Use this zoom for new tabs makes it the default, saved, '
        'and Ctrl+0 goes back to it', (tester) async {
      final s = await show(tester);
      await openMenu(tester, 'menu-group-view');
      final item = tester.widget<MenuItemButton>(
        find.byKey(const Key('menu-zoom-default')),
      );
      expect(item.onPressed, isNull, reason: 'already the default');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      for (var i = 0; i < 3; i++) {
        await ctrl(tester, LogicalKeyboardKey.equal);
      }
      expect(s.zoom, 150);
      await pickMenu(tester, 'menu-group-view', 'menu-zoom-default');
      expect(saved['zoom'], '150');
      expect(s.defaultZoom, 150);
      expect(status(), 'New tabs will open at 150%');

      await newTab(tester);
      expect(s.zoom, 150);
      await ctrl(tester, LogicalKeyboardKey.minus);
      expect(s.zoom, 125);
      await ctrl(tester, LogicalKeyboardKey.digit0);
      expect(s.zoom, 150, reason: 'the default, not 100%');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the status line shows a zoom other than the default; a '
        'click resets it', (tester) async {
      final s = await show(tester);
      final indicator = find.byKey(const Key('zoom-indicator'));
      expect(indicator, findsNothing);
      await ctrl(tester, LogicalKeyboardKey.equal);
      expect(indicator, findsOneWidget);
      expect(find.text('110%'), findsOneWidget);
      await tester.tap(indicator);
      await tester.pumpAndSettle();
      expect(s.zoom, 100);
      expect(indicator, findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('split views draw each tab at its own zoom', (tester) async {
      final s = await show(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await newTab(tester);
      // 110, 125, 150, 175, 200.
      for (var i = 0; i < 5; i++) {
        await ctrl(tester, LogicalKeyboardKey.equal);
      }
      expect(s.textStyle.fontSize, 30);
      double otherSize() =>
          ((tester.widget(find.byKey(const Key('other-view'))) as dynamic).style
                  as TextStyle)
              .fontSize!;
      expect(otherSize(), 15, reason: 'the first tab, at 100%');

      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pumpAndSettle();
      expect(s.zoom, 100);
      expect(s.textStyle.fontSize, 15);
      expect(otherSize(), 30, reason: 'the new tab, at 200%');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the same file in two views has a zoom in each; splitting '
        'starts the new view at the zoom it had', (tester) async {
      final s = await show(tester);
      double otherSize() =>
          ((tester.widget(find.byKey(const Key('other-view'))) as dynamic).style
                  as TextStyle)
              .fontSize!;
      await ctrl(tester, LogicalKeyboardKey.equal);
      await ctrl(tester, LogicalKeyboardKey.equal);
      expect(s.zoom, 125);
      // Ctrl+\: the same tab in a second view.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ws.viewCount, 2);
      expect(s.zoom, 125, reason: 'started at the zoom it had');
      expect(otherSize(), closeTo(18.75, 0.01));

      await ctrl(tester, LogicalKeyboardKey.equal);
      await ctrl(tester, LogicalKeyboardKey.equal);
      expect(s.zoom, 175);
      expect(
        otherSize(),
        closeTo(18.75, 0.01),
        reason: 'the other view kept it',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pumpAndSettle();
      expect(s.zoom, 125);
      await ctrl(tester, LogicalKeyboardKey.minus);
      expect(s.zoom, 110);
      expect(otherSize(), closeTo(26.25, 0.01), reason: 'still 175% there');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  group('pinch', () {
    Offset middle(WidgetTester tester) =>
        tester.getCenter(find.byKey(const Key('scroll-bar'))) -
        const Offset(300, 0);

    testWidgets('two fingers parting zoom in, snapping to a step', (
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
      expect(saved['zoom'], isNull);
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
