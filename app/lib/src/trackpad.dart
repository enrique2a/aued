import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';

/// Two fingers on a laptop's touchpad, which Flutter sends as pan/zoom
/// events rather than as the wheel: they scroll the text as they move,
/// it glides on after a quick swipe, and a pinch zooms.
///
/// A swipe keeps to its main direction, so a crooked vertical swipe
/// doesn't shift the text sideways; a clearly diagonal one scrolls both
/// ways.
class TrackpadGesture {
  TrackpadGesture({
    required this.onScroll,
    this.onZoomStart,
    this.onZoom,
    this.onZoomEnd,
  });

  /// Scrolls by `delta` pixels: a positive `dy` goes down the document,
  /// a positive `dx` to the right.
  final void Function(Offset delta) onScroll;

  /// A pinch: it starts, the scale changes since its start, it ends.
  final void Function()? onZoomStart;
  final void Function(double scale)? onZoom;
  final void Function()? onZoomEnd;

  /// The fingers move this far before the swipe's direction is decided.
  static const lockDistance = 8.0;

  /// A pinch is this far from scale 1 (more once the text has scrolled).
  static const zoomThreshold = 0.1;
  static const zoomWhileScrolling = 0.25;

  /// Glides slower than this (pixels a second) don't start or end.
  static const minGlide = 60.0;
  static const maxGlide = 8000.0;

  /// How fast a glide slows: its speed falls by e in this many seconds.
  static const glideDecay = 0.33;

  /// Only the last movements count for a swipe's speed; fingers still
  /// for longer than `_still` before lifting don't glide.
  static const _recent = Duration(milliseconds: 100);
  static const _still = Duration(milliseconds: 50);

  bool _active = false;
  bool _zooming = false;
  bool _scrolled = false;

  /// Which way the swipe scrolls: (1, 0) sideways, (0, 1) up and down,
  /// (1, 1) both; null until decided.
  Offset? _axes;
  Offset _pending = Offset.zero;
  final List<(Duration, Offset)> _samples = [];

  Ticker? _ticker;
  Offset _velocity = Offset.zero;
  Duration _lastTick = Duration.zero;

  /// Whether the text is gliding after a swipe.
  bool get gliding => _ticker?.isActive ?? false;

  /// Whether a pinch is zooming.
  bool get zooming => _zooming;

  void start(PointerPanZoomStartEvent event) {
    stop();
    _active = true;
    _zooming = false;
    _scrolled = false;
    _axes = null;
    _pending = Offset.zero;
    _samples.clear();
  }

  void update(PointerPanZoomUpdateEvent event) {
    if (!_active) return;
    final scale = event.scale;
    if (!_zooming && onZoom != null && scale > 0) {
      final threshold = _scrolled ? zoomWhileScrolling : zoomThreshold;
      if ((scale - 1).abs() > threshold) {
        _zooming = true;
        onZoomStart?.call();
      }
    }
    if (_zooming) {
      if (scale > 0) onZoom?.call(scale);
      return;
    }
    // The fingers move the text: up shows what is below.
    final delta = -event.panDelta;
    if (delta == Offset.zero) return;
    _samples.add((event.timeStamp, delta));
    _samples.removeWhere((s) => event.timeStamp - s.$1 > _recent);
    if (_axes == null) {
      _pending += delta;
      if (_pending.distance < lockDistance) return;
      final dx = _pending.dx.abs();
      final dy = _pending.dy.abs();
      _axes = dx <= dy / 2
          ? const Offset(0, 1)
          : dy <= dx / 2
          ? const Offset(1, 0)
          : const Offset(1, 1);
      _scroll(_pending);
      _pending = Offset.zero;
      return;
    }
    _scroll(delta);
  }

  void end(PointerPanZoomEndEvent event) {
    if (!_active) return;
    _active = false;
    if (_zooming) {
      _zooming = false;
      onZoomEnd?.call();
      return;
    }
    final axes = _axes;
    if (axes == null || _samples.length < 2) return;
    if (event.timeStamp - _samples.last.$1 > _still) return;
    final span = _samples.last.$1 - _samples.first.$1;
    if (span <= Duration.zero) return;
    var moved = Offset.zero;
    for (final s in _samples.skip(1)) {
      moved += s.$2;
    }
    final seconds = span.inMicroseconds / Duration.microsecondsPerSecond;
    var velocity = _mask(moved / seconds, axes);
    if (velocity.distance < minGlide) return;
    if (velocity.distance > maxGlide) {
      velocity = velocity / velocity.distance * maxGlide;
    }
    _glide(velocity);
  }

  /// Stops a glide: on a touch, click, key or new scroll.
  void stop() {
    _ticker?.stop();
    _velocity = Offset.zero;
  }

  void dispose() {
    _ticker?.dispose();
    _ticker = null;
  }

  static Offset _mask(Offset delta, Offset axes) =>
      Offset(delta.dx * axes.dx, delta.dy * axes.dy);

  void _scroll(Offset delta) {
    final masked = _mask(delta, _axes!);
    if (masked == Offset.zero) return;
    _scrolled = true;
    onScroll(masked);
  }

  void _glide(Offset velocity) {
    _velocity = velocity;
    _lastTick = Duration.zero;
    final ticker = _ticker ??= Ticker(_tick, debugLabel: 'trackpad glide');
    ticker.stop();
    ticker.start();
  }

  void _tick(Duration elapsed) {
    final seconds =
        (elapsed - _lastTick).inMicroseconds / Duration.microsecondsPerSecond;
    _lastTick = elapsed;
    if (seconds <= 0) return;
    // Exponential slowing: the distance covered in this frame.
    final fall = math.exp(-seconds / glideDecay);
    final step = _velocity * glideDecay * (1 - fall);
    _velocity *= fall;
    if (step != Offset.zero) onScroll(step);
    if (_velocity.distance < minGlide) stop();
  }
}
