// Help ▸ About aued, and the licenses of what aued uses.

import 'package:aued/src/about.dart';
import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'menu_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  String? clipboard;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    clipboard = null;
  });
  tearDown(() => ws.dispose());

  Future<void> show(WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pumpAndSettle();
    await pickMenu(tester, 'menu-group-help', 'menu-about');
  }

  test('the version is the library\'s, as in Cargo.toml', () {
    expect(lib.version(), matches(RegExp(r'^\d+\.\d+\.\d+$')));
  });

  test('the built-in libraries come with their licenses', () {
    final names = [for (final (name, _) in lib.licenses()) name];
    expect(names, containsAll(['ropey', 'unicode-normalization', 'age']));
    for (final (name, text) in lib.licenses()) {
      expect(
        text,
        anyOf(
          contains('Permission'),
          contains('Apache License'),
          contains('Redistribution'),
        ),
        reason: name,
      );
    }
  });

  testWidgets('About shows the name, version, author and license', (
    tester,
  ) async {
    await show(tester);
    expect(find.byKey(const Key('about-dialog')), findsOneWidget);
    expect(find.text('aued — Aurlen Editor'), findsOneWidget);
    expect(find.text('Version ${lib.version()}'), findsOneWidget);
    expect(
      find.text('Copyright 2026 Enrique Israel Aguilar Avila'),
      findsOneWidget,
    );
    expect(
      find.text('Licensed under the Apache License, Version 2.0.'),
      findsOneWidget,
    );
    expect(find.text(repository), findsOneWidget);

    await tester.tap(find.byKey(const Key('about-copy-link')));
    await tester.pumpAndSettle();
    expect(clipboard, repository);
    expect(find.text('Link copied'), findsOneWidget);

    await tester.tap(find.byKey(const Key('about-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('about-dialog')), findsNothing);
  });

  testWidgets('Licenses lists the Rust libraries too', (tester) async {
    registerLicenses(lib);
    await show(tester);
    await tester.tap(find.byKey(const Key('about-licenses')));
    await tester.pumpAndSettle();
    expect(find.byType(LicensePage), findsOneWidget);
    // The page reads the licenses in the background.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpAndSettle();
    // In alphabetical order, so near the top.
    expect(find.text('age'), findsOneWidget);
  });
}
