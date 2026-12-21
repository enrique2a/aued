// Two fingers on a laptop's touchpad: they scroll the text up and down,
// and sideways with wrap off, keeping to the swipe's main direction; the
// text glides on after a quick swipe; a pinch zooms. The second view
// scrolls the same way.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/gestures.dart';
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
  final text = List.generate(300, (i) => '${'x' * 200} $i').join('\n');

  Future<EditorViewState> show(WidgetTester tester, {bool wrap = false}) async {
    if (!wrap) saved['word_wrap'] = 'off';
    ws.insert(text);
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

  /// How far down the editor is scrolled, in lines.
  double down(EditorViewState s) => s.topLine + s.topOffset / 1000;

  var clock = Duration.zero;

  /// Two fingers moving by each of `steps` in turn, 10 ms apart, then
  /// lifting after `pause`: held still that long, they don't glide.
  Future<void> swipe(
    WidgetTester tester,
    Offset at,
    List<Offset> steps, {
    Duration pause = const Duration(milliseconds: 200),
    double scale = 1,
  }) async {
    final pad = TestPointer(1, PointerDeviceKind.trackpad);
    tester.binding.handlePointerEvent(pad.panZoomStart(at, timeStamp: clock));
    var pan = Offset.zero;
    for (final (i, step) in steps.indexed) {
      clock += const Duration(milliseconds: 10);
      pan += step;
      tester.binding.handlePointerEvent(
        pad.panZoomUpdate(
          at,
          pan: pan,
          scale: 1 + (scale - 1) * (i + 1) / steps.length,
          timeStamp: clock,
        ),
      );
      await tester.pump();
    }
    clock += pause;
    tester.binding.handlePointerEvent(pad.panZoomEnd(timeStamp: clock));
    await tester.pump();
  }

  /// A swipe in ten steps.
  List<Offset> slow(Offset by) => List.filled(10, by / 10);

  testWidgets('fingers up scroll down, down scroll up; the cursor stays', (
    tester,
  ) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(tester, at, slow(const Offset(0, -300)));
    await tester.pumpAndSettle();
    final scrolled = down(s);
    expect(scrolled, greaterThan(5));
    expect(ws.cursor, 0);
    await swipe(tester, at, slow(const Offset(0, 300)));
    await tester.pumpAndSettle();
    expect(down(s), 0);
    expect(s.scrollX, 0);
  }, variant: desktop);

  testWidgets('a crooked vertical swipe doesn\'t scroll sideways', (
    tester,
  ) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(tester, at, slow(const Offset(-60, -300)));
    await tester.pumpAndSettle();
    expect(down(s), greaterThan(5));
    expect(s.scrollX, 0);
  }, variant: desktop);

  testWidgets('sideways with wrap off; nothing with wrap on', (tester) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(tester, at, slow(const Offset(-200, 20)));
    await tester.pumpAndSettle();
    expect(s.scrollX, closeTo(200, 0.01));
    expect(down(s), 0, reason: 'kept to the main direction');
    await swipe(tester, at, slow(const Offset(500, 0)));
    await tester.pumpAndSettle();
    expect(s.scrollX, 0, reason: 'not before the start');
  }, variant: desktop);

  testWidgets('with wrap on a sideways swipe does nothing', (tester) async {
    final s = await show(tester, wrap: true);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(tester, at, slow(const Offset(-200, 0)));
    await tester.pumpAndSettle();
    expect(s.scrollX, 0);
    expect(down(s), 0);
  }, variant: desktop);

  testWidgets('a diagonal swipe scrolls both ways', (tester) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(tester, at, slow(const Offset(-200, -200)));
    await tester.pumpAndSettle();
    expect(s.scrollX, closeTo(200, 0.01));
    expect(down(s), greaterThan(5));
  }, variant: desktop);

  testWidgets('a quick swipe glides on and slows; a slow one stops', (
    tester,
  ) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(
      tester,
      at,
      List.filled(5, const Offset(0, -40)),
      pause: Duration.zero,
    );
    final lifted = down(s);
    await tester.pump(const Duration(milliseconds: 100));
    final soon = down(s);
    expect(soon, greaterThan(lifted), reason: 'gliding');
    await tester.pumpAndSettle();
    final end = down(s);
    expect(end - soon, greaterThan(0));
    expect(
      end - soon,
      lessThan((soon - lifted) * 10),
      reason: 'it slows down and stops',
    );

    // Fingers held still before lifting: no glide.
    await swipe(
      tester,
      at,
      List.filled(5, const Offset(0, -40)),
      pause: const Duration(milliseconds: 200),
    );
    final held = down(s);
    await tester.pumpAndSettle();
    expect(down(s), held);
  }, variant: desktop);

  testWidgets('a click or a key stops the glide', (tester) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(
      tester,
      at,
      List.filled(5, const Offset(0, -40)),
      pause: Duration.zero,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    final stopped = down(s);
    await tester.pumpAndSettle();
    expect(down(s), stopped);

    await swipe(
      tester,
      at,
      List.filled(5, const Offset(0, -40)),
      pause: Duration.zero,
    );
    await tester.pump(const Duration(milliseconds: 50));
    final gesture = await tester.startGesture(
      at,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pump();
    final clicked = down(s);
    await tester.pumpAndSettle();
    expect(down(s), clicked);
  }, variant: desktop);

  testWidgets('a pinch zooms, snapping to a step; a small one is a scroll', (
    tester,
  ) async {
    final s = await show(tester);
    final at = tester.getCenter(find.byType(EditorView));
    await swipe(tester, at, List.filled(5, Offset.zero), scale: 1.4);
    await tester.pumpAndSettle();
    expect(s.zoom, 150, reason: '140% snaps to the nearest step');
    expect(
      (find.byKey(const Key('status')).evaluate().single.widget as Text).data,
      'Zoom 150%',
    );
    await swipe(tester, at, List.filled(5, Offset.zero), scale: 0.6);
    await tester.pumpAndSettle();
    expect(s.zoom, 90);

    // A scroll whose scale drifts a little doesn't zoom.
    await swipe(tester, at, slow(const Offset(0, -300)), scale: 1.05);
    await tester.pumpAndSettle();
    expect(s.zoom, 90);
    expect(down(s), greaterThan(5));
  }, variant: desktop);

  testWidgets('the second view scrolls with two fingers too', (tester) async {
    final s = await show(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final other = find.byKey(const Key('other-view'));
    expect(other, findsOneWidget);
    await swipe(
      tester,
      tester.getCenter(other),
      slow(const Offset(-100, -300)),
    );
    await tester.pumpAndSettle();
    expect(down(s), 0, reason: 'the edited view stays');
    // F6 edits there, with its scroll.
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
    expect(down(s), greaterThan(5));
    expect(s.scrollX, 0, reason: 'kept to the main direction');
  }, variant: desktop);
}
