import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show EditorStyle, LanguageChoice, Translate;

/// The help text's entries: keys, then two or more spaces, then what
/// they do. A line without that gap is kept whole, as the description.
List<(String, String)> helpEntries(String text) => [
  for (final line in text.split('\n'))
    if (line.trim().isNotEmpty)
      switch (RegExp(r'^(\S.*?)\s{2,}(.*)$').firstMatch(line.trim())) {
        final m? => (m[1]!, m[2]!),
        null => ('', line.trim()),
      },
];

/// Shows help (F10 / Ctrl+H): the language picker, if the app can change
/// language, and the keys as a two-column table.
Future<void> showHelp(
  BuildContext context, {
  required Translate tr,
  required String lang,
  LanguageChoice? languageChoice,
}) => showDialog<void>(
  context: context,
  builder: (context) =>
      _HelpDialog(tr: tr, lang: lang, languageChoice: languageChoice),
);

class _HelpDialog extends StatefulWidget {
  const _HelpDialog({
    required this.tr,
    required this.lang,
    this.languageChoice,
  });

  final Translate tr;
  final String lang;
  final LanguageChoice? languageChoice;

  @override
  State<_HelpDialog> createState() => _HelpDialogState();
}

class _HelpDialogState extends State<_HelpDialog> {
  late String _lang = widget.lang;
  String? _saveError;

  /// In the language just picked, before the app around has rebuilt.
  String _tr(String key, [Map<String, String> args = const {}]) {
    final choice = widget.languageChoice;
    return choice == null
        ? widget.tr(key, args)
        : choice.translate(_lang, key, args);
  }

  void _pick(String lang) {
    final error = widget.languageChoice!.choose(lang);
    setState(() {
      _lang = lang;
      _saveError = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final choice = widget.languageChoice;
    final keyStyle = EditorStyle.body.copyWith(
      fontSize: 13,
      color: scheme.primary,
    );
    return AlertDialog(
      key: const Key('help-dialog'),
      title: Text(_tr('help-title')),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (choice != null) ...[
                Text(
                  _tr('help-language-label'),
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (code, name) in choice.languages)
                      ChoiceChip(
                        key: Key('lang-$code'),
                        label: Text(name),
                        selected: code == _lang,
                        onSelected: (_) => _pick(code),
                      ),
                  ],
                ),
                if (_saveError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _saveError!,
                      key: const Key('lang-save-error'),
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                const Divider(height: 32),
              ],
              Table(
                columnWidths: const {
                  0: IntrinsicColumnWidth(),
                  1: FlexColumnWidth(),
                },
                children: [
                  for (final (keys, what) in helpEntries(_tr('help-text-app')))
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 3, 16, 3),
                          child: Text(keys, style: keyStyle),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Text(what, style: theme.textTheme.bodyMedium),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('help-close'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}
