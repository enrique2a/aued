import 'dart:io';

import 'aued_ffi.dart';

/// The recently used files, kept by the library in a `recent` file next
/// to the settings, shared with the console.
class RecentFiles {
  const RecentFiles(this.lib, this.settings);

  final AuedLib lib;

  /// The settings file's path; the list sits in the same folder.
  final String settings;

  /// The files, newest first.
  List<String> list() => lib.recentFiles(settings);

  /// Puts `path` first. A list that can't be saved only loses this entry,
  /// so it isn't worth a message.
  void add(String path) => _change(File(path).absolute.path, add: true);

  void remove(String path) => _change(path, add: false);

  void _change(String path, {required bool add}) {
    try {
      lib.changeRecent(settings, path, add: add);
    } on AuedFileException {
      // Ignored, as above.
    }
  }
}
