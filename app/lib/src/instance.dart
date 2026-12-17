// One aued per screen or session (desktops): a later launch on the same
// screen hands its command line to the running aued (through the
// runner: GApplication on Linux, a window message on Windows) and quits;
// one in another session or on another screen may ask the aued there to
// close and bring its tabs here.

import 'dart:io';

import 'package:flutter/services.dart';

import 'aued_ffi.dart';

/// The command lines later launches on this screen hand over.
class Instance {
  const Instance();

  static const _channel = MethodChannel('aued/instance');

  /// Calls `handle` with each command line handed over, its paths made
  /// absolute against the folder that launch started in; null stops.
  void onOpen(void Function(List<String> args)? handle) {
    _channel.setMethodCallHandler(
      handle == null
          ? null
          : (call) async {
              if (call.method != 'open') return;
              final map = call.arguments as Map<Object?, Object?>;
              final args = [
                for (final a in map['args']! as List<Object?>) a! as String,
              ];
              handle(resolveArgs(args, map['cwd']! as String));
            },
    );
  }
}

/// `args` with each relative path made absolute against `cwd`; options
/// (`-r`) stay as they are.
List<String> resolveArgs(List<String> args, String cwd) => [
  for (final a in args)
    if (a.startsWith('-') || a.isEmpty || File(a).isAbsolute || cwd.isEmpty)
      a
    else
      File('$cwd${Platform.pathSeparator}$a').path,
];

/// auds running in other sessions or on other screens, by the unsaved
/// folders they hold beside the settings file `settings`.
class OtherSessions {
  const OtherSessions(this.lib, this.settings);

  final AuedLib lib;
  final String settings;

  /// The folders held by other running auds.
  List<int> held() => lib.unsavedOthers(settings);

  /// Asks the aued holding folder `n` to keep its changes and close.
  /// Throws [AuedFileException].
  void askToQuit(int n) => lib.askToQuit(settings, n);

  /// How the aued asked to close folder `n` is doing.
  QuitState state(int n) => lib.quitState(settings, n);
}
