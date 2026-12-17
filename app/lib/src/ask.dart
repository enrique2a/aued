import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// The keys that answer yes: y always, plus the first letter of the
/// translated "Yes" when it is a Latin letter (s for "Sí"), as in the
/// console.
Set<String> yesKeys(Translate tr) {
  final yes = tr('button-yes').toLowerCase();
  return {'y', if (RegExp('^[a-z]').hasMatch(yes)) yes[0]};
}

/// Asks a yes/no question in a dialog and returns the answer; Esc, No,
/// n and a tap outside all mean no. No has the focus, so Enter is no
/// too: a slip of a key never replaces or loses work.
Future<bool> askYesNo(
  BuildContext context,
  Translate tr,
  String question,
) async {
  final yes = yesKeys(tr);
  final answer = await showDialog<bool>(
    context: context,
    builder: (context) => Focus(
      // Letters reach this from the focused button.
      onKeyEvent: (node, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        final c = (event.character ?? '').toLowerCase();
        if (yes.contains(c)) {
          Navigator.of(context).pop(true);
        } else if (c == 'n') {
          Navigator.of(context).pop(false);
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: AlertDialog(
        key: const Key('question'),
        content: Text(question),
        actions: [
          TextButton(
            key: const Key('no'),
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('button-no')),
          ),
          FilledButton(
            key: const Key('yes'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('button-yes')),
          ),
        ],
      ),
    ),
  );
  return answer ?? false;
}

/// What to do with a file's unsaved changes before it closes.
enum SaveChoice { cancel, discard, save }

/// Asks what to do with `file`'s unsaved changes: Cancel (also Esc or a
/// tap outside) keeps it open, Discard closes it as it is, Save saves it
/// first. Save has the focus, so Enter saves, as in most editors: a slip
/// of a key never loses work.
Future<SaveChoice> askSaveChanges(
  BuildContext context,
  Translate tr,
  String file,
) async {
  final answer = await showDialog<SaveChoice>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('save-changes'),
      title: Text(tr('save-changes-title', {'file': file})),
      content: Text(tr('save-changes-question')),
      actions: [
        TextButton(
          key: const Key('save-changes-cancel'),
          onPressed: () => Navigator.of(context).pop(SaveChoice.cancel),
          child: Text(tr('button-cancel')),
        ),
        TextButton(
          key: const Key('save-changes-discard'),
          onPressed: () => Navigator.of(context).pop(SaveChoice.discard),
          child: Text(tr('button-discard')),
        ),
        FilledButton(
          key: const Key('save-changes-save'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(SaveChoice.save),
          child: Text(tr('button-save')),
        ),
      ],
    ),
  );
  return answer ?? SaveChoice.cancel;
}

/// The answer to "aued is already open in another session".
enum OtherSessionChoice { bring, another, cancel }

/// At start, with aued open in another session or on another screen:
/// bring its tabs here (closing it; the default), open another one here,
/// or cancel (Esc, or a tap outside). `note` says why bringing them
/// failed last time.
Future<OtherSessionChoice> askOtherSessions(
  BuildContext context,
  Translate tr, {
  String? note,
}) async {
  final answer = await showDialog<OtherSessionChoice>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('other-session-dialog'),
      title: Text(tr('other-session-title')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('other-session-text')),
          if (note != null) ...[
            const SizedBox(height: 12),
            Text(
              note,
              key: const Key('other-session-note'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const Key('other-session-cancel'),
          onPressed: () => Navigator.of(context).pop(OtherSessionChoice.cancel),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        TextButton(
          key: const Key('other-session-another'),
          onPressed: () =>
              Navigator.of(context).pop(OtherSessionChoice.another),
          child: Text(tr('other-session-another')),
        ),
        FilledButton(
          key: const Key('other-session-bring'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(OtherSessionChoice.bring),
          child: Text(tr('other-session-bring')),
        ),
      ],
    ),
  );
  return answer ?? OtherSessionChoice.cancel;
}
