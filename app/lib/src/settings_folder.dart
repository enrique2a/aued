// File ▸ Settings folder…: where the settings, the key and the unsaved
// changes are kept, to copy them to another computer.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// Starts a program with its arguments, not waiting for it to end.
typedef Launcher = Future<void> Function(String program, List<String> args);

/// How folders are opened; replaced in tests.
@visibleForTesting
Launcher launchFolder = (program, args) async {
  await Process.start(program, args, mode: ProcessStartMode.detached);
};

/// The program that shows a folder in the system's file manager, on
/// desktops; null on phones, where the folder is the app's own.
String? folderOpener(TargetPlatform platform) => switch (platform) {
  TargetPlatform.windows => 'explorer',
  TargetPlatform.macOS => 'open',
  TargetPlatform.linux => 'xdg-open',
  _ => null,
};

/// Shows `folder`, what it holds and how to move it, with buttons to open
/// it (desktops) and copy its path. A failure to open it goes to `onError`
/// and the dialog stays.
Future<void> showSettingsFolder(
  BuildContext context,
  Translate tr,
  String folder, {
  required void Function(String message) onError,
}) {
  final opener = folderOpener(defaultTargetPlatform);
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('settings-folder-dialog'),
      icon: const Icon(Icons.folder_outlined),
      title: Text(tr('settings-folder-title')),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('settings-folder-text')),
            const SizedBox(height: 12),
            SelectableText(folder, key: const Key('settings-folder-path')),
          ],
        ),
      ),
      actions: [
        if (opener != null)
          TextButton(
            key: const Key('settings-folder-open'),
            onPressed: () async {
              try {
                await launchFolder(opener, [folder]);
                if (context.mounted) Navigator.of(context).pop();
              } on Exception catch (e) {
                final error = e is ProcessException ? e.message : '$e';
                onError(tr('settings-folder-failed', {'error': error}));
              }
            },
            child: Text(tr('settings-folder-open')),
          ),
        TextButton(
          key: const Key('settings-folder-copy'),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: folder));
            Navigator.of(context).pop();
          },
          child: Text(tr('key-where-copy')),
        ),
        FilledButton(
          key: const Key('settings-folder-close'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    ),
  );
}
