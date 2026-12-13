import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The vertical scroll bar at the right of the text, drawn by aued: the
/// editor isn't a Flutter scrollable, so Material's Scrollbar can't be used.
///
/// With a mouse it is always there: dragging the thumb scrolls, and
/// pressing the track above or below it moves a screen at a time,
/// repeating while held. On touch screens it shows while the view moves
/// and fades after a moment; its thumb has a finger-sized target.
class DocumentScrollBar extends StatefulWidget {
  const DocumentScrollBar({
    super.key,
    required this.position,
    required this.extent,
    required this.touch,
    required this.onJump,
    required this.onPage,
    required this.label,
  });

  /// Where the view is: 0 at the start of the document, 1 at its end.
  final double position;

  /// How much of the document is on screen, 0 to 1; 1 (all of it) shows
  /// no thumb.
  final double extent;

  final bool touch;

  /// Asks for the view at a position, 0 to 1, while the thumb is dragged.
  final ValueChanged<double> onJump;

  /// Asks for a screen up (-1) or down (1), from the track.
  final ValueChanged<int> onPage;

  /// The text shown beside the thumb while dragging, for a position.
  final String Function(double position) label;

  /// The bar's width with a mouse; the text leaves room for it.
  static const double width = 12;

  /// The width that takes touches on a touch screen, over the text.
  static const double touchWidth = 48;

  static const double minThumb = 32;
  static const double minTouchThumb = 48;

  /// How long the bar stays after the view stops moving, on touch.
  static const Duration fadeAfter = Duration(milliseconds: 1500);

  @override
  State<DocumentScrollBar> createState() => DocumentScrollBarState();
}

class DocumentScrollBarState extends State<DocumentScrollBar> {
  /// On touch: whether the bar is showing.
  bool _shown = false;
  Timer? _fade;

  bool _hover = false;

  /// While dragging: where in the thumb it was grabbed.
  double? _grab;

  /// While the track is held: the screens it moves, one now and then.
  Timer? _repeat;
  double _trackY = 0;

  /// Whether the bar is showing; for tests.
  @visibleForTesting
  bool get shown => !widget.touch || _shown || _grab != null;

  @override
  void didUpdateWidget(DocumentScrollBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.touch && (widget.position - oldWidget.position).abs() > 1e-9) {
      _show();
    }
  }

  @override
  void dispose() {
    _fade?.cancel();
    _repeat?.cancel();
    super.dispose();
  }

  void _show() {
    _fade?.cancel();
    if (!_shown) setState(() => _shown = true);
    _fade = Timer(DocumentScrollBar.fadeAfter, () {
      if (mounted && _grab == null) setState(() => _shown = false);
    });
  }

  bool get _scrolls => widget.extent < 1;

  double _thumbHeight(double track) {
    final min = widget.touch
        ? DocumentScrollBar.minTouchThumb
        : DocumentScrollBar.minThumb;
    return math.min(track, math.max(min, track * widget.extent));
  }

  double _thumbTop(double track) =>
      widget.position.clamp(0.0, 1.0) * (track - _thumbHeight(track));

  void _down(PointerDownEvent e, double track) {
    if (!_scrolls) return;
    final top = _thumbTop(track);
    final y = e.localPosition.dy;
    if (y >= top && y <= top + _thumbHeight(track)) {
      setState(() => _grab = y - top);
      return;
    }
    if (widget.touch) return;
    // The track: a screen towards the pointer, then more while held.
    _trackY = y;
    _pageTowards(track);
    _repeat = Timer(const Duration(milliseconds: 400), () {
      _repeat = Timer.periodic(
        const Duration(milliseconds: 60),
        (_) => _pageTowards(track),
      );
    });
  }

  void _pageTowards(double track) {
    final top = _thumbTop(track);
    if (_trackY < top) {
      widget.onPage(-1);
    } else if (_trackY > top + _thumbHeight(track)) {
      widget.onPage(1);
    } else {
      _repeat?.cancel();
    }
  }

  void _move(PointerMoveEvent e, double track) {
    final grab = _grab;
    if (grab == null) return;
    final room = track - _thumbHeight(track);
    if (room <= 0) return;
    widget.onJump(((e.localPosition.dy - grab) / room).clamp(0.0, 1.0));
  }

  void _up() {
    _repeat?.cancel();
    if (_grab != null) {
      setState(() => _grab = null);
      if (widget.touch) _show();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final touch = widget.touch;
    return LayoutBuilder(
      builder: (context, constraints) {
        final track = constraints.maxHeight;
        final thumbH = _thumbHeight(track);
        final top = _thumbTop(track);
        final active = _grab != null || _hover;
        final thumbWidth = touch ? (_grab != null ? 10.0 : 6.0) : 8.0;
        final thumb = Container(
          key: const Key('scroll-thumb'),
          width: thumbWidth,
          height: thumbH,
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: active ? 0.55 : 0.3),
            borderRadius: BorderRadius.circular(thumbWidth / 2),
          ),
        );
        final grab = _grab;
        final bar = SizedBox(
          width: touch ? DocumentScrollBar.touchWidth : DocumentScrollBar.width,
          height: track,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (!touch)
                Positioned.fill(
                  child: ColoredBox(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                  ),
                ),
              if (_scrolls)
                Positioned(
                  top: top,
                  right: touch ? 4 : 2,
                  child: MouseRegion(
                    onEnter: (_) => setState(() => _hover = true),
                    onExit: (_) => setState(() => _hover = false),
                    child: touch
                        // A finger-sized target around the thin thumb.
                        ? ColoredBox(
                            color: Colors.transparent,
                            child: SizedBox(
                              width: DocumentScrollBar.touchWidth - 4,
                              height: thumbH,
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: thumb,
                              ),
                            ),
                          )
                        : thumb,
                  ),
                ),
              if (grab != null)
                Positioned(
                  top: math.max(0, top + thumbH / 2 - 16),
                  right:
                      (touch
                          ? DocumentScrollBar.touchWidth
                          : DocumentScrollBar.width) +
                      8,
                  child: _Label(widget.label(widget.position)),
                ),
            ],
          ),
        );
        return IgnorePointer(
          ignoring: touch && !shown,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: Listener(
              // On touch only the thumb takes touches; elsewhere they go
              // on to the text.
              behavior: touch
                  ? HitTestBehavior.deferToChild
                  : HitTestBehavior.opaque,
              onPointerDown: (e) => _down(e, track),
              onPointerMove: (e) => _move(e, track),
              onPointerUp: (_) => _up(),
              onPointerCancel: (_) => _up(),
              child: bar,
            ),
          ),
        );
      },
    );
  }
}

/// The line shown beside the thumb while dragging.
class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const Key('scroll-label'),
      color: scheme.inverseSurface,
      borderRadius: BorderRadius.circular(6),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          text,
          softWrap: false,
          style: TextStyle(color: scheme.onInverseSurface),
        ),
      ),
    );
  }
}
