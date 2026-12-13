// Marks on the scroll bar: search matches, the current one, the cursor.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/scroll_bar.dart';
import 'package:flutter/services.dart';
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

  Future<EditorViewState> show(WidgetTester tester, String text) async {
    ws.insert(text);
    ws.cursor = 0;
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pumpAndSettle();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  DocumentScrollBar bar(WidgetTester tester) =>
      tester.widget(find.byKey(const Key('scroll-bar')));

  Future<void> search(WidgetTester tester, String query) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('find-field')), query);
    await tester.pumpAndSettle();
  }

  /// 100 lines, with an x on lines 10, 50 and 90 (counted from 0).
  final text = [
    for (var i = 0; i < 100; i++) i % 40 == 10 ? 'line x $i' : 'line $i',
  ].join('\n');

  testWidgets('matches are marked at their lines, the current one too', (
    tester,
  ) async {
    await show(tester, text);
    expect(bar(tester).marks, isEmpty, reason: 'no search');
    await search(tester, 'x');
    expect(bar(tester).marks, [0.105, 0.505, 0.905]);
    expect(bar(tester).currentMark, 0.105);
    expect(find.byKey(const Key('scroll-marks')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(bar(tester).currentMark, 0.505);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(bar(tester).marks, isEmpty, reason: 'find closed');
    expect(bar(tester).currentMark, isNull);
  }, variant: desktop);

  testWidgets('the cursor\'s line is marked and moves with it', (tester) async {
    await show(tester, text);
    expect(bar(tester).cursorMark, 0.005);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(bar(tester).cursorMark, 0.995);
  }, variant: desktop);

  testWidgets('many matches give at most a mark per pixel', (tester) async {
    // 200000 lines, each with a match.
    final s = await show(tester, List.filled(200000, 'x').join('\n'));
    await search(tester, 'x');
    // A big document searches after a pause.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final marks = s.searchMarks;
    final track = tester.getSize(find.byKey(const Key('scroll-bar'))).height;
    expect(marks.length, lessThanOrEqualTo(track.round() + 1));
    expect(marks.length, greaterThan(track.round() ~/ 2));
    expect(marks.first, lessThan(0.01));
    expect(marks.last, greaterThan(0.99));
    for (var i = 1; i < marks.length; i++) {
      expect(marks[i], greaterThan(marks[i - 1]));
    }
  }, variant: desktop);
}
