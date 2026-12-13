import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'aued_ffi.dart';
import 'editor_app.dart' show EditorStyle, Translate;

/// The file browser for Save as (and later Open), in place of the text:
/// a title with the folder, the list, and a field at the bottom where
/// typing filters the list and becomes the name. The logic is the
/// console's, in the Rust library; this draws it and maps keys and taps.
///
/// Keys: ↑/↓ and PgUp/PgDn choose, Enter acts (saves, or opens a folder),
/// Backspace with nothing typed goes up, Esc cancels. A click or tap
/// selects a row and a second one acts on it.
class BrowserPanel extends StatefulWidget {
  const BrowserPanel({
    super.key,
    required this.browser,
    required this.tr,
    required this.onAction,
    required this.onCancel,
    required this.fieldFocus,
  });

  final FileBrowser browser;
  final Translate tr;

  /// Called with every action that isn't [BrowserNone].
  final void Function(BrowserAction action) onAction;
  final VoidCallback onCancel;

  /// The name field's focus, so the owner can give it back after a
  /// question.
  final FocusNode fieldFocus;

  @override
  State<BrowserPanel> createState() => BrowserPanelState();
}

class BrowserPanelState extends State<BrowserPanel> {
  static const double rowHeight = 30;

  final _controller = TextEditingController();
  final _scroll = ScrollController();
  double _listHeight = 0;

  FileBrowser get _b => widget.browser;

  @override
  void initState() {
    super.initState();
    _controller.text = _b.filter;
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// After the browser changed by itself (a new folder clears the name).
  void _sync() {
    if (_controller.text != _b.filter) {
      _controller.value = TextEditingValue(
        text: _b.filter,
        selection: TextSelection.collapsed(offset: _b.filter.length),
      );
    }
    _keepSelectionVisible();
    setState(() {});
  }

  void _act(BrowserAction action) {
    _sync();
    if (action is! BrowserNone) widget.onAction(action);
  }

  void _keepSelectionVisible() {
    if (!_scroll.hasClients) return;
    final top = _b.selected * rowHeight;
    final offset = _scroll.offset;
    if (top < offset) {
      _scroll.jumpTo(top);
    } else if (top + rowHeight > offset + _listHeight) {
      _scroll.jumpTo(top + rowHeight - _listHeight);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final composing = _controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored; // the input method's
    }
    final page = (_listHeight / rowHeight).floor().clamp(1, 1000) - 1;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
        _b.move(-1);
      case LogicalKeyboardKey.arrowDown:
        _b.move(1);
      case LogicalKeyboardKey.pageUp:
        _b.move(-page);
      case LogicalKeyboardKey.pageDown:
        _b.move(page);
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        _act(_b.activate());
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        widget.onCancel();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.backspace when _b.filter.isEmpty:
        _act(_b.backspace());
        return KeyEventResult.handled;
      default:
        // Typing and editing the name go to the field.
        return KeyEventResult.ignored;
    }
    _sync();
    return KeyEventResult.handled;
  }

  void _tapRow(int index) {
    widget.fieldFocus.requestFocus();
    if (index == _b.selected) {
      _act(_b.activate());
    } else {
      _b.select(index);
      _sync();
    }
  }

  String _label(BrowserRow row) {
    final tr = widget.tr;
    return switch (row.kind) {
      RowKind.parent => '../',
      RowKind.folder => '${row.text}/',
      RowKind.file => row.text,
      RowKind.newFile => tr('browser-new-file', {'name': row.text}),
      RowKind.saveHere => tr('browser-save-here', {'name': row.text}),
      RowKind.goToFolder => tr('browser-go-to', {
        'path': row.text.endsWith('/') ? row.text : '${row.text}/',
      }),
      RowKind.typedFile =>
        _b.mode == BrowserMode.save
            ? tr('browser-save-as', {'path': row.text})
            : tr('browser-open-path', {'path': row.text}),
    };
  }

  @override
  Widget build(BuildContext context) {
    final rows = _b.rows;
    return Focus(
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            child: Text(
              widget.tr(
                _b.mode == BrowserMode.save
                    ? 'browser-title-save'
                    : 'browser-title-open',
                {'dir': _b.dir},
              ),
              key: const Key('browser-title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _listHeight = constraints.maxHeight;
                if (rows.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      widget.tr('browser-empty'),
                      style: const TextStyle(color: EditorStyle.gutterText),
                    ),
                  );
                }
                return ListView.builder(
                  controller: _scroll,
                  itemCount: rows.length,
                  itemExtent: rowHeight,
                  itemBuilder: (context, i) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _tapRow(i),
                    child: Container(
                      key: Key('row-$i'),
                      color: i == _b.selected
                          ? EditorStyle.selectedRow
                          : const Color(0x00000000),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _label(rows[i]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Container(
            color: EditorStyle.field,
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            child: Row(
              children: [
                const Text('> '),
                Expanded(
                  child: EditableText(
                    key: const Key('browser-field'),
                    controller: _controller,
                    focusNode: widget.fieldFocus,
                    autofocus: true,
                    style: EditorStyle.body,
                    cursorColor: EditorStyle.text,
                    backgroundCursorColor: EditorStyle.gutterText,
                    selectionColor: EditorStyle.selection,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (text) {
                      _b.setFilter(text);
                      _sync();
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
