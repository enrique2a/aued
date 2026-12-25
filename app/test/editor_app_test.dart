import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:aued/src/editor_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  String Function(String, [Map<String, String>]) trIn(String lang) =>
      (key, [args = const {}]) => lib.translate(lang, key, args);

  testWidgets('a message replaces the file name in the status line', (
    tester,
  ) async {
    final error = AuedFileException(
      AuedStatus.notUtf8,
      'not a text file: it holds binary data',
    );
    final message = openErrorMessage(trIn('zh-CN'), '/tmp/foto.jpg', error);
    expect(message, '无法打开 foto.jpg：它不是文本文件（含有二进制数据）');
    await tester.pumpWidget(
      EditorApp(workspace: ws, tr: trIn('zh-CN'), message: message),
    );
    expect(find.text(message), findsOneWidget);
  });

  test('open errors name the file, not the whole path', () {
    final tr = trIn('en');
    expect(
      openErrorMessage(tr, '/a/b/', AuedFileException(AuedStatus.isFolder, '')),
      'b is a folder',
    );
    expect(
      openErrorMessage(
        tr,
        r'C:\docs\x.txt',
        AuedFileException(AuedStatus.permissionDenied, 'Permission denied'),
      ),
      "Can't open x.txt: Permission denied",
    );
  });

  testWidgets('the library error screen shows the message', (tester) async {
    await tester.pumpWidget(const LibraryErrorApp(error: "can't load it"));
    expect(find.text("aued: can't load it"), findsOneWidget);
    expect(find.byType(Text), findsOneWidget);
  });

  testWidgets('the text takes the theme\'s colors, light or dark', (
    tester,
  ) async {
    for (final (mode, brightness) in [
      (ThemeMode.light, Brightness.light),
      (ThemeMode.dark, Brightness.dark),
    ]) {
      await tester.pumpWidget(
        EditorApp(workspace: ws, tr: trIn('en'), themeMode: mode),
      );
      await tester.pumpAndSettle(); // the theme change is animated
      final view = tester.state<EditorViewState>(find.byType(EditorView));
      expect(
        view.textStyle.color,
        editorTheme(brightness).colorScheme.onSurface,
      );
    }
  });

  testWidgets('Material\'s own texts follow the app\'s language', (
    tester,
  ) async {
    for (final (lang, close) in [
      ('en', 'Close'),
      ('es', 'Cerrar'),
      ('zh-CN', '关闭'),
    ]) {
      await tester.pumpWidget(
        EditorApp(workspace: ws, tr: trIn(lang), lang: lang),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(EditorView));
      expect(MaterialLocalizations.of(context).closeButtonTooltip, close);
    }
  });
}
