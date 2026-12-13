// Help, changing the language and the ⋮ menu, with the real library.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/help_dialog.dart';
import 'package:aued/src/touch.dart';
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

  /// The app with a language choice that records what was saved, and
  /// fails to save when `saveError` is set; nothing touches the real
  /// settings file.
  Future<(EditorViewState, List<String>)> show(
    WidgetTester tester, {
    String? saveError,
  }) async {
    final saved = <String>[];
    var lang = 'en';
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => EditorApp(
          workspace: ws,
          tr: (key, [args = const {}]) => lib.translate(lang, key, args),
          lang: lang,
          languageChoice: LanguageChoice(
            languages: lib.languages(),
            translate: lib.translate,
            choose: (code) {
              setState(() => lang = code);
              saved.add(code);
              return saveError;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    return (tester.state<EditorViewState>(find.byType(EditorView)), saved);
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool ctrl = false,
  }) async {
    if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  final help = find.byKey(const Key('help-dialog'));

  test('every help line, in every language, has keys and a description', () {
    for (final (code, _) in lib.languages()) {
      final entries = helpEntries(lib.translate(code, 'help-text-app'));
      expect(entries.length, 29, reason: code);
      for (final (keys, what) in entries) {
        expect(keys, isNotEmpty, reason: '$code: $what');
        expect(what, isNotEmpty, reason: '$code: $keys');
      }
    }
  });

  testWidgets('F10 and Ctrl+H show help; Esc and Close close it', (
    tester,
  ) async {
    await show(tester);
    expect(find.text('F10/Ctrl+H help'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.f10);
    expect(help, findsOneWidget);
    expect(find.text('Ctrl+T'), findsOneWidget);
    expect(find.text('New tab'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);
    expect(help, findsNothing);

    await press(tester, LogicalKeyboardKey.keyH, ctrl: true);
    expect(help, findsOneWidget);
    await tester.tap(find.byKey(const Key('help-close')));
    await tester.pumpAndSettle();
    expect(help, findsNothing);

    // The text has the keys again.
    await press(tester, LogicalKeyboardKey.enter);
    expect(ws.text, '\n');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('picking a language changes the whole app at once and keeps '
      'the tabs', (tester) async {
    ws.insert('hola');
    ws.newTab();
    final (_, saved) = await show(tester);
    await press(tester, LogicalKeyboardKey.f10);
    expect(find.text('Help'), findsOneWidget);

    await tester.tap(find.byKey(const Key('lang-es')));
    await tester.pumpAndSettle();
    expect(saved, ['es']);
    expect(find.text('Ayuda'), findsOneWidget);
    expect(find.text('Pestaña nueva'), findsOneWidget);
    expect(find.text('Cerrar'), findsOneWidget, reason: "Material's own");
    await tester.tap(find.byKey(const Key('help-close')));
    await tester.pumpAndSettle();
    expect(find.text('F10/Ctrl+H ayuda'), findsOneWidget);
    expect(ws.tabCount, 2);

    await press(tester, LogicalKeyboardKey.f10);
    await tester.tap(find.byKey(const Key('lang-zh-CN')));
    await tester.pumpAndSettle();
    expect(find.text('帮助'), findsOneWidget);
    expect(find.text('新建标签页'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a language that could not be saved says so', (tester) async {
    await show(tester, saveError: 'no se pudo');
    await press(tester, LogicalKeyboardKey.f10);
    await tester.tap(find.byKey(const Key('lang-es')));
    await tester.pumpAndSettle();
    expect(find.text('no se pudo'), findsOneWidget);
    expect(find.text('Ayuda'), findsOneWidget, reason: 'changed anyway');
  });

  testWidgets(
    'phones show no help hint and no keys in the menu',
    (tester) async {
      await show(tester);
      final touch = touchPlatform;
      expect(
        find.byKey(const Key('help-hint')),
        touch ? findsNothing : findsOne,
      );
      await tester.tap(find.byKey(const Key('menu')));
      await tester.pumpAndSettle();
      expect(find.text('Help'), findsOneWidget);
      expect(find.text('Ctrl+T'), touch ? findsNothing : findsOneWidget);
      expect(find.text('F10'), touch ? findsNothing : findsOneWidget);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('the ⋮ menu runs the commands', (tester) async {
    ws.insert('uno\ndos\ntres');
    final (s, _) = await show(tester);
    Future<void> pick(String key) async {
      await tester.tap(find.byKey(const Key('menu')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    await pick('menu-find');
    expect(s.search, isNotNull);
    await press(tester, LogicalKeyboardKey.escape);
    await pick('menu-replace');
    expect(find.byKey(const Key('replace-field')), findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);

    await pick('menu-goto');
    expect(find.byKey(const Key('goto-dialog')), findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);

    await pick('menu-read-only');
    expect(ws.tabReadOnly(0), isTrue);
    await tester.tap(find.byKey(const Key('menu')));
    await tester.pumpAndSettle();
    final item = tester.widget<CheckedPopupMenuItem<void Function()>>(
      find.byKey(const Key('menu-read-only')),
    );
    expect(item.checked, isTrue);
    await tester.tap(find.byKey(const Key('menu-read-only')));
    await tester.pumpAndSettle();
    expect(ws.tabReadOnly(0), isFalse);

    await pick('menu-help');
    expect(help, findsOneWidget);
  });

  testWidgets('a text command from the menu closes the file browser', (
    tester,
  ) async {
    final (s, _) = await show(tester);
    await press(tester, LogicalKeyboardKey.keyO, ctrl: true);
    expect(s.browser, isNotNull);
    await tester.tap(find.byKey(const Key('menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('menu-find')));
    await tester.pumpAndSettle();
    expect(s.browser, isNull);
    expect(s.search, isNotNull);
  });
}
