import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        PointerScrollEvent,
        PointerSignalEvent,
        kDoubleTapTimeout;
import 'package:material_ui/material_ui.dart';

import 'editor_app.dart' show Translate;
import 'touch.dart';

/// What the strip shows for one tab.
class TabInfo {
  const TabInfo({
    required this.id,
    required this.name,
    this.path,
    this.dirty = false,
    this.readOnly = false,
    this.encrypted = false,
  });

  /// The tab's permanent id, so a dragged tab keeps its widget.
  final int id;
  final String name;

  /// The full path, shown as a tooltip; null for an untitled tab.
  final String? path;
  final bool dirty;

  /// Locked against edits: shown with a lock.
  final bool readOnly;

  /// Saved encrypted (a .age file): shown with a key.
  final bool encrypted;
}

/// The tabs across the top, like a browser's: click to switch, × to close,
/// drag to reorder, + or a double-click on the empty space for a new tab.
/// Scrolls sideways when there are more tabs than fit, keeping the active
/// one in view: with a finger or touchpad, the mouse wheel, or the scroll
/// bar along its bottom (always there with a mouse; on touch screens it
/// shows while the tabs move).
class TabStrip extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.tabs,
    required this.active,
    required this.tr,
    required this.onSelect,
    required this.onClose,
    required this.onMove,
    required this.onNew,
    this.onOpen,
    this.onSave,
    this.onUndo,
    this.onRedo,
    this.onList,
    this.onMenu,
    this.onRename,
    this.trailing,
    this.focused = true,
    this.onDropOutside,
  });

  /// A tab dragged out of the strip, let go at a global position: the
  /// window may move it to another group there. Without it, a tab only
  /// moves along the strip.
  final void Function(int index, Offset at)? onDropOutside;

  /// Whether this strip's group is the one being edited: its active tab
  /// is marked in the theme's color, another group's more quietly.
  final bool focused;

  /// A double-click (or double tap) on the tab at an index.
  final ValueChanged<int>? onRename;

  /// A right-click on the tab at an index, at a global position: its menu.
  final void Function(int index, Offset at)? onMenu;

  /// After the + button, such as the menu.
  final Widget? trailing;

  final List<TabInfo> tabs;
  final int active;
  final Translate tr;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onClose;

  /// Moves the tab at the first index to the second.
  final void Function(int from, int to) onMove;
  final VoidCallback onNew;

  /// The Open and Save buttons, before the list button; without them
  /// there are none. Save stands out while the active tab has unsaved
  /// changes.
  final VoidCallback? onOpen;
  final VoidCallback? onSave;

  /// Undo and Redo, after Save; null greys one out. Shown where there
  /// is room: always on a desktop, on a phone or tablet from [undoWidth]
  /// wide.
  final VoidCallback? onUndo;
  final VoidCallback? onRedo;

  /// How wide a touch screen's strip must be for Undo and Redo: not a
  /// phone in portrait, so its tabs keep their room.
  static const double undoWidth = 520;

  /// Shows the list of open files; without it there is no list button.
  final VoidCallback? onList;

  /// Taller on touch screens, for fingers.
  static double get height => touchPlatform ? 48 : 40;

  /// The buttons' style: narrower on touch screens, to leave the tabs
  /// room on a phone (as tall as the strip, so still easy to hit).
  static ButtonStyle? get buttonStyle => touchPlatform
      ? IconButton.styleFrom(
          fixedSize: const Size(40, 48),
          minimumSize: const Size(40, 48),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        )
      : null;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final _scroll = ScrollController();

  // The last tab clicked and when, to tell a double-click: the click
  // itself switches at once rather than waiting to see if one follows.
  int? _lastTap;
  DateTime _lastTapAt = DateTime(0);

  // Where the pointer last was on its way from a press on the strip.
  Offset? _pointer;

  // The last press on the strip's empty space and when: a second one
  // soon after is a double-click there, which opens a new tab.
  DateTime _blankAt = DateTime(0);

  void _blankDown(PointerDownEvent event) {
    final onTab = _keys.values.any((key) {
      final box = key.currentContext?.findRenderObject();
      return box is RenderBox &&
          box.attached &&
          box.paintBounds.contains(box.globalToLocal(event.position));
    });
    final now = DateTime.now();
    if (onTab) {
      _blankAt = DateTime(0);
    } else if (now.difference(_blankAt) <= kDoubleTapTimeout) {
      _blankAt = DateTime(0);
      widget.onNew();
    } else {
      _blankAt = now;
    }
  }

  void _tapped(int index) {
    final id = widget.tabs[index].id;
    final now = DateTime.now();
    final double =
        _lastTap == id && now.difference(_lastTapAt) <= kDoubleTapTimeout;
    _lastTap = double ? null : id;
    _lastTapAt = now;
    if (double && widget.onRename != null) {
      widget.onRename!(index);
    } else {
      widget.onSelect(index);
    }
  }

  final Map<int, GlobalKey> _keys = {};

  /// The mouse wheel's up and down move the tabs sideways; a sideways
  /// wheel, a touchpad or Shift+wheel already do, through the list.
  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    final delta = event.scrollDelta;
    if (delta.dx != 0 || delta.dy == 0) return;
    final position = _scroll.position;
    final target = (position.pixels + delta.dy).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _scroll.jumpTo(target),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls so the active tab is in view, after this frame's layout.
  void _revealActive() {
    final active = widget.active;
    if (active >= widget.tabs.length) return;
    final id = widget.tabs[active].id;
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(id, active, 3));
  }

  void _reveal(int id, int index, int tries) {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    final box = _keys[id]?.currentContext?.findRenderObject();
    if (box == null || !box.attached) {
      // Not built: the list builds only what is near the view. Jump
      // near it, then reveal it exactly once it is there.
      if (tries == 0) return;
      final count = widget.tabs.length;
      final total = position.maxScrollExtent + position.viewportDimension;
      final guess = total * index / count - position.viewportDimension / 2;
      _scroll.jumpTo(guess.clamp(0.0, position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _reveal(id, index, tries - 1),
      );
      return;
    }
    final viewport = RenderAbstractViewport.of(box);
    // The offsets that put the tab at the start and at the end of the
    // view; anything between them shows it whole. A tab wider than the
    // view (as in a first frame with no width yet) shows its start.
    final atStart = viewport.getOffsetToReveal(box, 0).offset;
    final atEnd = viewport.getOffsetToReveal(box, 1).offset;
    final shown = atEnd <= atStart
        ? position.pixels.clamp(atEnd, atStart)
        : atStart;
    final target = shown.clamp(0.0, position.maxScrollExtent);
    if ((target - position.pixels).abs() > 0.5) {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    }
  }

  bool get _activeDirty =>
      widget.active >= 0 &&
      widget.active < widget.tabs.length &&
      widget.tabs[widget.active].dirty;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    _keys.removeWhere((id, _) => !widget.tabs.any((t) => t.id == id));
    _revealActive();
    return Material(
      key: const Key('tab-strip-bar'),
      // As the key bar at the bottom: the text sits between two bars of
      // one color, and a thin line (drawn inside, under the tabs too)
      // marks where it starts, so its highlighted first line never looks
      // part of the bar.
      color: scheme.surfaceContainerHigh,
      shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      child: SizedBox(
        height: TabStrip.height,
        // A narrow strip (a group in a split window) keeps room for its
        // tabs: Open and Save go first, then the list, all in the menus
        // too; + stays.
        child: LayoutBuilder(
          builder: (context, constraints) => _row(scheme, constraints.maxWidth),
        ),
      ),
    );
  }

  Widget _row(ColorScheme scheme, double width) {
    final roomy = width >= 320;
    final listed = width >= 200;
    final undo = roomy && (!touchPlatform || width >= TabStrip.undoWidth);
    return Row(
      children: [
        Expanded(
          // A double-click on the space after the tabs: a new tab.
          child: Listener(
            key: const Key('tab-strip-space'),
            behavior: HitTestBehavior.translucent,
            onPointerDown: _blankDown,
            onPointerSignal: _wheel,
            // Where a dragged tab is let go, to tell a drop outside.
            onPointerMove: (event) => _pointer = event.position,
            onPointerUp: (event) => _pointer = event.position,
            child: Scrollbar(
              key: const Key('tab-scroll-bar'),
              controller: _scroll,
              scrollbarOrientation: ScrollbarOrientation.bottom,
              thumbVisibility: !touchPlatform,
              interactive: true,
              thickness: touchPlatform ? 4 : 6,
              child: ReorderableListView.builder(
                scrollController: _scroll,
                scrollDirection: Axis.horizontal,
                buildDefaultDragHandles: false,
                itemCount: widget.tabs.length,
                onReorderItem: (from, to) {
                  final pointer = _pointer;
                  final box = context.findRenderObject();
                  if (widget.onDropOutside case final drop?
                      when pointer != null &&
                          box is RenderBox &&
                          !box.paintBounds.contains(
                            box.globalToLocal(pointer),
                          )) {
                    drop(from, pointer);
                  } else if (to != from) {
                    widget.onMove(from, to);
                  }
                },
                proxyDecorator: (child, index, animation) =>
                    Material(elevation: 4, color: scheme.surface, child: child),
                itemBuilder: (context, i) {
                  final tab = widget.tabs[i];
                  final key = _keys.putIfAbsent(tab.id, GlobalKey.new);
                  final child = _Tab(
                    key: key,
                    index: i,
                    info: tab,
                    active: i == widget.active,
                    focused: widget.focused,
                    tr: widget.tr,
                    onSelect: () => _tapped(i),
                    onClose: () => widget.onClose(i),
                    onMenu: widget.onMenu == null
                        ? null
                        : (at) => widget.onMenu!(i, at),
                  );
                  return KeyedSubtree(
                    key: ValueKey(tab.id),
                    // A mouse drags a tab at once; a finger needs a long
                    // press, so a swipe still scrolls the strip.
                    child: touchPlatform
                        ? ReorderableDelayedDragStartListener(
                            index: i,
                            child: child,
                          )
                        : ReorderableDragStartListener(index: i, child: child),
                  );
                },
              ),
            ),
          ),
        ),
        if (widget.onOpen case final onOpen? when roomy)
          IconButton(
            key: const Key('tab-open'),
            style: TabStrip.buttonStyle,
            icon: const Icon(Icons.folder_open_outlined),
            tooltip: widget.tr('tab-open'),
            onPressed: onOpen,
          ),
        if (widget.onSave case final onSave? when roomy)
          IconButton(
            key: const Key('tab-save'),
            style: TabStrip.buttonStyle,
            icon: const Icon(Icons.save_outlined),
            color: _activeDirty ? scheme.primary : null,
            isSelected: _activeDirty,
            tooltip: widget.tr('tab-save'),
            onPressed: onSave,
          ),
        if (undo) ...[
          IconButton(
            key: const Key('tab-undo'),
            style: TabStrip.buttonStyle,
            icon: const Icon(Icons.undo),
            tooltip: widget.tr('tab-undo'),
            onPressed: widget.onUndo,
          ),
          IconButton(
            key: const Key('tab-redo'),
            style: TabStrip.buttonStyle,
            icon: const Icon(Icons.redo),
            tooltip: widget.tr('tab-redo'),
            onPressed: widget.onRedo,
          ),
        ],
        if (widget.onList case final onList? when listed)
          IconButton(
            key: const Key('tab-list'),
            style: TabStrip.buttonStyle,
            icon: Badge.count(
              count: widget.tabs.length,
              child: const Icon(Icons.layers_outlined),
            ),
            tooltip: widget.tr('open-files-title'),
            onPressed: onList,
          ),
        IconButton(
          key: const Key('tab-new'),
          style: TabStrip.buttonStyle,
          icon: const Icon(Icons.add),
          tooltip: widget.tr('tab-new'),
          onPressed: widget.onNew,
        ),
        ?widget.trailing,
      ],
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    super.key,
    required this.index,
    required this.info,
    required this.active,
    required this.tr,
    required this.onSelect,
    required this.onClose,
    this.onMenu,
    this.focused = true,
  });

  final ValueChanged<Offset>? onMenu;
  final int index;
  final TabInfo info;
  final bool active;

  /// Its strip's group is the one being edited.
  final bool focused;
  final Translate tr;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = Text(
      info.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: active ? scheme.onSurface : scheme.onSurfaceVariant,
        fontWeight: active ? FontWeight.w600 : FontWeight.normal,
      ),
    );
    return Material(
      key: Key('tab-$index'),
      // Between the bar and the page: it stands out from the others
      // without glaring.
      color: active ? scheme.surfaceContainerLow : Colors.transparent,
      shape: Border(
        top: BorderSide(
          color: !active
              ? Colors.transparent
              : focused
              ? scheme.primary
              : scheme.outline,
          width: 2,
        ),
        right: BorderSide(color: scheme.outlineVariant, width: 0.5),
      ),
      child: InkWell(
        onTap: onSelect,
        // The middle button closes, as in browsers.
        onTertiaryTapUp: (_) => onClose(),
        onSecondaryTapUp: onMenu == null
            ? null
            : (details) => onMenu!(details.globalPosition),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: touchPlatform ? 120 : 96,
            maxWidth: 220,
          ),
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 12, end: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (info.readOnly)
                  Padding(
                    key: Key('tab-lock-$index'),
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.lock_outline,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (info.encrypted)
                  Padding(
                    key: Key('tab-encrypted-$index'),
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.vpn_key_outlined,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                Flexible(
                  // On a phone a long press drags the tab, so no tooltip.
                  child: info.path == null || touchPlatform
                      ? label
                      : Tooltip(
                          message: info.path,
                          waitDuration: const Duration(milliseconds: 600),
                          child: label,
                        ),
                ),
                if (info.dirty)
                  Padding(
                    key: Key('tab-dirty-$index'),
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(Icons.circle, size: 8, color: scheme.primary),
                  ),
                IconButton(
                  key: Key('tab-close-$index'),
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: tr('tab-close'),
                  // A finger gets the full 48 px target.
                  visualDensity: touchPlatform
                      ? VisualDensity.standard
                      : VisualDensity.compact,
                  onPressed: onClose,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
