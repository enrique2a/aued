part of 'editor_view.dart';

/// Where the view that isn't being edited is scrolled to in its tab (by
/// tab id): kept by the editor, which swaps it with its own when the
/// focus goes over.
class _ViewScroll {
  _ViewScroll(
    this.tabId, [
    this.topLine = 0,
    this.topOffset = 0,
    this.scrollX = 0,
  ]);

  final int tabId;
  int topLine;
  double topOffset;
  double scrollX;
}

/// The view that isn't being edited, when the window is split: its tab
/// drawn from its own place, with its own cursor (dimmed) and selection.
/// The wheel, a finger, two on a touchpad or its scroll bar scroll it; a tap or click edits
/// there, the cursor where it was tapped.
class _OtherView extends StatefulWidget {
  const _OtherView({
    super.key,
    required this.ws,
    required this.view,
    required this.scroll,
    required this.style,
    required this.colors,
    required this.wrap,
    required this.gutter,
    required this.numberStyle,
    required this.numbers,
    required this.numberGap,
    this.selectionMatches = const [],
    required this.onActivate,
    required this.imageOf,
  });

  final Workspace ws;

  /// Which of the two views it is.
  final int view;
  final _ViewScroll scroll;
  final TextStyle style;
  final _Colors colors;
  final bool wrap;

  /// The line numbers' column, as the editor has it: its width for a
  /// number of lines, the numbers' style, whether they are drawn, and
  /// the space after them.
  final double Function(int lines) gutter;
  final TextStyle numberStyle;
  final bool numbers;
  final double numberGap;

  /// The edited view's selection matches, when this view shows the same
  /// tab.
  final List<(int, int)> selectionMatches;

  /// Edits in this view, with the cursor at this document position.
  final ValueChanged<int> onActivate;

  /// The image an image line of this view's tab shows, once ready.
  final ui.Image? Function(String text) imageOf;

  @override
  State<_OtherView> createState() => _OtherViewState();
}

class _OtherViewState extends State<_OtherView> {
  /// Lines laid out for this frame; the text may change between frames.
  final Map<int, TextPainter> _painters = {};
  final Map<int, String> _texts = {};
  double _width = 1;
  double _height = 0;
  double _gutter = 0;
  Offset? _down;

  int get _tab => widget.ws.viewTab(widget.view) ?? 0;
  int get _count => widget.ws.tabLineCount(_tab);
  _ViewScroll get _s => widget.scroll;

  /// Two fingers on a touchpad scroll it, as in the editor.
  late final _trackpad = TrackpadGesture(
    onScroll: (delta) {
      if (!mounted) return;
      setState(() {
        _scrollBy(delta.dy);
        _scrollSideways(delta.dx);
      });
    },
  );

  @override
  void dispose() {
    _trackpad.dispose();
    _forget();
    super.dispose();
  }

  void _forget() {
    for (final p in _painters.values) {
      p.dispose();
    }
    _painters.clear();
    _texts.clear();
    _images.clear();
  }

  String _text(int line) => _texts[line] ??= widget.ws.tabLineText(_tab, line);

  /// The image each laid-out line shows, by line.
  final Map<int, ui.Image> _images = {};
  double _pixelRatio = 1;

  TextPainter _painter(int line) => _painters[line] ??= () {
    final text = _text(line);
    final image = widget.imageOf(text);
    if (image != null) _images[line] = image;
    return layoutLine(
      TextSpan(text: text, style: widget.style),
      maxWidth: widget.wrap ? _width : double.infinity,
      image: image,
      size: image == null
          ? Size.zero
          : imageSize(image, _width - 4, _pixelRatio),
    );
  }();

  /// Moves the top by `dy` pixels, as the editor scrolls: not past the
  /// start, and not so far that the last line leaves the bottom.
  void _scrollBy(double dy) {
    final count = _count;
    _s.topOffset += dy;
    while (_s.topOffset < 0 && _s.topLine > 0) {
      _s.topLine--;
      _s.topOffset += _painter(_s.topLine).height;
    }
    if (_s.topOffset < 0) _s.topOffset = 0;
    while (_s.topLine < count - 1 &&
        _s.topOffset >= _painter(_s.topLine).height) {
      _s.topOffset -= _painter(_s.topLine).height;
      _s.topLine++;
    }
    var below = -_s.topOffset;
    for (var l = _s.topLine; l < count && below < _height; l++) {
      below += _painter(l).height;
    }
    if (below < _height && (_s.topLine > 0 || _s.topOffset > 0)) {
      final back = _height - below;
      _s.topOffset -= back;
      while (_s.topOffset < 0 && _s.topLine > 0) {
        _s.topLine--;
        _s.topOffset += _painter(_s.topLine).height;
      }
      if (_s.topOffset < 0) _s.topOffset = 0;
    }
  }

  void _scrollSideways(double dx) {
    if (widget.wrap) return;
    _s.scrollX = math.max(0, _s.scrollX + dx);
  }

  List<_Visible> _visible() {
    final count = _count;
    final lines = <_Visible>[];
    var y = -_s.topOffset;
    for (var l = _s.topLine; l < count && y < _height; l++) {
      final p = _painter(l);
      lines.add(
        _Visible(
          l,
          y,
          p,
          _text(l),
          widget.ws.tabLineStart(_tab, l),
          image: _images[l],
        ),
      );
      y += p.height;
    }
    return lines;
  }

  /// The document position at `point`.
  int _positionAt(Offset point) {
    final visible = _visible();
    if (visible.isEmpty) return 0;
    var v = visible.last;
    for (final line in visible) {
      if (point.dy < line.y + line.painter.height) {
        v = line;
        break;
      }
    }
    final inside = Offset(
      point.dx - _gutter + _s.scrollX,
      (point.dy - v.y).clamp(0, v.painter.height - 1),
    );
    final offset = v.painter.getPositionForOffset(inside).offset;
    return v.start + utf16ToChar(v.text, offset);
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    _trackpad.stop();
    setState(() {
      final sideways = HardwareKeyboard.instance.isShiftPressed && !widget.wrap;
      if (sideways) {
        _scrollSideways(event.scrollDelta.dy);
      } else {
        _scrollBy(event.scrollDelta.dy);
        _scrollSideways(event.scrollDelta.dx);
      }
    });
  }

  void _onMove(PointerMoveEvent event) {
    if (event.kind == PointerDeviceKind.mouse) return;
    setState(() {
      _scrollBy(-event.delta.dy);
      _scrollSideways(-event.delta.dx);
    });
  }

  void _onUp(PointerUpEvent event) {
    final down = _down;
    _down = null;
    // A tap, not the end of a drag that scrolled.
    if (down == null || (event.localPosition - down).distance > 12) return;
    widget.onActivate(_positionAt(event.localPosition));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _forget();
      _pixelRatio = MediaQuery.devicePixelRatioOf(context);
      final ws = widget.ws;
      final tab = _tab;
      final count = _count;
      _gutter = widget.gutter(count);
      final touch = touchPlatform;
      final barWidth = touch ? 0.0 : DocumentScrollBar.width;
      _width = math.max(constraints.maxWidth - _gutter - 8 - barWidth, 1.0);
      _height = constraints.maxHeight;
      if (_s.topLine >= count) {
        _s.topLine = count - 1;
        _s.topOffset = 0;
      }
      // An edit in the other view can leave this one past the end.
      _scrollBy(0);
      final visible = _visible();
      final (cursor, mark) = ws.viewCaret(widget.view) ?? (0, null);
      final cursorLine = ws.tabLineOf(tab, cursor);
      Rect? caret;
      for (final v in visible) {
        if (v.line != cursorLine) continue;
        final col = cursor - v.start;
        final at = v.painter.getOffsetForCaret(
          TextPosition(offset: charToUtf16(v.text, col)),
          Rect.zero,
        );
        caret = Rect.fromLTWH(
          _gutter + at.dx - _s.scrollX,
          v.y + at.dy,
          2,
          v.painter.preferredLineHeight,
        );
      }
      final c = widget.colors;
      final dimmed = _Colors(
        gutter: c.gutter,
        selection: c.selection.withValues(alpha: c.selection.a * 0.6),
        caret: c.caret.withValues(alpha: 0.35),
        match: c.match,
        currentMatch: c.currentMatch,
        currentNumber: c.currentNumber,
        selectionMatch: c.selectionMatch,
      );
      final last = visible.isEmpty ? null : visible.last;
      final fits =
          _s.topLine == 0 &&
          _s.topOffset == 0 &&
          last != null &&
          last.line == count - 1 &&
          last.y + last.painter.height <= _height;
      final maxTop = math.max(count - visible.length, 1);
      return Stack(
        children: [
          Positioned.fill(
            right: barWidth,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerSignal: _onSignal,
              onPointerPanZoomStart: _trackpad.start,
              onPointerPanZoomUpdate: _trackpad.update,
              onPointerPanZoomEnd: _trackpad.end,
              onPointerDown: (e) {
                _trackpad.stop();
                _down = e.localPosition;
              },
              onPointerMove: _onMove,
              onPointerUp: _onUp,
              onPointerCancel: (_) => _down = null,
              child: CustomPaint(
                size: Size.infinite,
                painter: _EditorPainter(
                  lines: visible,
                  gutterWidth: _gutter,
                  scrollX: _s.scrollX,
                  selection: mark == null
                      ? null
                      : (math.min(mark, cursor), math.max(mark, cursor)),
                  block: {
                    for (final v in visible)
                      v.line: ?ws.viewBlockRange(widget.view, v.line),
                  },
                  caret: caret,
                  colors: dimmed,
                  textStyle: widget.numberStyle,
                  numbers: widget.numbers,
                  numberGap: widget.numberGap,
                  others: widget.selectionMatches,
                  currentLine: cursorLine,
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            child: DocumentScrollBar(
              key: const Key('other-scroll-bar'),
              position: fits ? 0 : (_s.topLine / maxTop).clamp(0.0, 1.0),
              extent: fits ? 1 : (visible.length / count).clamp(0.0, 1.0),
              touch: touch,
              onJump: (p) => setState(() {
                _s.topLine = (p * maxTop).floor().clamp(0, count - 1);
                _s.topOffset = 0;
              }),
              onPage: (d) => setState(() => _scrollBy(d * _height * 0.9)),
              cursorMark: (cursorLine + 0.5) / count,
            ),
          ),
        ],
      );
    },
  );
}
