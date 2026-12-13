import 'package:flutter/widgets.dart';

import 'aued_ffi.dart';
import 'editor_view.dart';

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
  static const selection = Color(0x553D7EFF);
  static const selectedRow = Color(0xFFD6E4FF);
  static const field = Color(0xFFF4F4F4);
  static const button = Color(0xFFDADADA);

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

/// The whole app for now: the active tab's text, editable, and a status
/// line.
class EditorApp extends StatelessWidget {
  const EditorApp({
    super.key,
    required this.workspace,
    required this.tr,
    this.message,
    this.autofocus = true,
  });

  final Workspace workspace;
  final Translate tr;

  /// A message for the status line, such as an error from opening a file.
  final String? message;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: EditorStyle.body,
      child: ColoredBox(
        color: EditorStyle.background,
        child: EditorView(
          workspace: workspace,
          tr: tr,
          message: message,
          autofocus: autofocus,
        ),
      ),
    ),
  );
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
