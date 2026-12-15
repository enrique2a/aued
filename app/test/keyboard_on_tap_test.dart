// View ▸ Keyboard on tap (phones): off, a tap only moves the cursor and
// the keyboard comes when asked for (⌨, or Show keyboard after a long
// press); a locked tab never brings it up on a tap.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/tab_strip.dart';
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

  Offset at(EditorViewState s, int col) =>
      Offset(s.textLeft + col * charW + 2, TabStrip.height + rowH / 2);

  Future<void> hideKeyboard(WidgetTester tester) async {
    tester.testTextInput.hide();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
  }

  testWidgets('on at first: a tap brings the keyboard back', (tester) async {
    final s = await show(tester, 'hola mundo');
    expect(s.keyboardOnTap, isTrue);
    await hideKeyboard(tester);
    await tester.tapAt(at(s, 5));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('off: a tap moves the cursor only; ⌨ and Show keyboard bring '
      'it up', (tester) async {
    final s = await show(tester, 'hola mundo');
    await pickMenu(tester, 'menu-group-view', 'menu-keyboard-on-tap');
    expect(s.keyboardOnTap, isFalse);
    expect(saved['keyboard_on_tap'], 'off');
    await hideKeyboard(tester);

    await tester.tapAt(at(s, 5));
    await tester.pumpAndSettle();
    expect(ws.cursor, 5);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.longPressAt(at(s, 2));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('context-show-keyboard')));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);

    await hideKeyboard(tester);
    await tester.tap(find.byKey(const Key('bar:keybar-keyboard')));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('saved off, the app starts without the keyboard', (tester) async {
    saved['keyboard_on_tap'] = 'off';
    final s = await show(tester, 'uno');
    expect(s.keyboardOnTap, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('a locked tab never brings it up on a tap', (tester) async {
    ws.setTabReadOnly(0, true);
    final s = await show(tester, 'hola');
    await hideKeyboard(tester);
    await tester.tapAt(at(s, 2));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byKey(const Key('bar:keybar-keyboard')));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue, reason: '⌨ still does');
  });

  testWidgets('desktops have no such setting', (tester) async {
    await show(tester, 'uno');
    await openMenu(tester, 'menu-group-view');
    expect(find.byKey(const Key('menu-keyboard-on-tap')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
