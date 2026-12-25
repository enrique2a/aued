import 'package:flutter/services.dart';

/// An image on the clipboard: its bytes, and their kind as a file
/// extension (`png`, `jpg`, `bmp`…).
typedef ClipboardImage = ({Uint8List bytes, String type});

const _channel = MethodChannel('aued/clipboard');

/// The image on the clipboard, such as a screenshot, which Flutter's own
/// clipboard can't read: asked of the runner's `aued/clipboard` channel
/// (my_application.cc on Linux, flutter_window.cpp on Windows,
/// MainActivity.kt on Android). Null if there is none, or no such
/// channel here.
Future<ClipboardImage?> clipboardImage() async {
  try {
    final result = await _channel.invokeMapMethod<String, Object?>('image');
    final bytes = result?['bytes'];
    final type = result?['type'];
    if (bytes is! Uint8List || bytes.isEmpty || type is! String) return null;
    return (bytes: bytes, type: type);
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// Puts an image's `bytes` on the system clipboard, `type` saying their
/// kind as a file extension (`png`, `jpg`…), for other programs to paste:
/// through the same channel. False if the clipboard didn't take it, or
/// there is no such channel here.
Future<bool> copyClipboardImage(Uint8List bytes, String type) async {
  try {
    final copied = await _channel.invokeMethod<bool>('copyImage', {
      'bytes': bytes,
      'type': type,
    });
    return copied ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// The kind of the image at `path` as a file extension, lower case and
/// without a final `.age`: `png` for `a.PNG.age`; `jpeg` is `jpg`.
String imageType(String path) {
  final name = path.toLowerCase();
  final plain = name.endsWith('.age')
      ? name.substring(0, name.length - 4)
      : name;
  final dot = plain.lastIndexOf('.');
  final type = dot < 0 ? '' : plain.substring(dot + 1);
  return type == 'jpeg' ? 'jpg' : type;
}

/// The name a pasted image is saved as: `screenshot-` and when, such as
/// `screenshot-2026-12-23-10-15-00.png`.
String pastedImageName(DateTime when, String type) {
  String two(int n) => n.toString().padLeft(2, '0');
  final day = '${when.year}-${two(when.month)}-${two(when.day)}';
  final time = '${two(when.hour)}-${two(when.minute)}-${two(when.second)}';
  return 'screenshot-$day-$time.$type';
}
