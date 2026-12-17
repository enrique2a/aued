// File ▸ Settings folder…: where the settings, the key and the unsaved
// changes are kept, to copy them to another computer.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;
import 'open_folder.dart';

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
                onError(
                  tr('settings-folder-failed', {'error': launchError(e)}),
                );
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
