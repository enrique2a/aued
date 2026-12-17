// What restoring the last run's unsaved changes has to tell: files not
// found, changed on disk, with a password, or lost.

import 'package:material_ui/material_ui.dart';

import 'aued_ffi.dart' show RestoreReport;
import 'editor_app.dart' show Translate;
import 'paths.dart';

/// Whether `report` has anything to tell beyond how many tabs came back.
bool reportHasNotes(RestoreReport r) =>
    r.notFound.isNotEmpty ||
    r.changed.isNotEmpty ||
    r.password.isNotEmpty ||
    r.lost.isNotEmpty ||
    r.failed.isNotEmpty;

/// Lists what `report` has to tell, by kind, each file by its name.
Future<void> showRestoreReport(
  BuildContext context,
  Translate tr,
  RestoreReport report,
) => showDialog<void>(
  context: context,
  builder: (context) {
    final sections = [
      ('unsaved-not-found', report.notFound),
      ('unsaved-changed', report.changed),
      ('unsaved-password', report.password),
      ('unsaved-lost', report.lost),
      ('unsaved-failed', report.failed),
    ];
    final bold = Theme.of(context).textTheme.titleSmall;
    return AlertDialog(
      key: const Key('restore-report'),
      title: Text(tr('unsaved-report-title')),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (key, files) in sections)
                if (files.isNotEmpty) ...[
                  Text(tr(key), key: Key(key), style: bold),
                  const SizedBox(height: 4),
                  for (final file in files)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 12),
                      child: Text(shortName(file)),
                    ),
                  const SizedBox(height: 12),
                ],
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('restore-report-ok'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  },
);
