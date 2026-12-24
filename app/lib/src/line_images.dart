import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/widgets.dart' show SizedBox, WidgetSpan;

/// Images that image lines (`![…](path)`, see aued-core's `images`)
/// show, read (and decrypted, in an encrypted tab) and decoded once each,
/// off the frame: `image` gives null until one is ready, then `onLoaded`
/// runs so the lines are laid out again with it. One that can't be read,
/// opened or decoded stays null, and its line shows as text only.
///
/// They are read one at a time: a password's image takes about a second
/// and much memory to open, and a page of them at once would take that
/// many times the memory.
class LineImages {
  LineImages(this.onLoaded);

  final void Function() onLoaded;
  final Map<String, ui.Image?> _done = {};
  final Set<String> _loading = {};
  Future<void> _queue = Future.value();
  bool _disposed = false;

  /// The image at `path`, if it is ready; if not, asks for it, read with
  /// `read` (its bytes, or null for none).
  ui.Image? image(String path, Future<Uint8List?> Function() read) {
    if (_done.containsKey(path)) return _done[path];
    if (_loading.add(path)) {
      _queue = _queue.then((_) => _load(path, read));
    }
    return null;
  }

  Future<void> _load(String path, Future<Uint8List?> Function() read) async {
    ui.Image? image;
    try {
      final bytes = _disposed ? null : await read();
      if (bytes != null && !_disposed) {
        final codec = await ui.instantiateImageCodec(bytes);
        image = (await codec.getNextFrame()).image;
        codec.dispose();
      }
    } on Object {
      image = null;
    }
    _loading.remove(path);
    if (_disposed) {
      image?.dispose();
      return;
    }
    _done[path] = image;
    if (image != null) onLoaded();
  }

  void dispose() {
    _disposed = true;
    for (final image in _done.values) {
      image?.dispose();
    }
    _done.clear();
  }
}

/// The tallest an image is shown, in logical pixels.
const maxImageHeight = 600.0;

/// The size `image` is shown at: its own (in logical pixels at
/// `pixelRatio`), made smaller to fit `width` and [maxImageHeight].
Size imageSize(ui.Image image, double width, double pixelRatio) {
  var w = image.width / pixelRatio;
  var h = image.height / pixelRatio;
  final scale = math.min(
    1.0,
    math.min(math.max(width, 1) / w, maxImageHeight / h),
  );
  w *= scale;
  h *= scale;
  return Size(math.max(w, 1), math.max(h, 1));
}

/// Lays out a line's `span`, with `image` (if any) on a row of its own
/// below the text at `size`. `maxWidth` as for [TextPainter.layout].
TextPainter layoutLine(
  TextSpan span, {
  required double maxWidth,
  ui.Image? image,
  Size size = Size.zero,
}) {
  if (image == null) {
    return TextPainter(text: span, textDirection: TextDirection.ltr)
      ..layout(maxWidth: maxWidth);
  }
  final painter = TextPainter(
    text: TextSpan(
      style: span.style,
      children: [
        TextSpan(text: span.text, children: span.children),
        const TextSpan(text: '\n'),
        const WidgetSpan(child: SizedBox.shrink()),
      ],
    ),
    textDirection: TextDirection.ltr,
  );
  painter.setPlaceholderDimensions([
    PlaceholderDimensions(size: size, alignment: ui.PlaceholderAlignment.top),
  ]);
  return painter..layout(maxWidth: maxWidth);
}

/// How tall the line's text is, without the image below it.
double textHeightOf(TextPainter painter) {
  final boxes = painter.inlinePlaceholderBoxes;
  return boxes == null || boxes.isEmpty ? painter.height : boxes.first.top;
}

/// Draws `image` where its line laid out room for it, the line drawn at
/// `origin`; dimmed by `tint` (such as the selection's color) if given.
void paintLineImage(
  Canvas canvas,
  TextPainter painter,
  Offset origin,
  ui.Image image, {
  Color? tint,
}) {
  final boxes = painter.inlinePlaceholderBoxes;
  if (boxes == null || boxes.isEmpty) return;
  final to = boxes.first.toRect().shift(origin);
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    to,
    Paint()..filterQuality = FilterQuality.medium,
  );
  if (tint != null) canvas.drawRect(to, Paint()..color = tint);
}
