// The cursor's line: a soft background and a bold line number.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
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

  final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

  Future<EditorViewState> show(WidgetTester tester) async {
    ws.insert('uno\ndos\ntres');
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

  /// The text's painting: the CustomPaint with the editor's painter.
  RenderObject text(WidgetTester tester) => tester.renderObject(
    find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_EditorPainter',
    ),
  );

  /// A rect painted in `color` starting `rows` rows down.
  PaintPattern bandAt(EditorViewState s, Color color, int rows) {
    final rowH = s.textStyle.fontSize! * s.textStyle.height!;
    return paints..rect(
      color: color,
      rect: Rect.fromLTWH(
        s.textLeft,
        rows * rowH,
        // The text's width, to the vertical scroll bar.
        800 - s.textLeft - 12,
        rowH,
      ),
    );
  }

  testWidgets('the cursor\'s line has a background, and it follows the '
      'cursor', (tester) async {
    final s = await show(tester);
    final color = s.lineHighlightColor!;
    expect(color.a, greaterThan(0));
    expect(text(tester), bandAt(s, color, 0));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(text(tester), bandAt(s, color, 2));
    expect(text(tester), isNot(bandAt(s, color, 0)));
  }, variant: desktop);

  testWidgets('it is fainter while typing in the find bar', (tester) async {
    final s = await show(tester);
    final focused = s.lineHighlightColor!;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final faint = s.lineHighlightColor!;
    expect(faint.a, lessThan(focused.a));
    expect(faint.a, greaterThan(0));
    expect(text(tester), bandAt(s, faint, 0));
  }, variant: desktop);

  testWidgets('View ▸ Highlight current line turns it off, saved', (
    tester,
  ) async {
    final s = await show(tester);
    final color = s.lineHighlightColor!;
    await pickMenu(tester, 'menu-group-view', 'menu-line-highlight');
    expect(s.lineHighlightColor, isNull);
    expect(saved['line_highlight'], 'off');
    expect(text(tester), isNot(bandAt(s, color, 0)));

    await pickMenu(tester, 'menu-group-view', 'menu-line-highlight');
    expect(s.lineHighlightColor, color);
    expect(saved['line_highlight'], 'on');
  }, variant: desktop);

  testWidgets('a saved off stays off', (tester) async {
    saved['line_highlight'] = 'off';
    final s = await show(tester);
    expect(s.lineHighlightColor, isNull);
  });

  testWidgets('the selection is painted over it', (tester) async {
    final s = await show(tester);
    final color = s.lineHighlightColor!;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    // The selected "u": its glyph's box in the test font, after the band.
    expect(
      text(tester),
      paints
        ..rect(color: color)
        ..rect(rect: Rect.fromLTRB(s.textLeft, 4.5, s.textLeft + 15, 19.5)),
    );
  }, variant: desktop);
}
