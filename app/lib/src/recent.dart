import 'dart:io';

import 'aued_ffi.dart';

/// The entry for the document at `address` (one the system handed out)
/// named `name`, in the recent files and the saved views; as the
/// library's `recent::document_entry`.
String documentEntry(String address, String name) => '$address\t$name';

/// An entry's path or address, and a document's name (null for a file).
({String path, String? name}) splitEntry(String entry) {
  final tab = entry.indexOf('\t');
  return tab < 0
      ? (path: entry, name: null)
      : (path: entry.substring(0, tab), name: entry.substring(tab + 1));
}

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

  /// Puts the document at `address` first.
  void addDocument(String address, String name) =>
      _change(documentEntry(address, name), add: true);

  /// Takes out a file, or a document by its address.
  void remove(String path) => _change(path, add: false);

  void _change(String path, {required bool add}) {
    try {
      lib.changeRecent(settings, path, add: add);
    } on AuedFileException {
      // Ignored, as above.
    }
  }
}
