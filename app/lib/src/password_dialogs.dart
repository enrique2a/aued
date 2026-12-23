import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'ask.dart' show askYesNo;
import 'aued_ffi.dart' show PasswordRating, PasswordStrength, PasswordWeakness;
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

/// Asks for a new password for `file`, typed twice, showing how strong
/// it is by `rate`; a weak one asks before it is used. Null if
/// cancelled.
Future<String?> askNewPassword(
  BuildContext context,
  Translate tr,
  String file, {
  required PasswordRating Function(String) rate,
}) => showDialog<String>(
  context: context,
  builder: (context) =>
      _PasswordDialog(tr: tr, file: file, isNew: true, rate: rate),
);

/// The label for a password's strength: the level, and why when weak.
String strengthLabel(Translate tr, PasswordRating rating) => switch (rating) {
  (strength: PasswordStrength.strong, weakness: _) => tr('password-strong'),
  (strength: PasswordStrength.fair, weakness: _) => tr('password-fair'),
  (strength: _, weakness: PasswordWeakness.common) => tr(
    'password-weak-common',
  ),
  (strength: _, weakness: PasswordWeakness.predictable) => tr(
    'password-weak-predictable',
  ),
  (strength: _, weakness: PasswordWeakness.simple) => tr(
    'password-weak-simple',
  ),
  _ => tr('password-weak-short'),
};

/// Asks for the password that opens `file`; `wrong` says the last one,
/// `previous`, didn't: it is in the field again, selected, so typing
/// replaces it and the arrows fix it. Null if cancelled.
Future<String?> askPassword(
  BuildContext context,
  Translate tr,
  String file, {
  bool wrong = false,
  String previous = '',
}) => showDialog<String>(
  context: context,
  builder: (context) => _PasswordDialog(
    tr: tr,
    file: file,
    isNew: false,
    wrong: wrong,
    previous: previous,
  ),
);

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.tr,
    required this.file,
    required this.isNew,
    this.wrong = false,
    this.previous = '',
    this.rate,
  });

  final Translate tr;
  final String file;

  /// A new password (typed twice), or one to open the file.
  final bool isNew;
  final bool wrong;

  /// The password tried before, in the field again.
  final String previous;

  /// Rates a new password, for the strength shown under it.
  final PasswordRating Function(String)? rate;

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
    final previous = widget.previous;
    _first.value = TextEditingValue(
      text: previous,
      selection: TextSelection(baseOffset: 0, extentOffset: previous.length),
    );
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

  /// The new password's strength; null until something is typed.
  PasswordRating? get _rating {
    final rate = widget.rate;
    return rate == null || _first.text.isEmpty ? null : rate(_first.text);
  }

  Future<void> _done() async {
    if (!_ready) return;
    final password = _first.text;
    // A weak one: asked first; No goes back with the text kept.
    if (_rating?.strength == PasswordStrength.weak &&
        !await askYesNo(context, widget.tr, widget.tr('password-weak-ask'))) {
      return;
    }
    if (mounted) Navigator.of(context).pop(password);
  }

  /// Three steps and a word: red when weak, amber when fair, green when
  /// strong.
  Widget _strength(PasswordRating rating) {
    final colors = Theme.of(context).colorScheme;
    final (steps, color) = switch (rating.strength) {
      PasswordStrength.weak => (1, colors.error),
      PasswordStrength.fair => (2, Colors.amber.shade800),
      PasswordStrength.strong => (3, Colors.green.shade600),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: i < steps ? color : colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Text(
          strengthLabel(widget.tr, rating),
          key: const Key('password-strength'),
          style: TextStyle(color: color),
        ),
      ],
    );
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
                // Until the wrong one is changed.
                errorText: widget.wrong && _first.text == widget.previous
                    ? tr('password-wrong')
                    : null,
                suffixIcon: show,
              ),
              onSubmitted: (_) =>
                  widget.isNew ? _againFocus.requestFocus() : _done(),
            ),
            if (widget.isNew) ...[
              if (_rating case final rating?) ...[
                const SizedBox(height: 8),
                _strength(rating),
              ],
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
