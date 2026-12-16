import 'package:flutter/services.dart';

/// The platform's own Open and Save dialogs (desktops), in place of the
/// app's file browser when View ▸ System file dialogs is on.
///
/// Each call gives the chosen paths: empty if the dialog was cancelled,
/// null if there is no such dialog here or it failed, for the app's own
/// browser to be used instead.
abstract interface class FileDialogs {
  /// Picks files to open, several at once if wanted; starts in `folder`
  /// (empty: the system's choice).
  Future<List<String>?> open({
    required String folder,
    required String title,
    required String allFiles,
  });

  /// Picks where to save, offering `name`; at most one path. The dialog
  /// asks itself before replacing a file.
  Future<List<String>?> save({
    required String folder,
    required String name,
    required String title,
    required String allFiles,
  });
}

/// The dialogs through the runner's `aued/dialogs` channel
/// (my_application.cc on Linux, flutter_window.cpp on Windows).
class NativeFileDialogs implements FileDialogs {
  const NativeFileDialogs();

  static const _channel = MethodChannel('aued/dialogs');

  Future<List<String>?> _call(String method, Map<String, String> args) async {
    try {
      final paths = await _channel.invokeListMethod<String>(method, args);
      return paths ?? const [];
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<List<String>?> open({
    required String folder,
    required String title,
    required String allFiles,
  }) =>
      _call('open', {'folder': folder, 'title': title, 'all_files': allFiles});

  @override
  Future<List<String>?> save({
    required String folder,
    required String name,
    required String title,
    required String allFiles,
  }) async {
    final paths = await _call('save', {
      'folder': folder,
      'name': name,
      'title': title,
      'all_files': allFiles,
    });
    return paths?.take(1).toList();
  }
}
