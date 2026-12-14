import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// How a file named `.age` is encrypted.
enum EncryptWith { key, password }

/// Asks how to encrypt `file`: with the user's key or with a password.
/// `1` and `2` choose too, as in the console. Null if cancelled.
Future<EncryptWith?> askEncryption(
  BuildContext context,
  Translate tr,
  String file,
) => showDialog<EncryptWith>(
  context: context,
  builder: (context) {
    void choose(EncryptWith how) => Navigator.of(context).pop(how);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.digit1): () =>
            choose(EncryptWith.key),
        const SingleActivator(LogicalKeyboardKey.numpad1): () =>
            choose(EncryptWith.key),
        const SingleActivator(LogicalKeyboardKey.digit2): () =>
            choose(EncryptWith.password),
        const SingleActivator(LogicalKeyboardKey.numpad2): () =>
            choose(EncryptWith.password),
      },
      child: AlertDialog(
        key: const Key('encrypt-dialog'),
        title: Text(tr('encrypt-title', {'file': file})),
        content: Text(tr('encrypt-how')),
        actions: [
          TextButton(
            key: const Key('encrypt-cancel'),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          OutlinedButton(
            key: const Key('encrypt-with-key'),
            autofocus: true,
            onPressed: () => choose(EncryptWith.key),
            child: Text(tr('encrypt-with-key')),
          ),
          FilledButton(
            key: const Key('encrypt-with-password'),
            onPressed: () => choose(EncryptWith.password),
            child: Text(tr('encrypt-with-password')),
          ),
        ],
      ),
    );
  },
);

/// Asks for a new password for `file`, typed twice. Null if cancelled.
Future<String?> askNewPassword(
  BuildContext context,
  Translate tr,
  String file,
) => showDialog<String>(
  context: context,
  builder: (context) => _PasswordDialog(tr: tr, file: file, isNew: true),
);

/// Asks for the password that opens `file`; `wrong` says the last one
/// didn't. Null if cancelled.
Future<String?> askPassword(
  BuildContext context,
  Translate tr,
  String file, {
  bool wrong = false,
}) => showDialog<String>(
  context: context,
  builder: (context) =>
      _PasswordDialog(tr: tr, file: file, isNew: false, wrong: wrong),
);

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.tr,
    required this.file,
    required this.isNew,
    this.wrong = false,
  });

  final Translate tr;
  final String file;

  /// A new password (typed twice), or one to open the file.
  final bool isNew;
  final bool wrong;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _first = TextEditingController();
  final _again = TextEditingController();
  final _againFocus = FocusNode();
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _first.addListener(_changed);
    _again.addListener(_changed);
  }

  @override
  void dispose() {
    _first.dispose();
    _again.dispose();
    _againFocus.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  bool get _mismatch =>
      widget.isNew && _again.text.isNotEmpty && _again.text != _first.text;

  bool get _ready =>
      _first.text.isNotEmpty && (!widget.isNew || _again.text == _first.text);

  void _done() {
    if (_ready) Navigator.of(context).pop(_first.text);
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final material = MaterialLocalizations.of(context);
    final show = IconButton(
      key: const Key('password-show'),
      tooltip: tr(_shown ? 'password-hide' : 'password-show'),
      icon: Icon(_shown ? Icons.visibility_off : Icons.visibility),
      onPressed: () => setState(() => _shown = !_shown),
    );
    return AlertDialog(
      key: const Key('password-dialog'),
      title: Text(
        tr(widget.isNew ? 'password-title-new' : 'password-title-open', {
          'file': widget.file,
        }),
      ),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const Key('password-field'),
              controller: _first,
              autofocus: true,
              obscureText: !_shown,
              enableSuggestions: false,
              autocorrect: false,
              keyboardType: TextInputType.visiblePassword,
              textInputAction: widget.isNew
                  ? TextInputAction.next
                  : TextInputAction.done,
              decoration: InputDecoration(
                labelText: tr('password-label'),
                errorText: widget.wrong && _first.text.isEmpty
                    ? tr('password-wrong')
                    : null,
                suffixIcon: show,
              ),
              onSubmitted: (_) =>
                  widget.isNew ? _againFocus.requestFocus() : _done(),
            ),
            if (widget.isNew) ...[
              const SizedBox(height: 12),
              TextField(
                key: const Key('password-again-field'),
                controller: _again,
                focusNode: _againFocus,
                obscureText: !_shown,
                enableSuggestions: false,
                autocorrect: false,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: tr('password-label-again'),
                  errorText: _mismatch ? tr('password-no-match') : null,
                ),
                onSubmitted: (_) => _done(),
              ),
              const SizedBox(height: 12),
              Text(
                tr('password-lost-warning'),
                key: const Key('password-warning'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('password-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(material.cancelButtonLabel),
        ),
        FilledButton(
          key: const Key('password-ok'),
          onPressed: _ready ? _done : null,
          child: Text(material.okButtonLabel),
        ),
      ],
    );
  }
}
