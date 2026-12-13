// The tab strip on its own, in sizes the editor's tests don't reach.

import 'package:aued/src/tab_strip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a strip narrower than its active tab shows the tab start', (
    tester,
  ) async {
    // As in Android's first frame, before the window has its width.
    Widget strip(double width) => MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: TabStrip(
            tabs: [
              for (var i = 0; i < 3; i++)
                TabInfo(id: i, name: 'a-rather-long-file-name-$i.txt'),
            ],
            active: 2,
            tr: (key, [args = const {}]) => key,
            onSelect: (_) {},
            onClose: (_) {},
            onMove: (_, _) {},
            onNew: () {},
          ),
        ),
      ),
    );
    await tester.pumpWidget(strip(150));
    await tester.pumpAndSettle();
    final name = tester.getTopLeft(find.text('a-rather-long-file-name-2.txt'));
    expect(name.dx, inInclusiveRange(0, 40), reason: "the tab's start");
    await tester.pumpWidget(strip(800));
    await tester.pumpAndSettle();
  });
}
