// The floating edit panel: Move, Select and Edit buttons for fingers.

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
  String? clipboard;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    // These tests are about the panel: on, and without the key bar,
    // which phones start with instead.
    saved = {'edit_panel': 'on', 'key_bar': 'off'};
    clipboard = null;
  });
  tearDown(() => ws.dispose());

  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate('en', key, args);

  Future<void> show(WidgetTester tester, String text, {int cursor = 0}) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboard = (call.arguments as Map)['text'] as String?;
          case 'Clipboard.getData':
            return clipboard == null ? null : {'text': clipboard};
        }
        return null;
      },
    );
    ws.insert(text);
    ws.cursor = cursor;
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, {int section = 0}) async {
    await tap(tester, 'panel-button');
    await tap(tester, 'panel-section-$section');
  }

  bool enabled(WidgetTester tester, String id) =>
      tester
          .widget<InkWell>(
            find.descendant(
              of: find.byKey(Key('panel:$id')),
              matching: find.byType(InkWell),
            ),
          )
          .onTap !=
      null;

  testWidgets('Move: the buttons move the cursor and the editor keeps the '
      'focus', (tester) async {
    await show(tester, 'uno dos\ntres');
    final focus = FocusManager.instance.primaryFocus;
    expect(focus, isNotNull);
    expect(find.byKey(const Key('edit-panel')), findsNothing);
    await open(tester);
    expect(find.byKey(const Key('edit-panel')), findsOneWidget);

    await tap(tester, 'panel:panel-right');
    expect(ws.cursor, 1);
    await tap(tester, 'panel:panel-word-right');
    expect(ws.cursor, 4, reason: 'the next word');
    await tap(tester, 'panel:panel-down');
    expect(ws.cursorLineCol, (1, 4));
    await tap(tester, 'panel:panel-line-start');
    expect(ws.cursorLineCol, (1, 0));
    await tap(tester, 'panel:panel-document-end');
    expect(ws.cursor, ws.lengthChars);
    await tap(tester, 'panel:panel-document-start');
    expect(ws.cursor, 0);
    expect(FocusManager.instance.primaryFocus, same(focus));

    await tap(tester, 'panel-close');
    expect(find.byKey(const Key('edit-panel')), findsNothing);
    expect(find.byKey(const Key('panel-button')), findsOneWidget);
  });

  testWidgets('an arrow repeats while held, as a key does', (tester) async {
    await show(tester, 'a' * 40);
    await open(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('panel:panel-right'))),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(ws.cursor, 1, reason: 'once at once');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 130));
    final held = ws.cursor;
    expect(held, greaterThan(2));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ws.cursor, held, reason: 'stops when let go');
  });

  testWidgets('Select and Edit: mark, copy, cut, paste, delete, undo', (
    tester,
  ) async {
    await show(tester, 'uno dos');
    await open(tester, section: 2);
    // Copy with no selection takes the cursor's word; Cut waits for one.
    expect(enabled(tester, 'context-copy'), isTrue);
    expect(enabled(tester, 'context-cut'), isFalse);
    expect(enabled(tester, 'context-undo'), isTrue);

    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:panel-mark');
    expect(ws.mark, 0);
    await tap(tester, 'panel-section-0');
    await tap(tester, 'panel:panel-word-right');
    await tap(tester, 'panel-section-2');
    expect(enabled(tester, 'context-copy'), isTrue);
    await tap(tester, 'panel:context-copy');
    expect(clipboard, 'uno ', reason: 'to the next word');

    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:context-select-word');
    await tap(tester, 'panel-section-2');
    await tap(tester, 'panel:context-cut');
    expect(ws.text, 'uno ');
    await tap(tester, 'panel:context-paste');
    await tester.pumpAndSettle();
    expect(ws.text, 'uno dos');
    ws.cursor = 0;
    await tap(tester, 'panel:panel-delete');
    expect(ws.text, 'no dos');
    await tap(tester, 'panel:context-undo');
    expect(ws.text, 'uno dos');

    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:panel-copy-line');
    expect(clipboard, 'uno dos', reason: 'as Alt+L, without its break');

    // From the cursor to the start or the end.
    ws.cursor = 0;
    await tap(tester, 'panel-section-0');
    await tap(tester, 'panel-section-1');
    expect(enabled(tester, 'context-select-to-start'), isFalse);
    ws.cursor = 4;
    await tap(tester, 'panel-section-0');
    await tap(tester, 'panel-section-1');
    await tap(tester, 'panel:context-select-to-end');
    expect(ws.selectedText, 'dos');
    await tap(tester, 'panel:context-select-to-start');
    expect(ws.selectedText, 'uno ');
    expect(ws.cursor, 4);
  });

  testWidgets('the panel is dragged by its handle', (tester) async {
    await show(tester, 'uno');
    await open(tester);
    final before = tester.getTopLeft(find.byKey(const Key('edit-panel')));
    await tester.drag(
      find.byKey(const Key('panel-handle')),
      const Offset(100, 80),
    );
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(find.byKey(const Key('edit-panel')));
    // Less the slop the drag spends before it starts.
    expect(after.dx - before.dx, inInclusiveRange(70, 100));
    expect(after.dy - before.dy, inInclusiveRange(50, 80));
  });

  testWidgets(
    'phones and desktops start without it (phones have the key bar); '
    'the menu turns it on and off, saved',
    (tester) async {
      saved.remove('edit_panel');
      await show(tester, 'uno');
      final button = find.byKey(const Key('panel-button'));
      expect(button, findsNothing);
      await pickMenu(tester, 'menu-group-view', 'menu-edit-panel');
      expect(button, findsOneWidget);
      expect(saved['edit_panel'], 'on');
      await pickMenu(tester, 'menu-group-view', 'menu-edit-panel');
      expect(button, findsNothing);
      expect(saved['edit_panel'], 'off');
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  testWidgets('a saved choice wins over the platform default', (tester) async {
    await show(tester, 'uno'); // saved on
    expect(find.byKey(const Key('panel-button')), findsOneWidget);
  });

  testWidgets('the panel stays open and where it was dragged, next time '
      'too', (tester) async {
    await show(tester, 'uno');
    await open(tester);
    expect(saved['edit_panel_open'], 'on');
    await tester.drag(
      find.byKey(const Key('panel-handle')),
      const Offset(100, 80),
    );
    await tester.pumpAndSettle();
    final at = tester.getTopLeft(find.byKey(const Key('edit-panel')));
    expect(saved['edit_panel_pos'], isNotNull);

    // A new start, with the same settings.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: tr, preferences: Preferences.memory(saved)),
    );
    await tester.pumpAndSettle();
    final panel = find.byKey(const Key('edit-panel'));
    expect(panel, findsOneWidget);
    expect(tester.getTopLeft(panel).dx, closeTo(at.dx, 1));
    expect(tester.getTopLeft(panel).dy, closeTo(at.dy, 1));

    await tap(tester, 'panel-close');
    expect(saved['edit_panel_open'], 'off');
  });

  testWidgets('a bad saved place is the corner', (tester) async {
    saved['edit_panel_open'] = 'on';
    saved['edit_panel_pos'] = 'here';
    await show(tester, 'uno');
    expect(find.byKey(const Key('edit-panel')), findsOneWidget);
  });

  testWidgets('on a desktop the panel turns Keyboard space on and off, at '
      'the last size chosen', (tester) async {
    saved['edit_panel'] = 'on';
    await show(tester, 'uno');
    await tap(tester, 'panel-button');
    final band = find.byKey(const Key('keyboard-space'));
    final height = tester.getSize(find.byType(Scaffold)).height;
    expect(band, findsNothing);

    await tap(tester, 'panel-keyboard-space');
    expect(saved['keyboard_space'], '33', reason: 'a third at first');
    expect(tester.getSize(band).height, closeTo(height * 0.33, 0.5));
    expect(
      find.byKey(const Key('edit-panel')),
      findsOneWidget,
      reason: 'the panel stays, above the band',
    );
    expect(
      tester.getBottomLeft(find.byKey(const Key('edit-panel'))).dy,
      lessThan(height * 0.67),
    );
    await tap(tester, 'panel-keyboard-space');
    expect(saved['keyboard_space'], '0');
    expect(band, findsNothing);

    // A size from the menu is the one the button uses next.
    await pickMenu(tester, 'menu-group-view', 'keyboard-space-50', [
      'menu-keyboard-space',
    ]);
    await tap(tester, 'panel-keyboard-space');
    expect(band, findsNothing);
    await tap(tester, 'panel-keyboard-space');
    expect(saved['keyboard_space'], '50');

    // A tap on the band hides it; the button brings it back.
    await tester.tap(band);
    await tester.pumpAndSettle();
    expect(band, findsNothing);
    await tap(tester, 'panel-keyboard-space');
    expect(band, findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('phones have no Keyboard space button', (tester) async {
    await show(tester, 'uno');
    await open(tester);
    expect(find.byKey(const Key('panel-keyboard-space')), findsNothing);
  });

  testWidgets('over remote desktop a desktop starts with the panel, unless '
      'the menu turned it off', (tester) async {
    Future<void> start() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        EditorApp(
          workspace: ws,
          tr: tr,
          preferences: Preferences.memory(saved),
          remoteSession: true,
        ),
      );
      await tester.pumpAndSettle();
    }

    await start();
    expect(find.byKey(const Key('panel-button')), findsOneWidget);
    saved['edit_panel'] = 'off';
    await start();
    expect(find.byKey(const Key('panel-button')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  group('where it is', () {
    final button = find.byKey(const Key('panel-button'));
    final panel = find.byKey(const Key('edit-panel'));
    final text = find.byKey(const Key('scroll-bar'));

    /// The text area's top left: below the tab strip.
    Offset areaTopLeft(WidgetTester tester) =>
        Offset(0, tester.getTopLeft(text).dy);

    testWidgets('it starts near the top left: 5 lines down, 120 px in, and '
        'the panel opens in the button\'s place', (tester) async {
      await show(tester, 'uno');
      final s = tester.state<EditorViewState>(find.byType(EditorView));
      final rowH = s.textStyle.fontSize! * s.textStyle.height!;
      final origin = areaTopLeft(tester);
      final at = tester.getTopLeft(button) - origin;
      expect(at.dx, closeTo(120, 1));
      expect(at.dy, closeTo(5 * rowH, 2));
      await tap(tester, 'panel-button');
      expect(tester.getTopLeft(panel) - origin, at);
    });

    testWidgets('the button is dragged too, and the panel follows it', (
      tester,
    ) async {
      await show(tester, 'uno');
      final before = tester.getTopLeft(button);
      await tester.drag(button, const Offset(150, 120));
      await tester.pumpAndSettle();
      final after = tester.getTopLeft(button);
      expect(after.dx - before.dx, inInclusiveRange(110, 150));
      expect(after.dy - before.dy, inInclusiveRange(90, 120));
      expect(saved['edit_panel_pos'], isNotNull);
      expect(
        find.byKey(const Key('edit-panel')),
        findsNothing,
        reason: 'a drag is not a tap',
      );
      await tap(tester, 'panel-button');
      expect(tester.getTopLeft(panel), after);
    });

    testWidgets('a double tap on the grip goes back to the start', (
      tester,
    ) async {
      await show(tester, 'uno');
      await tap(tester, 'panel-button');
      final start = tester.getTopLeft(panel);
      await tester.drag(
        find.byKey(const Key('panel-handle')),
        const Offset(100, 80),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(panel), isNot(start));

      final grip = find.byKey(const Key('panel-grip'));
      await tester.tap(grip);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(grip);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(panel), start);
      expect(saved['edit_panel_pos'], '');
    });

    testWidgets('a narrow phone keeps the panel whole', (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await show(tester, 'uno');
      await tap(tester, 'panel-button');
      final box = tester.getRect(panel);
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(360));
    });
  });
}
