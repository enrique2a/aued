import 'package:flutter/services.dart';

/// Android's shared storage: the app reads and writes files by path, as
/// on the desktop, once the user grants "All files access". The answers
/// come from MainActivity.kt.
class Storage {
  const Storage();

  static const _channel = MethodChannel('aued/storage');

  /// Whether the shared storage can be read and written.
  Future<bool> hasAccess() async =>
      await _channel.invokeMethod<bool>('hasAccess') ?? false;

  /// Asks for access (the system's own screen); whether it was given.
  Future<bool> requestAccess() async =>
      await _channel.invokeMethod<bool>('requestAccess') ?? false;

  /// The shared storage's top folder, such as /storage/emulated/0.
  Future<String> sharedFolder() async =>
      await _channel.invokeMethod<String>('sharedFolder') ?? '';

  /// The app's own folder, which needs no permission.
  Future<String> appFolder() async =>
      await _channel.invokeMethod<String>('appFolder') ?? '';
}
