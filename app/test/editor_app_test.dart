import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/editor_app.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;

  setUpAll(() => lib = loadLib());
  setUp(() => ws = lib.newWorkspace());
  tearDown(() => ws.dispose());

  String Function(String, [Map<String, String>]) trIn(String lang) =>
      (key, [args = const {}]) => lib.translate(lang, key, args);

  testWidgets('shows the lines with numbers and the untitled name', (
    tester,
  ) async {
    ws.insert('primera\nsegunda\n你好');
    await tester.pumpWidget(EditorApp(workspace: ws, tr: trIn('es')));
    expect(find.text('primera'), findsOneWidget);
    expect(find.text('你好'), findsOneWidget);
    expect(find.text('3'), findsOneWidget, reason: 'line number');
    expect(find.text('[Sin nombre]*'), findsOneWidget, reason: 'unsaved');
  });

  testWidgets('only the visible lines are built', (tester) async {
    ws.insert(List.generate(5000, (i) => 'line $i').join('\n'));
    await tester.pumpWidget(EditorApp(workspace: ws, tr: trIn('en')));
    expect(find.text('line 0'), findsOneWidget);
    expect(find.text('line 4999'), findsNothing);
  });

  testWidgets('a message replaces the file name in the status line', (
    tester,
  ) async {
    final error = AuedFileException(
      AuedStatus.notUtf8,
      'stream did not contain valid UTF-8',
    );
    final message = openErrorMessage(trIn('zh-CN'), '/tmp/foto.jpg', error);
    expect(message, '无法打开 foto.jpg：不是 UTF-8 文本文件');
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
}
