// Dialogs about the encryption key: when it was just made, and where it
// is.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// The name a key backup is offered under.
const keyBackupName = 'aued-key-backup.age';

/// Says the key was just made at `keyPath` and offers to back it up.
/// True for "Back up now…", false for "Later" (or closed).
Future<bool> askBackUpNewKey(
  BuildContext context,
  Translate tr,
  String keyPath,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('key-created-dialog'),
        icon: const Icon(Icons.key),
        title: Text(tr('key-created-title')),
        content: SizedBox(
          width: 420,
          child: Text(tr('key-created-text', {'path': keyPath})),
        ),
        actions: [
          TextButton(
            key: const Key('key-created-later'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('key-created-later')),
          ),
          FilledButton(
            key: const Key('key-created-back-up'),
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('key-created-back-up')),
          ),
        ],
      ),
    ) ??
    false;

/// Shows where the key file is (`keyPath`), or would be made if there is
/// none yet (`exists` false), with a button to copy the path.
Future<void> showKeyPlace(
  BuildContext context,
  Translate tr,
  String keyPath, {
  required bool exists,
}) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    key: const Key('key-where-dialog'),
    icon: const Icon(Icons.key),
    title: Text(tr('key-where-title')),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!exists) ...[
            Text(tr('key-where-none')),
            const SizedBox(height: 8),
          ],
          SelectableText(keyPath, key: const Key('key-where-path')),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const Key('key-where-copy'),
        onPressed: () {
          Clipboard.setData(ClipboardData(text: keyPath));
          Navigator.of(context).pop();
        },
        child: Text(tr('key-where-copy')),
      ),
      FilledButton(
        key: const Key('key-where-close'),
        autofocus: true,
        onPressed: () => Navigator.of(context).pop(),
        child: Text(MaterialLocalizations.of(context).closeButtonLabel),
      ),
    ],
  ),
);
