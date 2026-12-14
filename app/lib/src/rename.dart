import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;

/// Asks for a tab's new name, starting from `current` with the part
/// before its extension selected, so typing replaces just that. Returns
/// the name, or null if cancelled.
Future<String?> askName(BuildContext context, Translate tr, String current) =>
    showDialog<String>(
      context: context,
      builder: (context) => _RenameDialog(tr: tr, current: current),
    );

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.tr, required this.current});

  final Translate tr;
  final String current;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.current);

  @override
  void initState() {
    super.initState();
    final dot = widget.current.lastIndexOf('.');
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: dot > 0 ? dot : widget.current.length,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, _controller.text);

  @override
  Widget build(BuildContext context) {
    final material = MaterialLocalizations.of(context);
    return AlertDialog(
      key: const Key('rename-dialog'),
      title: Text(widget.tr('rename-title')),
      content: TextField(
        key: const Key('rename-field'),
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.tr('rename-label')),
        onSubmitted: (_) => _done(),
      ),
      actions: [
        TextButton(
          key: const Key('rename-cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(material.cancelButtonLabel),
        ),
        FilledButton(
          key: const Key('rename-ok'),
          onPressed: _done,
          child: Text(material.okButtonLabel),
        ),
      ],
    );
  }
}
