// The tab strip on its own, in sizes the editor's tests don't reach.

import 'package:aued/src/tab_strip.dart';
import 'package:aued/src/touch.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _strip(double width, {int active = 0, int count = 3}) => MaterialApp(
  home: Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: width,
      child: TabStrip(
        tabs: [
          for (var i = 0; i < count; i++)
            TabInfo(id: i, name: 'a-rather-long-file-name-$i.txt'),
        ],
        active: active,
        tr: (key, [args = const {}]) => key,
        onSelect: (_) {},
        onClose: (_) {},
        onMove: (_, _) {},
        onNew: () {},
      ),
    ),
  ),
);

/// The tab list's scroll position.
ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(TabStrip),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

void main() {
  testWidgets('the mouse wheel moves the tabs sideways', (tester) async {
    await tester.pumpWidget(_strip(400, count: 20));
    await tester.pumpAndSettle();
    final position = _position(tester);
    expect(position.maxScrollExtent, greaterThan(1000));
    final at = tester.getCenter(find.byType(TabStrip));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);

    await tester.sendEventToBinding(mouse.hover(at));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(position.pixels, 120, reason: 'down: towards the last tabs');
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -500)));
    await tester.pump();
    expect(position.pixels, 0, reason: 'up, and no further than the first');
    // A sideways wheel still works as before.
    await tester.sendEventToBinding(mouse.scroll(const Offset(80, 0)));
    await tester.pump();
    expect(position.pixels, 80);
    // Past the end: nothing moves, so the wheel is left to others.
    position.jumpTo(position.maxScrollExtent);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(position.pixels, position.maxScrollExtent);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'a scroll bar along the bottom: always there with a mouse, dragged to '
    'move the tabs; on touch screens only while they move',
    (tester) async {
      await tester.pumpWidget(_strip(400, count: 20));
      await tester.pumpAndSettle();
      final bar = tester.widget<Scrollbar>(
        find.byKey(const Key('tab-scroll-bar')),
      );
      expect(bar.scrollbarOrientation, ScrollbarOrientation.bottom);
      expect(bar.thumbVisibility, !touchPlatform);
      if (touchPlatform) return;

      // Drag the thumb, which starts at the left end of the bottom edge.
      final strip = tester.getRect(find.byType(TabStrip));
      final position = _position(tester);
      final drag = await tester.startGesture(
        Offset(strip.left + 5, strip.bottom - 3),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveBy(const Offset(100, 0));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(100), reason: 'thumb > tabs');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('a strip narrower than its active tab shows the tab start', (
    tester,
  ) async {
    // As in Android's first frame, before the window has its width.
    Widget strip(double width) => _strip(width, active: 2);
    await tester.pumpWidget(strip(150));
    await tester.pumpAndSettle();
    final name = tester.getTopLeft(find.text('a-rather-long-file-name-2.txt'));
    expect(name.dx, inInclusiveRange(0, 40), reason: "the tab's start");
    await tester.pumpWidget(strip(800));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'fingers get a taller strip and full-size close buttons',
    (tester) async {
      final touch = touchPlatform;
      await tester.pumpWidget(_strip(800));
      await tester.pumpAndSettle();
      expect(TabStrip.height, touch ? 48 : 40);
      expect(tester.getSize(find.byType(TabStrip)).height, TabStrip.height);
      final close = tester.getSize(find.byKey(const Key('tab-close-0')));
      if (touch) {
        expect(close.width, greaterThanOrEqualTo(48));
        expect(close.height, greaterThanOrEqualTo(48));
      } else {
        expect(close.height, lessThan(48));
      }
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );
}
