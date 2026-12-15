import 'package:flutter/services.dart';

/// A key and the modifiers held with it, from the keyboard or from the
/// key bar's buttons, so both run the editor's commands the same way.
class KeyPress {
  const KeyPress(
    this.key, {
    this.ctrl = false,
    this.shift = false,
    this.alt = false,
    this.character,
  });

  /// A key event as the keyboard reports it; Cmd counts as Ctrl.
  factory KeyPress.from(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    return KeyPress(
      event.logicalKey,
      ctrl: keys.isControlPressed || keys.isMetaPressed,
      shift: keys.isShiftPressed,
      alt: keys.isAltPressed,
      character: event.character,
    );
  }

  /// A character typed on a phone's keyboard while the key bar's Ctrl or
  /// Alt is on, as the key that types it: letters, digits and the few
  /// signs aued's shortcuts use. Null for anything else, which is typed
  /// as usual.
  static KeyPress? forCharacter(
    String character, {
    bool ctrl = false,
    bool shift = false,
    bool alt = false,
  }) {
    if (character.length != 1) return null;
    final c = character.toLowerCase();
    final code = c.codeUnitAt(0);
    final known =
        (code >= 0x61 && code <= 0x7a) || // a-z
        (code >= 0x30 && code <= 0x39) || // 0-9
        '=+-'.contains(c);
    if (!known) return null;
    return KeyPress(
      // A letter's or a sign's logical key is its (lowercase) code.
      LogicalKeyboardKey(code),
      ctrl: ctrl,
      // An uppercase letter means Shift.
      shift: shift || character != c,
      alt: alt,
      character: character,
    );
  }

  final LogicalKeyboardKey key;
  final bool ctrl;
  final bool shift;
  final bool alt;

  /// The character the key types, if the platform tells it.
  final String? character;

  @override
  String toString() =>
      'KeyPress(${key.debugName}${ctrl ? ' ctrl' : ''}'
      '${shift ? ' shift' : ''}${alt ? ' alt' : ''})';
}
