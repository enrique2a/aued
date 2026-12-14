import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// A small pad with large arrow buttons to move the window, for when its
/// title bar can't be dragged (as over RDP from a phone). It stays open so
/// the buttons can be pressed again and again; the arrow keys work too,
/// and Esc or Done closes it.
///
/// `move` gets the steps right (`dx`) and down (`dy`), each -1, 0 or 1.
Future<void> showMovePad(
  BuildContext context,
  Translate tr, {
  required void Function(int dx, int dy) move,
  required VoidCallback center,
}) => showDialog<void>(
  context: context,
  // A light barrier, so the window's own content can still be seen.
  barrierColor: Colors.black12,
  builder: (context) => _MovePad(tr: tr, move: move, center: center),
);

class _MovePad extends StatelessWidget {
  const _MovePad({required this.tr, required this.move, required this.center});

  final Translate tr;
  final void Function(int dx, int dy) move;
  final VoidCallback center;

  Widget _button(String key, IconData icon, VoidCallback onPressed) =>
      IconButton.filledTonal(
        key: Key(key),
        tooltip: tr(key),
        iconSize: 32,
        constraints: const BoxConstraints.tightFor(width: 64, height: 64),
        icon: Icon(icon),
        onPressed: onPressed,
      );

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox.square(dimension: 64);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => move(0, -1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => move(0, 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => move(-1, 0),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => move(1, 0),
      },
      child: Focus(
        autofocus: true,
        child: AlertDialog(
          key: const Key('move-pad'),
          title: Text(tr('move-title')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  gap,
                  _button('move-up', Icons.arrow_upward, () => move(0, -1)),
                  gap,
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  _button('move-left', Icons.arrow_back, () => move(-1, 0)),
                  _button('move-center', Icons.filter_center_focus, center),
                  _button('move-right', Icons.arrow_forward, () => move(1, 0)),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  gap,
                  _button('move-down', Icons.arrow_downward, () => move(0, 1)),
                  gap,
                ],
              ),
            ],
          ),
          actions: [
            FilledButton(
              key: const Key('move-done'),
              onPressed: () => Navigator.pop(context),
              child: Text(tr('move-done')),
            ),
          ],
        ),
      ),
    );
  }
}
