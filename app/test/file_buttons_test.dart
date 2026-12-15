// The Open and Save buttons in the top bar, beside +: Open shows the file
// browser, Save saves as Ctrl+S does (asking for a name if untitled) and
// stands out while there are unsaved changes.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:aued/src/tab_strip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;
import 'ime_helper.dart';

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_file_buttons_')
          .resolveSymbolicLinksSync(),
    );
    File('${dir.path}/base.txt').writeAsStringSync('base');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<EditorViewState> show(WidgetTester tester) async {
    await tester.pumpWidget(
      EditorApp(
        workspace: ws,
        tr: (key, [args = const {}]) => lib.translate('en', key, args),
      ),
    );
    await tester.pump();
    return tester.state<EditorViewState>(find.byType(EditorView));
  }

  IconButton saveButton(WidgetTester tester) =>
      tester.widget<IconButton>(find.byKey(const Key('tab-save')));

  testWidgets('Open shows the file browser', (tester) async {
    final s = await show(tester);
    expect(s.browser, isNull);
    await tester.tap(find.byKey(const Key('tab-open')));
    await tester.pumpAndSettle();
    expect(s.browser?.mode, BrowserMode.open);
  });

  testWidgets('Save saves the file and stands out while unsaved', (
    tester,
  ) async {
    ws.open('${dir.path}/base.txt');
    ws.cursor = 4;
    final s = await show(tester);
    expect(saveButton(tester).isSelected, isFalse, reason: 'nothing to save');

    imeCommit(s, '!');
    await tester.pump();
    expect(saveButton(tester).isSelected, isTrue, reason: 'unsaved changes');

    await tester.tap(find.byKey(const Key('tab-save')));
    await tester.pumpAndSettle();
    expect(File('${dir.path}/base.txt').readAsStringSync(), 'base!');
    expect(ws.tabIsDirty(ws.activeTab), isFalse);
    expect(saveButton(tester).isSelected, isFalse);
    expect(s.browser, isNull);
  });

  testWidgets('Save on an untitled tab asks for a name', (tester) async {
    final s = await show(tester);
    await tester.tap(find.byKey(const Key('tab-save')));
    await tester.pumpAndSettle();
    expect(s.browser?.mode, BrowserMode.save);
  });

  testWidgets('the tooltips name the shortcuts', (tester) async {
    await show(tester);
    expect(
      tester.widget<IconButton>(find.byKey(const Key('tab-open'))).tooltip,
      'Open… (Ctrl+O)',
    );
    expect(saveButton(tester).tooltip, 'Save (Ctrl+S)');
  });

  testWidgets('the buttons are narrower on touch screens', (tester) async {
    await show(tester);
    for (final key in ['tab-open', 'tab-save', 'tab-list', 'tab-new']) {
      expect(tester.getSize(find.byKey(Key(key))).width, 40, reason: key);
    }
    expect(tester.getSize(find.byKey(const Key('menu'))).width, 40);
  });

  testWidgets('on desktops the buttons keep their size', (tester) async {
    await show(tester);
    expect(TabStrip.buttonStyle, isNull, reason: 'the theme decides');
    expect(find.byKey(const Key('tab-open')), findsOneWidget);
    expect(find.byKey(const Key('tab-save')), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
}
