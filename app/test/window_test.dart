// Sizing the desktop window from the menu and F11, and remembering its
// size. A fake stands in for the runner's aued/window channel.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:material_ui/material_ui.dart';
import 'package:aued/src/window.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

/// A window on a 1920x1040 work area below a 40 px panel.
class FakeWindow implements WindowControl {
  Box frame = (x: 100, y: 100, width: 800, height: 600);
  bool maximized = false;
  bool fullscreen = false;
  final Box work = (x: 0, y: 40, width: 1920, height: 1040);
  final calls = <String>[];

  @override
  Future<WindowState> state() async =>
      (frame: frame, maximized: maximized, fullscreen: fullscreen, work: work);

  @override
  Future<void> maximize() async {
    calls.add('maximize');
    maximized = true;
  }

  @override
  Future<void> restore() async {
    calls.add('restore');
    maximized = false;
    fullscreen = false;
  }

  @override
  Future<void> setFullscreen(bool on) async {
    calls.add('fullscreen $on');
    fullscreen = on;
  }

  @override
  Future<void> setBounds(Box box) async {
    calls.add('bounds');
    frame = box;
  }
}

void main() {
  testWidgets('quitting on Windows asks the runner to destroy its window; '
      'elsewhere it is Flutter\'s exitApplication', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    const window = MethodChannel('aued/window');
    messenger.setMockMethodCallHandler(window, (call) async {
      calls.add('window ${call.method}');
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(window, null);
    });
    await quitApp(windows: true);
    expect(calls, ['window quit']);
    calls.clear();
    // The test binding refuses a real exit request: it got there.
    await expectLater(
      quitApp(windows: false),
      throwsA(predicate((e) => '$e'.contains('application exit request'))),
    );
    expect(calls, isEmpty, reason: 'not the runner');
  });

  const work = (x: 0.0, y: 40.0, width: 1920.0, height: 1040.0);

  group('sizes', () {
    test('larger and smaller keep the center, the screen and a minimum', () {
      const frame = (x: 560.0, y: 260.0, width: 800.0, height: 600.0);
      expect(resized(frame, work, 0.1), (
        x: 464.0,
        y: 208.0,
        width: 992.0,
        height: 704.0,
      ));
      expect(resized(frame, work, -0.1), (
        x: 656.0,
        y: 312.0,
        width: 608.0,
        height: 496.0,
      ));
      // Never smaller than the minimum, nor larger than the screen.
      expect(resized(frame, work, -0.9).width, minWidth);
      expect(resized(frame, work, -0.9).height, minHeight);
      expect(resized(frame, work, 5), work);
    });

    test('a window partly off the screen is brought back', () {
      const off = (x: 1700.0, y: -200.0, width: 2400.0, height: 600.0);
      expect(keepInside(off, work), (
        x: 0.0,
        y: 40.0,
        width: 1920.0,
        height: 600.0,
      ));
    });

    test('moving goes a twentieth of the screen and stays on it', () {
      const frame = (x: 560.0, y: 260.0, width: 800.0, height: 600.0);
      expect(moved(frame, work, 1, 0), (
        x: 656.0,
        y: 260.0,
        width: 800.0,
        height: 600.0,
      ));
      expect(moved(frame, work, 0, -1), (
        x: 560.0,
        y: 208.0,
        width: 800.0,
        height: 600.0,
      ));
      // At the edges it stops.
      const corner = (x: 10.0, y: 50.0, width: 800.0, height: 600.0);
      expect(moved(corner, work, -1, -1), (
        x: 0.0,
        y: 40.0,
        width: 800.0,
        height: 600.0,
      ));
      const right = (x: 1100.0, y: 470.0, width: 800.0, height: 600.0);
      expect(moved(right, work, 1, 1), (
        x: 1120.0,
        y: 480.0,
        width: 800.0,
        height: 600.0,
      ));
    });

    test('centering keeps the size, fitted to the screen', () {
      const frame = (x: 100.0, y: 100.0, width: 800.0, height: 600.0);
      expect(centered(frame, work), (
        x: 560.0,
        y: 260.0,
        width: 800.0,
        height: 600.0,
      ));
      const big = (x: 0.0, y: 0.0, width: 3000.0, height: 600.0);
      expect(centered(big, work), (
        x: 0.0,
        y: 260.0,
        width: 1920.0,
        height: 600.0,
      ));
    });

    test('a saved size is centered and fitted to a smaller screen', () {
      expect(savedBox('1000x500', work), (
        x: 460.0,
        y: 310.0,
        width: 1000.0,
        height: 500.0,
      ));
      expect(savedBox('3000x2000', work), work);
      expect(savedBox('', work), isNull);
      expect(savedBox('big', work), isNull);
      expect(savedBox('10x10', work), isNull);
    });
  });

  group('saving and restoring', () {
    testWidgets('the size is saved a moment after a change, and maximized '
        'without its size; full screen is not saved', (tester) async {
      final window = FakeWindow();
      final saved = <String, String>{};
      final keeper = WindowKeeper(window, (k, v) => saved[k] = v);
      addTearDown(keeper.dispose);

      keeper.didChangeMetrics();
      await tester.pump(const Duration(milliseconds: 500));
      expect(saved, isEmpty, reason: 'not yet');
      await tester.pump(const Duration(seconds: 1));
      expect(saved, {'window-maximized': 'no', 'window': '800x600'});

      window.maximized = true;
      window.frame = (x: 0, y: 40, width: 1920, height: 1040);
      await keeper.saveNow();
      expect(saved, {'window-maximized': 'yes', 'window': '800x600'});

      window
        ..maximized = false
        ..fullscreen = true;
      await keeper.saveNow();
      expect(saved['window-maximized'], 'yes', reason: 'unchanged');
    });

    test('restoring applies the saved size and maximized state', () async {
      final window = FakeWindow();
      await restoreWindow(
        window,
        (key) => {'window': '1000x500', 'window-maximized': 'yes'}[key] ?? '',
      );
      expect(window.frame, (x: 460.0, y: 310.0, width: 1000.0, height: 500.0));
      expect(window.calls, ['bounds', 'maximize']);

      final fresh = FakeWindow();
      await restoreWindow(fresh, (_) => '');
      expect(fresh.calls, isEmpty, reason: 'nothing saved: as it is');
    });
  });

  group('in the app', () {
    late AuedLib lib;
    late Workspace ws;

    setUpAll(() => lib = loadLib());
    setUp(() => ws = lib.newWorkspace());
    tearDown(() => ws.dispose());

    Future<void> show(WidgetTester tester, WindowControl? window) async {
      await tester.pumpWidget(
        EditorApp(
          workspace: ws,
          tr: (key, [args = const {}]) => lib.translate('en', key, args),
          window: window,
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> pick(WidgetTester tester, String key) =>
        pickMenu(tester, 'menu-group-window', key);

    testWidgets('the menu maximizes, resizes and fits the window', (
      tester,
    ) async {
      final window = FakeWindow();
      await show(tester, window);

      await pick(tester, 'menu-maximized');
      expect(window.maximized, isTrue);
      await openMenu(tester, 'menu-group-window');
      expect(
        find.descendant(
          of: find.byKey(const Key('menu-maximized')),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const Key('menu-maximized')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('menu-maximized')));
      await tester.pumpAndSettle();
      expect(window.maximized, isFalse);

      await pick(tester, 'menu-larger');
      expect(window.frame.width, 800 + 192);
      await pick(tester, 'menu-smaller');
      expect(window.frame.width, 800);

      window.maximized = true;
      await pick(tester, 'menu-fit-screen');
      expect(window.maximized, isFalse, reason: 'restored first');
      expect(window.frame, window.work);

      // The text has the keys again.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(ws.text, '\n');
    });

    testWidgets('Center puts the window in the middle; from maximized it '
        'is restored first', (tester) async {
      final window = FakeWindow()..maximized = true;
      await show(tester, window);
      await pick(tester, 'menu-center-window');
      expect(window.maximized, isFalse);
      expect(window.frame, (x: 560.0, y: 260.0, width: 800.0, height: 600.0));
    });

    testWidgets('the move pad moves the window by its buttons and the '
        'arrow keys, stays open, and Done gives the text the keys back', (
      tester,
    ) async {
      final window = FakeWindow();
      await show(tester, window);
      await pick(tester, 'menu-move-window');
      expect(find.byKey(const Key('move-pad')), findsOneWidget);

      await tester.tap(find.byKey(const Key('move-right')));
      await tester.pumpAndSettle();
      expect(window.frame.x, 100 + 96);
      await tester.tap(find.byKey(const Key('move-down')));
      await tester.pumpAndSettle();
      expect(window.frame.y, 100 + 52);
      await tester.tap(find.byKey(const Key('move-left')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('move-up')));
      await tester.pumpAndSettle();
      expect(window.frame, (x: 100.0, y: 100.0, width: 800.0, height: 600.0));
      expect(find.byKey(const Key('move-pad')), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(window.frame.x, 100 + 96);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(window.frame.y, 100 + 52, reason: 'the pad still has the keys');

      await tester.tap(find.byKey(const Key('move-center')));
      await tester.pumpAndSettle();
      expect(window.frame, (x: 560.0, y: 260.0, width: 800.0, height: 600.0));

      await tester.tap(find.byKey(const Key('move-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('move-pad')), findsNothing);
      expect(ws.text, '', reason: 'the arrows went to the pad, not the text');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(ws.text, '\n');
    });

    testWidgets('F11 toggles full screen; Esc leaves it', (tester) async {
      final window = FakeWindow();
      await show(tester, window);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(window.fullscreen, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      await tester.pumpAndSettle();
      expect(window.fullscreen, isFalse);

      await pickMenu(tester, 'menu-group-view', 'menu-full-screen');
      expect(window.fullscreen, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(window.fullscreen, isFalse);
    });

    testWidgets('without a window (phones) there are no window entries', (
      tester,
    ) async {
      await show(tester, null);
      await openMenu(tester, 'menu-group-window');
      expect(find.byKey(const Key('menu-maximized')), findsNothing);
      expect(find.byKey(const Key('menu-move-window')), findsNothing);
      expect(find.byKey(const Key('menu-tab-0')), findsOneWidget);
    });
  });
}
