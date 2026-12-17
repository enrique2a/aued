import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A rectangle in the window system's units (on Linux logical pixels, on
/// Windows physical ones); the same units throughout, so it doesn't
/// matter which.
typedef Box = ({double x, double y, double width, double height});

/// Where the window is, how it is shown, and the screen's usable area
/// (without task bars) where it is.
typedef WindowState = ({Box frame, bool maximized, bool fullscreen, Box work});

/// Sizing the app's own window, for when its borders can't be dragged
/// (over RDP, say). Desktop only.
abstract interface class WindowControl {
  Future<WindowState> state();
  Future<void> maximize();

  /// Back from maximized or full screen.
  Future<void> restore();
  Future<void> setFullscreen(bool on);
  Future<void> setBounds(Box box);
}

/// Ends the app. On Windows (`windows`, by default when running there)
/// the runner destroys its window, as its close button does: Flutter's
/// exitApplication ends the message loop first there, and the engine,
/// shut down after it, never finishes. Elsewhere, exitApplication.
Future<void> quitApp({bool? windows}) async {
  if (windows ?? Platform.isWindows) {
    await const MethodChannel('aued/window').invokeMethod<void>('quit');
  } else {
    await ServicesBinding.instance.exitApplication(AppExitType.required);
  }
}

/// The window through the runner's `aued/window` channel (my_application.cc
/// on Linux, flutter_window.cpp on Windows).
class NativeWindow implements WindowControl {
  const NativeWindow();

  static const _channel = MethodChannel('aued/window');

  static Box _box(Map<Object?, Object?> m, String prefix) => (
    x: (m['${prefix}x']! as num).toDouble(),
    y: (m['${prefix}y']! as num).toDouble(),
    width: (m['${prefix}width']! as num).toDouble(),
    height: (m['${prefix}height']! as num).toDouble(),
  );

  @override
  Future<WindowState> state() async {
    final m = (await _channel.invokeMapMethod<Object?, Object?>('state'))!;
    return (
      frame: _box(m, ''),
      maximized: m['maximized'] == true,
      fullscreen: m['fullscreen'] == true,
      work: _box(m, 'work_'),
    );
  }

  @override
  Future<void> maximize() => _channel.invokeMethod('maximize');

  @override
  Future<void> restore() => _channel.invokeMethod('restore');

  @override
  Future<void> setFullscreen(bool on) =>
      _channel.invokeMethod('setFullscreen', on);

  @override
  Future<void> setBounds(Box box) => _channel.invokeMethod('setBounds', {
    'x': box.x.round(),
    'y': box.y.round(),
    'width': box.width.round(),
    'height': box.height.round(),
  });
}

/// The smallest a window gets from "Smaller".
const double minWidth = 480, minHeight = 320;

/// `box` moved, and shrunk if needed, to lie inside `work`.
Box keepInside(Box box, Box work) {
  final width = math.min(box.width, work.width);
  final height = math.min(box.height, work.height);
  return (
    x: box.x.clamp(work.x, work.x + work.width - width).toDouble(),
    y: box.y.clamp(work.y, work.y + work.height - height).toDouble(),
    width: width,
    height: height,
  );
}

/// `frame` grown (`step` > 0) or shrunk by `step` of the screen's size,
/// about the same center, kept inside `work` and no smaller than the
/// minimum.
Box resized(Box frame, Box work, double step) {
  final width = (frame.width + step * work.width)
      .clamp(math.min(minWidth, work.width), work.width)
      .toDouble();
  final height = (frame.height + step * work.height)
      .clamp(math.min(minHeight, work.height), work.height)
      .toDouble();
  return keepInside((
    x: frame.x + (frame.width - width) / 2,
    y: frame.y + (frame.height - height) / 2,
    width: width,
    height: height,
  ), work);
}

/// How far "Move" goes each time, as a part of the screen's size.
const double moveStep = 0.05;

/// `frame` moved by `dx` and `dy` steps of the screen's size (negative
/// for left and up), kept inside `work`.
Box moved(Box frame, Box work, int dx, int dy) => keepInside((
  x: frame.x + dx * moveStep * work.width,
  y: frame.y + dy * moveStep * work.height,
  width: frame.width,
  height: frame.height,
), work);

/// `frame` in the middle of `work`, shrunk if it doesn't fit.
Box centered(Box frame, Box work) {
  final width = math.min(frame.width, work.width);
  final height = math.min(frame.height, work.height);
  return (
    x: work.x + (work.width - width) / 2,
    y: work.y + (work.height - height) / 2,
    width: width,
    height: height,
  );
}

/// A saved size such as "1280x720", centered in `work` and no larger than
/// it (the screen may be smaller now, as over RDP); null if `saved` isn't
/// a size.
Box? savedBox(String saved, Box work) {
  final m = RegExp(r'^(\d+)x(\d+)$').firstMatch(saved.trim());
  if (m == null) return null;
  final width = math.min(double.parse(m[1]!), work.width);
  final height = math.min(double.parse(m[2]!), work.height);
  if (width < 100 || height < 100) return null;
  return (
    x: work.x + (work.width - width) / 2,
    y: work.y + (work.height - height) / 2,
    width: width,
    height: height,
  );
}

/// Settings keys.
const sizeKey = 'window', maximizedKey = 'window-maximized';

/// Opens the window as it was last time: the saved size (centered, fitted
/// to this screen) and maximized if it was. Problems leave it as it is.
Future<void> restoreWindow(
  WindowControl window,
  String Function(String key) setting,
) async {
  try {
    final state = await window.state();
    final box = savedBox(setting(sizeKey), state.work);
    if (box != null) await window.setBounds(box);
    if (setting(maximizedKey) == 'yes') await window.maximize();
  } on Object {
    // A runner without the channel: keep its default size.
  }
}

/// Saves the window's size and whether it is maximized, a moment after it
/// changes; full screen is not saved, nor the size while maximized.
class WindowKeeper with WidgetsBindingObserver {
  WindowKeeper(this.window, this.save) {
    WidgetsBinding.instance.addObserver(this);
  }

  final WindowControl window;

  /// Writes one setting.
  final void Function(String key, String value) save;

  Timer? _timer;
  final _saved = <String, String>{};

  @override
  void didChangeMetrics() {
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 1), () => unawaited(saveNow()));
  }

  /// Saves what changed since the last save.
  Future<void> saveNow() async {
    final WindowState state;
    try {
      state = await window.state();
    } on Object {
      return;
    }
    if (state.fullscreen) return;
    void put(String key, String value) {
      if (_saved[key] == value) return;
      try {
        save(key, value);
        _saved[key] = value;
      } on Object {
        // Not saved; it will be tried again on the next change.
      }
    }

    put(maximizedKey, state.maximized ? 'yes' : 'no');
    if (!state.maximized) {
      final f = state.frame;
      put(sizeKey, '${f.width.round()}x${f.height.round()}');
    }
  }

  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}
