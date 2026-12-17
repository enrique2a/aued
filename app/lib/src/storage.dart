import 'package:flutter/services.dart';

/// A document picked in Android's system picker: its address (a
/// `content://` URI), the name the system gives it, and its bytes.
typedef PickedDocument = ({String address, String name, Uint8List bytes});

/// Where Android's picker made a new document: its address and name
/// (which the system may have changed, e.g. to "notas (1).txt").
typedef NewDocument = ({String address, String name});

/// Android's storage. Documents are opened and saved through the system's
/// picker, which needs no permission: the app gets each picked document
/// only. The shared storage by path (for the app's own file browser)
/// needs "All files access". The answers come from MainActivity.kt.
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

  /// The system's picker, to open one or more documents: empty if
  /// cancelled. Throws [PlatformException] if one can't be read.
  Future<List<PickedDocument>> openDocuments() async {
    final picked =
        await _channel.invokeListMethod<Map<Object?, Object?>>(
          'openDocuments',
        ) ??
        const [];
    return [
      for (final doc in picked)
        (
          address: doc['address']! as String,
          name: doc['name']! as String,
          bytes: doc['bytes']! as Uint8List,
        ),
    ];
  }

  /// The system's picker, to make a new document offering `name`: null
  /// if cancelled.
  Future<NewDocument?> createDocument(String name) async {
    final made = await _channel.invokeMapMethod<String, String>(
      'createDocument',
      {'name': name},
    );
    if (made == null) return null;
    return (address: made['address']!, name: made['name']!);
  }

  /// Writes `bytes` over the document at `address`. Throws
  /// [PlatformException] if it can't.
  Future<void> writeDocument(String address, Uint8List bytes) =>
      _channel.invokeMethod<void>('writeDocument', {
        'address': address,
        'bytes': bytes,
      });

  /// Deletes the document at `address`, as one just made for a save that
  /// didn't happen; quietly does nothing if it can't.
  Future<void> deleteDocument(String address) async {
    try {
      await _channel.invokeMethod<void>('deleteDocument', {'address': address});
    } on PlatformException {
      // Left there: an empty document.
    }
  }
}
