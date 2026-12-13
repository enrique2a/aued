/// The app's own settings, kept in the settings file shared with the
/// console: read and write one `key = value` at a time. Writing errors
/// are ignored: a setting that couldn't be saved only lasts this run.
class Preferences {
  Preferences(this._read, this._write);

  /// Kept in memory only, as in tests.
  factory Preferences.memory([Map<String, String>? values]) {
    final map = values ?? {};
    return Preferences((key) => map[key] ?? '', (key, value) {
      map[key] = value;
    });
  }

  final String Function(String key) _read;
  final void Function(String key, String value) _write;

  /// The value, or null when missing or empty.
  String? operator [](String key) {
    final value = _read(key);
    return value.isEmpty ? null : value;
  }

  void operator []=(String key, String value) {
    try {
      _write(key, value);
    } on Exception {
      // Not saved: it lasts this run only.
    }
  }

  /// An `on` / `off` value; `orElse` when missing or anything else.
  bool flag(String key, {required bool orElse}) => switch (this[key]) {
    'on' => true,
    'off' => false,
    _ => orElse,
  };

  void setFlag(String key, bool value) => this[key] = value ? 'on' : 'off';
}
