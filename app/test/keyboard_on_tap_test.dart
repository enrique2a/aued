// View ▸ Keyboard on tap (phones): off, a tap only moves the cursor and
// the keyboard comes when asked for (⌨, or Show keyboard after a long
// press); a locked tab never brings it up on a tap.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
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

  testWidgets('the long-press menu has the same setting, with its check '
      'mark', (tester) async {
    final s = await show(tester, 'hola mundo');
    Future<CheckedPopupMenuItem<void Function()>> menuEntry() async {
      await tester.longPressAt(at(s, 2));
      await tester.pumpAndSettle();
      return tester.widget<CheckedPopupMenuItem<void Function()>>(
        find.byKey(const Key('context-keyboard-on-tap')),
      );
    }

    expect((await menuEntry()).checked, isTrue);
    await tester.tap(find.byKey(const Key('context-keyboard-on-tap')));
    await tester.pumpAndSettle();
    expect(s.keyboardOnTap, isFalse);
    expect(saved['keyboard_on_tap'], 'off', reason: 'saved, as from View');

    expect((await menuEntry()).checked, isFalse);
    await tester.tapAt(const Offset(1, 1)); // closes the menu
    await tester.pumpAndSettle();

    // View ▸ Keyboard on tap turns it back on, and the menu follows.
    await pickMenu(tester, 'menu-group-view', 'menu-keyboard-on-tap');
    expect(s.keyboardOnTap, isTrue);
    expect((await menuEntry()).checked, isTrue);
  });

  testWidgets('Show keyboard while it is down, Hide keyboard while it is up', (
    tester,
  ) async {
    final s = await show(tester, 'hola mundo');
    addTearDown(tester.view.resetViewInsets);

    // Down: the menu offers to show it.
    await hideKeyboard(tester);
    await tester.longPressAt(at(s, 2));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-hide-keyboard')), findsNothing);
    await tester.tap(find.byKey(const Key('context-show-keyboard')));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);

    // Up (it takes room at the bottom): the menu offers to hide it.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tester.longPressAt(at(s, 2));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-show-keyboard')), findsNothing);
    await tester.tap(find.byKey(const Key('context-hide-keyboard')));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('desktops have no such setting', (tester) async {
    final s = await show(tester, 'uno');
    // Below the menu bar and the tabs, on the first line.
    final top = tester.getBottomLeft(find.byKey(const Key('tab-strip-bar')));
    final g = await tester.startGesture(
      Offset(s.textLeft + 2, top.dy + rowH / 2),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('context-undo')), findsOneWidget);
    for (final key in [
      'context-keyboard-on-tap',
      'context-show-keyboard',
      'context-hide-keyboard',
    ]) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await openMenu(tester, 'menu-group-view');
    expect(find.byKey(const Key('menu-keyboard-on-tap')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
