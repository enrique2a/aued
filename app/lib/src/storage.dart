import 'package:flutter/services.dart';

/// A document picked in Android's system picker: its address (a
/// `content://` URI), the name the system gives it, and its bytes.
typedef PickedDocument = ({String address, String name, Uint8List bytes});

/// Where Android's picker made a new document: its address and name
/// (which the system may have changed, e.g. to "notas (1).txt").
typedef NewDocument = ({String address, String name});

/// What another app sent (Open with, Share): a document (with whether
/// aued may write it back), text, or an error reading a document.
sealed class Incoming {
  const Incoming();
}

/// A document to open; `writable` false when the sender allows reading
/// only, `kept` when aued may read it again in later runs (so it goes to
/// the recent files).
class IncomingDocument extends Incoming {
  const IncomingDocument(
    this.document, {
    required this.writable,
    this.kept = false,
  });
  final PickedDocument document;
  final bool writable;
  final bool kept;
}

/// Text shared to aued.
class IncomingText extends Incoming {
  const IncomingText(this.text);
  final String text;
}

/// A document that couldn't be read.
class IncomingError extends Incoming {
  const IncomingError(this.error);
  final String error;
}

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

  /// Reads again the documents at `addresses`, kept from earlier runs:
  /// those that could be read, with their names now; one gone, or no
  /// longer allowed, is left out.
  Future<List<PickedDocument>> readDocuments(List<String> addresses) async {
    final items =
        await _channel.invokeListMethod<Map<Object?, Object?>>(
          'readDocuments',
          {'addresses': addresses},
        ) ??
        const [];
    return [
      for (final item in items)
        (
          address: item['address']! as String,
          name: item['name']! as String,
          bytes: item['bytes']! as Uint8List,
        ),
    ];
  }

  /// Gives back the access kept to every document but those at `keep`
  /// (Android keeps a limited number).
  Future<void> tidyAccess(List<String> keep) =>
      _channel.invokeMethod<void>('tidyAccess', {'keep': keep});

  /// What other apps sent before the app was ready; from now on, they go
  /// to the handler set with [onIncoming].
  Future<List<Incoming>> incoming() async {
    final items =
        await _channel.invokeListMethod<Map<Object?, Object?>>('incoming') ??
        const [];
    return [for (final item in items) _incoming(item)];
  }

  /// Calls `handle` with what other apps send while the app runs; null
  /// stops.
  void onIncoming(void Function(List<Incoming>)? handle) {
    _channel.setMethodCallHandler(
      handle == null
          ? null
          : (call) async {
              if (call.method != 'incoming') return;
              final items = (call.arguments as List<Object?>)
                  .cast<Map<Object?, Object?>>();
              handle([for (final item in items) _incoming(item)]);
            },
    );
  }

  static Incoming _incoming(Map<Object?, Object?> item) =>
      switch (item['kind']) {
        'document' => IncomingDocument(
          (
            address: item['address']! as String,
            name: item['name']! as String,
            bytes: item['bytes']! as Uint8List,
          ),
          writable: item['writable'] == true,
          kept: item['kept'] == true,
        ),
        'text' => IncomingText(item['text']! as String),
        _ => IncomingError('${item['error']}'),
      };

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
