import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// Where a sticky modifier of the key bar stands: off, on for the next
/// key only (a tap), or on until tapped again (a long press).
enum Sticky { off, once, locked }

/// One key of the bar: a text label (a translation key) or an icon with
/// a tooltip, what it does, and whether holding it repeats, as a held
/// arrow does.
class BarKey {
  const BarKey(
    this.id,
    this.onPressed, {
    this.icon,
    this.repeat = false,
    this.sticky,
    this.onLock,
  });

  /// Its translation key (the label, or the icon's tooltip), and its
  /// widget key as `bar:$id`.
  final String id;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool repeat;

  /// For Ctrl, Alt and Shift: how they stand now; a long press calls
  /// `onLock`.
  final Sticky? sticky;
  final VoidCallback? onLock;
}

/// A strip of extra keys docked above the phone's keyboard, as SSH apps
/// have: Esc, the sticky Ctrl, Alt and Shift, arrows, Home, End, PgUp,
/// PgDn and a few commands. It never takes the focus, so the keyboard
/// stays up while it is used.
class KeyBar extends StatelessWidget {
  const KeyBar({
    super.key,
    required this.tr,
    required this.rows,
    required this.onRelease,
  });

  /// The height of one row of keys.
  static const rowHeight = 40.0;

  final Translate tr;
  final List<List<BarKey>> rows;

  /// After any key is let go: a modifier on for one key turns off.
  final VoidCallback onRelease;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeFocus(
      child: Material(
        key: const Key('key-bar'),
        color: scheme.surfaceContainerHigh,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final row in rows)
                SizedBox(
                  height: rowHeight,
                  child: Row(
                    children: [
                      for (final k in row)
                        Expanded(
                          child: _Key(
                            barKey: k,
                            label: tr(k.id),
                            onRelease: onRelease,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Key extends StatefulWidget {
  const _Key({
    required this.barKey,
    required this.label,
    required this.onRelease,
  });

  final BarKey barKey;
  final String label;
  final VoidCallback onRelease;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  /// As a held key: a first repeat after this, then every `_every`.
  static const _delay = Duration(milliseconds: 400);
  static const _every = Duration(milliseconds: 60);

  Timer? _timer;

  void _down() {
    final k = widget.barKey;
    if (!k.repeat) return;
    k.onPressed();
    _timer = Timer(_delay, () {
      _timer = Timer.periodic(_every, (_) => widget.barKey.onPressed());
    });
  }

  void _up() {
    if (_timer == null) return;
    _timer?.cancel();
    _timer = null;
    widget.onRelease();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final k = widget.barKey;
    final sticky = k.sticky ?? Sticky.off;
    final (background, foreground) = switch (sticky) {
      Sticky.off => (Colors.transparent, scheme.onSurface),
      Sticky.once => (scheme.primaryContainer, scheme.onPrimaryContainer),
      Sticky.locked => (scheme.primary, scheme.onPrimary),
    };
    final icon = k.icon;
    final face = icon == null
        ? Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.clip,
            softWrap: false,
            style: theme.textTheme.labelLarge?.copyWith(color: foreground),
          )
        : Icon(icon, color: foreground, size: 22);
    final button = Material(
      key: Key('bar:${k.id}'),
      color: background,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        canRequestFocus: false,
        onTapDown: k.repeat ? (_) => _down() : null,
        onTapUp: k.repeat ? (_) => _up() : null,
        onTapCancel: k.repeat ? _up : null,
        onTap: k.repeat
            ? () {}
            : () {
                k.onPressed();
                // A modifier's own tap doesn't spend the others.
                if (k.sticky == null) widget.onRelease();
              },
        onLongPress: k.onLock,
        child: Center(child: face),
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(2),
      // A tooltip's long press would cut a held arrow short: those keys
      // get only a label for screen readers.
      child: icon == null || k.repeat
          ? Semantics(button: true, label: widget.label, child: button)
          : Tooltip(message: widget.label, child: button),
    );
  }
}
