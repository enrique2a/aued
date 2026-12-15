// The line numbers' column: narrower on phones, and View ▸ Line numbers
// hides it (saved), the text then starting at the edge.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

const double charW = 15;
const double rowH = 21;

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

  Future<EditorViewState> show(WidgetTester tester, String text) async {
    ws.insert(text);
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  // A hundred lines: three digits.
  final hundred = [for (var i = 1; i <= 100; i++) 'line $i'].join('\n');

  testWidgets(
    'phones have a narrower column, with smaller numbers',
    (tester) async {
      final s = await show(tester, hundred);
      final phone = defaultTargetPlatform == TargetPlatform.android;
      // Space left, three digits, space before the text.
      expect(s.textLeft, phone ? 4 + 3 * charW * 0.85 + 6 : 8 + 3 * charW + 12);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('View ▸ Line numbers hides them, saved; a tap still lands '
      'on its character', (tester) async {
    final s = await show(tester, 'hola mundo');
    expect(s.lineNumbers, isTrue);
    await pickMenu(tester, 'menu-group-view', 'menu-line-numbers');
    expect(s.lineNumbers, isFalse);
    expect(saved['line_numbers'], 'off');
    expect(s.textLeft, 4);

    await tester.tapAt(
      Offset(s.textLeft + 5 * charW + 2, TabStrip.height + rowH / 2),
    );
    await tester.pumpAndSettle();
    expect(ws.cursor, 5);

    await pickMenu(tester, 'menu-group-view', 'menu-line-numbers');
    expect(saved['line_numbers'], 'on');
    expect(s.textLeft, greaterThan(4));
  });

  testWidgets('a saved choice is kept', (tester) async {
    saved['line_numbers'] = 'off';
    final s = await show(tester, 'uno');
    expect(s.lineNumbers, isFalse);
    expect(s.textLeft, 4);
  });

  testWidgets('the other view of a split follows the choice', (tester) async {
    saved['line_numbers'] = 'off';
    await show(tester, 'uno\ndos');
    await pickMenu(tester, 'menu-group-view', 'menu-split-down');
    final other = find.byKey(const Key('other-view'));
    // A tap 1 column in on its second row: after "d".
    await tester.tapAt(
      tester.getTopLeft(other) + const Offset(4 + charW + 2, rowH + rowH / 2),
    );
    await tester.pumpAndSettle();
    expect((ws.focusedView, ws.cursor), (0, 5));
  });
}
