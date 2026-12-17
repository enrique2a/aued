import 'dart:io';

import 'package:flutter/widgets.dart';

import 'src/about.dart';
import 'src/aued_ffi.dart';
import 'src/editor_app.dart';
import 'src/file_dialogs.dart';
import 'src/window.dart';
import 'src/instance.dart';
import 'src/storage.dart';

/// `aued [-r|--read-only] [file...]`: opens each file in a tab (a missing
/// one is created by the first save), or an empty untitled tab; `-r` locks
/// them against edits.
Future<void> main(List<String> args) async {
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

  registerLicenses(lib);
  final workspace = lib.newWorkspace();
  // The key for encrypted (.age) files, next to the settings file.
  final settings = lib.settingsPath();
  if (settings != null) workspace.useKey(settings);
  final askPasswords = <String>[];
  final message = openFiles(workspace, tr, args, needPassword: askPasswords);

  // On Linux and Windows the window opens as it was last time; the
  // runner shows it with the first frame, so after this.
  WindowControl? window;
  if (Platform.isLinux || Platform.isWindows) {
    WidgetsFlutterBinding.ensureInitialized();
    window = const NativeWindow();
    if (settings != null) {
      await restoreWindow(window, (key) => lib.setting(settings, key));
    }
  }
  runApp(
    AuedApp(
      lib: lib,
      workspace: workspace,
      lang: lang,
      message: message,
      askPasswords: askPasswords,
      window: window,
      storage: Platform.isAndroid ? const Storage() : null,
      // One aued per screen: later launches hand their files over.
      instance: Platform.isLinux || Platform.isWindows
          ? const Instance()
          : null,
      fileDialogs: Platform.isLinux || Platform.isWindows
          ? const NativeFileDialogs()
          : null,
    ),
  );
}
