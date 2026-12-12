import 'package:flutter/widgets.dart';

import 'aued_ffi.dart';

/// Looks up a translated text: `tr('opened', {'file': name})`.
typedef Translate = String Function(String key, [Map<String, String> args]);

/// The text shown when opening `path` failed with `e`.
String openErrorMessage(Translate tr, String path, AuedFileException e) {
  final name = path
      .split(RegExp(r'[/\\]'))
      .lastWhere((part) => part.isNotEmpty, orElse: () => path);
  return switch (e.status) {
    AuedStatus.notUtf8 => tr('open-not-utf8', {'file': name}),
    AuedStatus.isFolder => tr('is-folder', {'name': name}),
    _ => tr('open-failed', {'file': name, 'error': e.message}),
  };
}

/// The colors and text style of the editor.
class EditorStyle {
  static const background = Color(0xFFFFFFFF);
  static const text = Color(0xFF1E1E1E);
  static const gutterText = Color(0xFF8A8A8A);
  static const bar = Color(0xFFEDEDED);
  static const error = Color(0xFFB00020);

  /// Monospace, so columns line up; Chinese comes from the system's
  /// fallback fonts (Noto CJK on Linux and Android).
  static const TextStyle body = TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: [
      'Noto Sans Mono CJK SC',
      'Noto Sans CJK SC',
      'Noto Sans Mono',
    ],
    fontSize: 15,
    height: 1.4,
    color: text,
  );
}

/// The whole app for now: a title bar and the active tab's text.
class EditorApp extends StatelessWidget {
  const EditorApp({
    super.key,
    required this.workspace,
    required this.tr,
    this.message,
  });

  final Workspace workspace;
  final Translate tr;

  /// A message for the status line, such as an error from opening a file.
  final String? message;

  @override
  Widget build(BuildContext context) {
    final path = workspace.tabPath(workspace.activeTab);
    final name = path == null
        ? tr('status-untitled')
        : path.split(RegExp(r'[/\\]')).last;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: DefaultTextStyle(
        style: EditorStyle.body,
        child: ColoredBox(
          color: EditorStyle.background,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: DocumentView(workspace: workspace)),
              ColoredBox(
                color: EditorStyle.bar,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    message ?? '$name${workspace.isDirty ? '*' : ''}',
                    key: const Key('status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: message == null
                        ? null
                        : const TextStyle(color: EditorStyle.error),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The active document's lines with line numbers. Only the lines on
/// screen are read from the library.
class DocumentView extends StatelessWidget {
  const DocumentView({super.key, required this.workspace});

  final Workspace workspace;

  @override
  Widget build(BuildContext context) {
    final count = workspace.lineCount;
    final gutterChars = '$count'.length;
    return ListView.builder(
      itemCount: count,
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemBuilder: (context, line) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 8, right: 12),
            child: Text(
              '${line + 1}'.padLeft(gutterChars),
              style: const TextStyle(color: EditorStyle.gutterText),
            ),
          ),
          // Long lines wrap, as in the console.
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(workspace.lineText(line), softWrap: true),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown when the Rust library can't be used. Not translated: the
/// translations live in that library.
class LibraryErrorApp extends StatelessWidget {
  const LibraryErrorApp({super.key, required this.error});

  final String error;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: EditorStyle.background,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'aued: $error',
            style: EditorStyle.body.copyWith(color: EditorStyle.error),
          ),
        ),
      ),
    ),
  );
}
