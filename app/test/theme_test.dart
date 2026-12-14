// View ▸ Theme: System, Light and Dark, saved as `theme`.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/preferences.dart';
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

  Future<void> show(WidgetTester tester) async {
    ws.insert('uno');
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
        preferences: Preferences.memory(saved),
      ),
    );
    await tester.pumpAndSettle();
  }

  Brightness brightness(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(EditorView))).brightness;

  Color caret(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(EditorView))).colorScheme.onSurface;

  testWidgets('Light and Dark change the theme at once, and are saved', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await show(tester);
    expect(brightness(tester), Brightness.light);
    final light = caret(tester);

    await pickMenu(tester, 'menu-group-view', 'theme-dark', ['menu-theme']);
    expect(brightness(tester), Brightness.dark);
    expect(saved['theme'], 'dark');
    expect(caret(tester), isNot(light), reason: 'the text follows');

    await pickMenu(tester, 'menu-group-view', 'theme-light', ['menu-theme']);
    expect(brightness(tester), Brightness.light);
    expect(saved['theme'], 'light');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('System follows the platform', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    saved['theme'] = 'light';
    await show(tester);
    expect(brightness(tester), Brightness.light, reason: 'the saved choice');

    await pickMenu(tester, 'menu-group-view', 'theme-system', ['menu-theme']);
    expect(saved['theme'], 'system');
    expect(brightness(tester), Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(brightness(tester), Brightness.light);
  });

  testWidgets('a saved Dark is used on start', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    saved['theme'] = 'dark';
    await show(tester);
    expect(brightness(tester), Brightness.dark);
  });
}
