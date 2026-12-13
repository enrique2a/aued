import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// One button of the edit panel.
class PanelAction {
  const PanelAction(
    this.id,
    this.icon,
    this.onPressed, {
    this.repeat = false,
    this.on = false,
  });

  /// Its translation key, also its widget key as `panel:$id`.
  final String id;
  final IconData icon;

  /// Null greys it out.
  final VoidCallback? onPressed;

  /// Repeats while held, like a key.
  final bool repeat;

  /// Shown as pressed, as the mark while it is set.
  final bool on;
}

/// A section of the panel: its name's translation key and its buttons.
typedef PanelSection = (String, List<PanelAction>);

/// The floating panel for phones: Move, Select and Edit sections of
/// large buttons, so a finger can do what keys do. Nothing in it takes
/// the focus, so the editor keeps the cursor and the on-screen keyboard
/// stays up. Dragged by its handle.
class EditPanel extends StatelessWidget {
  const EditPanel({
    super.key,
    required this.tr,
    required this.sections,
    required this.section,
    required this.onSection,
    required this.onDrag,
    required this.onClose,
    this.onDragEnd,
    this.onReset,
    this.keyboardSpace,
    this.onKeyboardSpace,
  });

  final Translate tr;
  final List<PanelSection> sections;
  final int section;
  final ValueChanged<int> onSection;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onClose;

  /// When a drag ends, as to save where the panel is.
  final VoidCallback? onDragEnd;

  /// A double tap on the grip: back to the start place.
  final VoidCallback? onReset;

  /// Whether the keyboard space band is on; with [onKeyboardSpace], the
  /// header has a button that turns it on and off. Null for none.
  final bool? keyboardSpace;
  final VoidCallback? onKeyboardSpace;

  static const double tileWidth = 80;
  static const double tileHeight = 60;
  static const int columns = 4;
  static const double width = tileWidth * columns + 16;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (_, actions) = sections[section];
    return ExcludeFocus(
      child: Material(
        key: const Key('edit-panel'),
        elevation: 6,
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                key: const Key('panel-handle'),
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (d) => onDrag(d.delta),
                onPanEnd: (_) => onDragEnd?.call(),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 0, 0),
                  child: Row(
                    children: [
                      // Only the grip takes a double tap, so the section
                      // names answer a tap at once.
                      GestureDetector(
                        key: const Key('panel-grip'),
                        behavior: HitTestBehavior.opaque,
                        onDoubleTap: onReset,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(0, 8, 4, 8),
                          child: Icon(
                            Icons.drag_indicator,
                            color: scheme.outline,
                          ),
                        ),
                      ),
                      for (final (i, (name, _)) in sections.indexed)
                        Expanded(
                          child: _SectionTab(
                            key: Key('panel-section-$i'),
                            label: tr(name),
                            selected: i == section,
                            onTap: () => onSection(i),
                          ),
                        ),
                      if (keyboardSpace case final on?)
                        IconButton(
                          key: const Key('panel-keyboard-space'),
                          icon: Icon(
                            on ? Icons.keyboard_hide_outlined : Icons.keyboard,
                          ),
                          isSelected: on,
                          tooltip: tr('keyboard-space-title'),
                          visualDensity: VisualDensity.compact,
                          onPressed: onKeyboardSpace,
                        ),
                      IconButton(
                        key: const Key('panel-close'),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close),
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        onPressed: onClose,
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Wrap(
                  children: [
                    for (final action in actions)
                      _Tile(action: action, label: tr(action.id)),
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

/// A section's name in the header; the shown one is underlined.
class _SectionTab extends StatelessWidget {
  const _SectionTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 40,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? scheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelMedium?.copyWith(
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _Tile extends StatefulWidget {
  const _Tile({required this.action, required this.label});

  final PanelAction action;
  final String label;

  @override
  State<_Tile> createState() => _TileState();
}

class _TileState extends State<_Tile> {
  /// As a held key: a first repeat after this, then every `_every`.
  static const _delay = Duration(milliseconds: 400);
  static const _every = Duration(milliseconds: 60);

  Timer? _timer;

  void _start() {
    final run = widget.action.onPressed;
    if (run == null) return;
    run();
    _timer = Timer(_delay, () {
      _timer = Timer.periodic(_every, (_) => widget.action.onPressed?.call());
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final action = widget.action;
    final enabled = action.onPressed != null;
    final color = !enabled
        ? scheme.onSurface.withValues(alpha: 0.38)
        : action.on
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final content = SizedBox(
      width: EditPanel.tileWidth,
      height: EditPanel.tileHeight,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(action.icon, color: color),
          const SizedBox(height: 2),
          Text(
            widget.label,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    return Material(
      key: Key('panel:${action.id}'),
      color: action.on ? scheme.primaryContainer : Colors.transparent,
      shape: shape,
      child: action.repeat
          // Down acts at once and repeats until up, as a key does.
          ? InkWell(
              customBorder: shape,
              onTapDown: enabled ? (_) => _start() : null,
              onTapUp: (_) => _stop(),
              onTapCancel: _stop,
              onTap: enabled ? () {} : null,
              child: content,
            )
          : InkWell(
              customBorder: shape,
              onTap: action.onPressed,
              child: content,
            ),
    );
  }
}
