// Opening a folder in the system's file manager, on desktops: for the
// settings folder and a file's containing folder.

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'paths.dart';

/// Starts a program with its arguments, not waiting for it to end.
typedef Launcher = Future<void> Function(String program, List<String> args);

/// How folders are opened; tests put their own in its place.
Launcher launchFolder = (program, args) async {
  await Process.start(program, args, mode: ProcessStartMode.detached);
};

/// The program that shows a folder in the system's file manager, on
/// desktops; null on phones, where there is none to open.
String? folderOpener(TargetPlatform platform) => switch (platform) {
  TargetPlatform.windows => 'explorer',
  TargetPlatform.macOS => 'open',
  TargetPlatform.linux => 'xdg-open',
  _ => null,
};

/// The program and arguments that show `file`'s folder with the file
/// selected (only the folder on Linux, where there is no common way to
/// select it); null on phones.
(String, List<String>)? revealCommand(TargetPlatform platform, String file) =>
    switch (platform) {
      // "/select," and the path apart: explorer takes the path after the
      // comma, quoted when it has spaces.
      TargetPlatform.windows => ('explorer', ['/select,', file]),
      TargetPlatform.macOS => ('open', ['-R', file]),
      TargetPlatform.linux => ('xdg-open', [folderOf(file)]),
      _ => null,
    };

/// A launcher's failure, as the status line says it.
String launchError(Object e) => e is ProcessException ? e.message : '$e';
