import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// The find bar (Ctrl+F) and its replace row (Ctrl+R), above the status
/// line. It holds no search state: the editor owns the fields' text, the
/// matches and the current one, and draws the highlights.
///
/// Keys in either field: Enter next (in the replace field: replace and go
/// on), Shift+Enter previous, Tab switches fields, Ctrl+A replaces all,
/// Esc closes.
class FindBar extends StatelessWidget {
  const FindBar({
    super.key,
    required this.tr,
    required this.query,
    required this.replacement,
    required this.queryFocus,
    required this.replacementFocus,
    required this.replace,
    required this.counter,
    required this.onQueryChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onReplace,
    required this.onReplaceAll,
    required this.onAllTabs,
    required this.onClose,
  });

  final Translate tr;
  final TextEditingController query;
  final TextEditingController replacement;
  final FocusNode queryFocus;
  final FocusNode replacementFocus;

  /// Whether the replace row shows.
  final bool replace;

  /// "3/12", "No matches", or empty before anything is typed.
  final String counter;
  final VoidCallback onQueryChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onReplace;
  final VoidCallback onReplaceAll;
  final VoidCallback onAllTabs;
  final VoidCallback onClose;

  bool _composing(TextEditingController c) {
    final range = c.value.composing;
    return range.isValid && !range.isCollapsed;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (_composing(query) || _composing(replacement)) {
      return KeyEventResult.ignored; // the input method's
    }
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (keys.isShiftPressed) {
          onPrevious();
        } else if (replace && replacementFocus.hasFocus) {
          onReplace();
        } else {
          onNext();
        }
      case LogicalKeyboardKey.escape:
        onClose();
      case LogicalKeyboardKey.tab when !ctrl:
        if (replace) {
          (queryFocus.hasFocus ? replacementFocus : queryFocus).requestFocus();
        }
      case LogicalKeyboardKey.keyA when ctrl && replace:
        onReplaceAll();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// "Find:" without its colon, as a field's label.
  static String _label(String text) => text.replaceAll(RegExp(r'[:：]\s*$'), '');

  Widget _field(
    BuildContext context,
    String key,
    String label,
    TextEditingController controller,
    FocusNode focus, {
    VoidCallback? onChanged,
  }) => SizedBox(
    width: 280,
    child: TextField(
      key: Key(key),
      controller: controller,
      focusNode: focus,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        isDense: true,
        border: const OutlineInputBorder(),
        labelText: _label(label),
      ),
      onChanged: onChanged == null ? null : (_) => onChanged(),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Focus(
      onKeyEvent: _onKey,
      child: Material(
        color: scheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _field(
                context,
                'find-field',
                tr('find-label'),
                query,
                queryFocus,
                onChanged: onQueryChanged,
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 64),
                child: Text(
                  counter,
                  key: const Key('find-counter'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                key: const Key('find-previous'),
                icon: const Icon(Icons.keyboard_arrow_up),
                tooltip: tr('find-previous'),
                onPressed: onPrevious,
              ),
              IconButton(
                key: const Key('find-next'),
                icon: const Icon(Icons.keyboard_arrow_down),
                tooltip: tr('find-next'),
                onPressed: onNext,
              ),
              if (replace) ...[
                _field(
                  context,
                  'replace-field',
                  tr('replace-label'),
                  replacement,
                  replacementFocus,
                ),
                OutlinedButton(
                  key: const Key('replace-one'),
                  onPressed: onReplace,
                  child: Text(tr('replace-one')),
                ),
                OutlinedButton(
                  key: const Key('replace-all'),
                  onPressed: onReplaceAll,
                  child: Text(tr('replace-all')),
                ),
              ],
              TextButton(
                key: const Key('find-all-tabs'),
                onPressed: onAllTabs,
                child: Text(tr('find-all-tabs')),
              ),
              CloseButton(key: const Key('find-close'), onPressed: onClose),
            ],
          ),
        ),
      ),
    );
  }
}
