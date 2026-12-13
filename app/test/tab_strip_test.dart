// The tab strip on its own, in sizes the editor's tests don't reach.

import 'package:aued/src/tab_strip.dart';
import 'package:aued/src/touch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _strip(double width, {int active = 0}) => MaterialApp(
  home: Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: width,
      child: TabStrip(
        tabs: [
          for (var i = 0; i < 3; i++)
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

void main() {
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
