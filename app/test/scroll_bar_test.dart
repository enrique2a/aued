// The scroll bar at the right of the text, with the real library: always
// there with a mouse (a Linux desktop here), fading on touch screens
// (Android, the tests' default).

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/scroll_bar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);
  final thumb = find.byKey(const Key('scroll-thumb'));
  final label = find.byKey(const Key('scroll-label'));

  Future<EditorViewState> show(WidgetTester tester, int lines) async {
    ws.insert(List.generate(lines, (i) => 'line $i').join('\n'));
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  DocumentScrollBarState bar(WidgetTester tester) =>
      tester.state(find.byType(DocumentScrollBar));

  testWidgets('a short document has no thumb', (tester) async {
    await show(tester, 5);
    expect(find.byType(DocumentScrollBar), findsOneWidget);
    expect(thumb, findsNothing);
  }, variant: desktop);

  testWidgets('dragging the thumb scrolls, with the line beside it, and '
      'leaves the cursor', (tester) async {
    final s = await show(tester, 1000);
    final start = tester.getCenter(thumb);
    expect(tester.getTopLeft(thumb).dy, lessThan(start.dy));
    expect(tester.getSize(thumb).height, greaterThanOrEqualTo(32));

    final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(0, 200));
    await tester.pump();
    expect(s.topLine, greaterThan(300));
    expect(label, findsOneWidget);
    expect(
      tester
          .widget<Text>(find.descendant(of: label, matching: find.byType(Text)))
          .data,
      'Line ${s.topLine + 1} of 1,000',
    );
    await g.moveBy(const Offset(0, 2000));
    await tester.pump();
    expect(s.visibleLines().last, 999, reason: 'at the end');
    await g.up();
    await tester.pump();
    expect(label, findsNothing);
    expect(ws.cursor, 0);

    // And back to the start.
    final g2 = await tester.startGesture(
      tester.getCenter(thumb),
      kind: PointerDeviceKind.mouse,
    );
    await g2.moveBy(const Offset(0, -5000));
    await g2.up();
    await tester.pump();
    expect((s.topLine, s.topOffset), (0, 0.0));
  }, variant: desktop);

  testWidgets('pressing the track moves a screen, repeating while held', (
    tester,
  ) async {
    final s = await show(tester, 1000);
    final rows = s.visibleLines().length;
    final below = Offset(tester.getCenter(thumb).dx, 500);
    final g = await tester.startGesture(below, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(s.topLine, inInclusiveRange(rows - 3, rows));
    await tester.pump(const Duration(milliseconds: 600));
    expect(s.topLine, greaterThan(2 * rows), reason: 'repeats');
    await g.up();
    final top = s.topLine;
    await tester.pump(const Duration(seconds: 1));
    expect(s.topLine, top, reason: 'stops when let go');
  }, variant: desktop);

  testWidgets('a huge document keeps a thumb that can be grabbed', (
    tester,
  ) async {
    await show(tester, 200000);
    expect(tester.getSize(thumb).height, 32);
  }, variant: desktop);

  testWidgets('on touch the bar shows while scrolling, then fades', (
    tester,
  ) async {
    final s = await show(tester, 1000);
    expect(bar(tester).shown, isFalse);
    await tester.dragFrom(
      const Offset(300, 400),
      const Offset(0, -200),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump();
    expect(bar(tester).shown, isTrue);
    expect(tester.getSize(thumb).height, greaterThanOrEqualTo(48));

    // Its thumb takes a finger.
    final top = s.topLine;
    final g = await tester.startGesture(
      tester.getCenter(thumb) - const Offset(20, 0),
      kind: PointerDeviceKind.touch,
    );
    await g.moveBy(const Offset(0, 150));
    await g.up();
    await tester.pump();
    expect(s.topLine, greaterThan(top + 100));

    await tester.pump(const Duration(seconds: 2));
    expect(bar(tester).shown, isFalse);
  });
}
