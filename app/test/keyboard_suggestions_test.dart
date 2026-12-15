// View ▸ Keyboard suggestions (phones): the keyboard is asked for
// suggestions and corrections (which also lets it take voice), or not;
// the choice is saved, and the keyboard connects again to take it.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'ime_helper.dart';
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

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<EditorViewState> show(WidgetTester tester) async {
    ws.insert('uno');
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  /// What the editor last asked of the keyboard when it connected.
  Map<String, dynamic> config(WidgetTester tester) {
    final call = tester.testTextInput.log.lastWhere(
      (c) => c.method == 'TextInput.setClient',
    );
    return (call.arguments as List)[1] as Map<String, dynamic>;
  }

  testWidgets('on at first: suggestions and corrections', (tester) async {
    final s = await show(tester);
    expect(s.keyboardSuggestions, isTrue);
    expect(config(tester)['enableSuggestions'], isTrue);
    expect(config(tester)['autocorrect'], isTrue);
  });

  testWidgets('the menu turns them off and on, connecting again, saved', (
    tester,
  ) async {
    final s = await show(tester);
    await pickMenu(tester, 'menu-group-view', 'menu-keyboard-suggestions');
    await tester.pumpAndSettle();
    expect(s.keyboardSuggestions, isFalse);
    expect(saved['keyboard_suggestions'], 'off');
    expect(config(tester)['enableSuggestions'], isFalse);
    expect(config(tester)['autocorrect'], isFalse);

    // Typing still works on the new connection.
    ws.cursor = 3;
    imeCommit(s, '!');
    await tester.pump();
    expect(ws.text, 'uno!');
    await pickMenu(tester, 'menu-group-view', 'menu-keyboard-suggestions');
    await tester.pumpAndSettle();
    expect(saved['keyboard_suggestions'], 'on');
    expect(config(tester)['enableSuggestions'], isTrue);
  });

  testWidgets('saved off, the keyboard connects without them', (tester) async {
    saved['keyboard_suggestions'] = 'off';
    await show(tester);
    expect(config(tester)['enableSuggestions'], isFalse);
  });

  testWidgets(
    'desktops: no such setting, and their input method is left as it was',
    (tester) async {
      await show(tester);
      expect(config(tester)['enableSuggestions'], isFalse);
      await openMenu(tester, 'menu-group-view');
      expect(find.byKey(const Key('menu-keyboard-suggestions')), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
