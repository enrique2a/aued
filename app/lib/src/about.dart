import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'aued_ffi.dart';
import 'editor_app.dart' show Translate;

/// Where aued's source is.
const repository = 'https://github.com/enrique2a/aued';

/// Puts the libraries built into aued's Rust library on Flutter's license
/// page, beside Flutter's own. Once per run.
void registerLicenses(AuedLib lib) {
  if (_registered) return;
  _registered = true;
  final licenses = lib.licenses();
  LicenseRegistry.addLicense(
    () => Stream.fromIterable([
      for (final (name, text) in licenses)
        LicenseEntryWithLineBreaks([name], text),
    ]),
  );
}

bool _registered = false;

/// Help ▸ About aued: the name, version, author and license, the
/// repository's address to copy, and the licenses of what aued uses.
Future<void> showAbout(
  BuildContext context, {
  required Translate tr,
  required String version,
  required ValueChanged<String> onCopied,
}) => showDialog<void>(
  context: context,
  builder: (context) {
    final theme = Theme.of(context);
    final material = MaterialLocalizations.of(context);
    return AlertDialog(
      key: const Key('about-dialog'),
      title: Text(tr('about-title')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('about-version', {'version': version}),
            key: const Key('about-version'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 12),
          Text(tr('about-description')),
          const SizedBox(height: 12),
          Text(tr('about-copyright')),
          Text(tr('about-license')),
          const SizedBox(height: 12),
          SelectableText(
            repository,
            style: TextStyle(color: theme.colorScheme.primary),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('about-copy-link'),
          onPressed: () {
            Clipboard.setData(const ClipboardData(text: repository));
            onCopied(tr('about-link-copied'));
          },
          child: Text(tr('about-copy-link')),
        ),
        TextButton(
          key: const Key('about-licenses'),
          onPressed: () => showLicensePage(
            context: context,
            applicationName: 'aued',
            applicationVersion: version,
            applicationLegalese: tr('about-copyright'),
          ),
          child: Text(tr('about-licenses')),
        ),
        TextButton(
          key: const Key('about-close'),
          onPressed: () => Navigator.pop(context),
          child: Text(material.closeButtonLabel),
        ),
      ],
    );
  },
);
