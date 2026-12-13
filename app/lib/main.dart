import 'dart:io';

import 'package:flutter/widgets.dart';

import 'src/aued_ffi.dart';
import 'src/editor_app.dart';

/// `aued [-r|--read-only] [file...]`: opens each file in a tab (a missing
/// one is created by the first save), or an empty untitled tab; `-r` locks
/// them against edits.
void main(List<String> args) {
  final AuedLib lib;
  try {
    lib = AuedLib.load();
  } on AuedLibraryException catch (e) {
    runApp(LibraryErrorApp(error: e.message));
    return;
  }
  final lang = lib.startupLanguage(Platform.localeName);
  // For the command line's messages; the app then follows the language
  // chosen in help.
  String tr(String key, [Map<String, String> args = const {}]) =>
      lib.translate(lang, key, args);

  final workspace = lib.newWorkspace();
  final message = openFiles(workspace, tr, args);
  runApp(AuedApp(lib: lib, workspace: workspace, lang: lang, message: message));
}
