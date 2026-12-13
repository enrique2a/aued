import 'dart:io';

import 'package:flutter/widgets.dart';

import 'src/aued_ffi.dart';
import 'src/editor_app.dart';

/// `aued [file]`: opens `file`, or an empty untitled tab.
void main(List<String> args) {
  final AuedLib lib;
  try {
    lib = AuedLib.load();
  } on AuedLibraryException catch (e) {
    runApp(LibraryErrorApp(error: e.message));
    return;
  }
  final lang = lib.startupLanguage(Platform.localeName);
  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate(lang, key, args);

  final workspace = lib.newWorkspace();
  String? message;
  if (args.isNotEmpty) {
    try {
      workspace.open(args.first);
      // The empty tab the workspace starts with isn't needed.
      if (workspace.tabCount > 1) workspace.closeTab(0);
    } on AuedFileException catch (e) {
      message = openErrorMessage(tr, args.first, e);
    }
  }
  runApp(EditorApp(workspace: workspace, tr: tr, lang: lang, message: message));
}
