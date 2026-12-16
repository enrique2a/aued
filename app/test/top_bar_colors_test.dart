// The top bar's colors, in light and dark: the same as the key bar's, a
// thin line along its bottom where the text starts, and the active tab
// a tone between the bar and the page.

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  for (final dark in [false, true]) {
    testWidgets(
      'the top bar stands apart from the text (${dark ? 'dark' : 'light'})',
      (tester) async {
        await tester.pumpWidget(
          EditorApp(
            workspace: ws,
            tr: (key, [args = const {}]) => lib.translate('en', key, args),
            preferences: Preferences.memory({
              'theme': dark ? 'dark' : 'light',
              'key_bar': 'on',
            }),
          ),
        );
        await tester.pump();
        final scheme = Theme.of(
          tester.element(find.byKey(const Key('tab-strip-bar'))),
        ).colorScheme;
        expect(scheme.brightness, dark ? Brightness.dark : Brightness.light);

        final bar = tester.widget<Material>(
          find.byKey(const Key('tab-strip-bar')),
        );
        final keyBar = tester.widget<Material>(
          find.byKey(const Key('key-bar')),
        );
        expect(bar.color, keyBar.color, reason: 'one color for both bars');
        expect(bar.color, isNot(scheme.surface), reason: 'not the page');
        expect(
          (bar.shape! as Border).bottom,
          BorderSide(color: scheme.outlineVariant),
          reason: 'a line where the text starts',
        );

        final tab = tester.widget<Material>(find.byKey(const Key('tab-0')));
        expect(tab.color, isNot(bar.color));
        expect(
          tab.color,
          isNot(scheme.surface),
          reason: 'softer than the page',
        );
      },
    );
  }
}
