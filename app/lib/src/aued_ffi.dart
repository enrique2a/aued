// Hand-written dart:ffi bindings for crates/aued-ffi, and a Dart-friendly
// layer over them. The rules (handles, UTF-8 text, char positions, status
// codes, who frees what) are documented at the top of
// crates/aued-ffi/src/lib.rs; this file follows them.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// The API version this app was written for. Must match the library's.
const int apiVersion = 1;

/// An open workspace in the library: opaque on this side.
final class _Workspace extends Opaque {}

/// A UTF-8 string owned by Dart once returned; freed with `aued_str_free`.
final class _Str extends Struct {
  external Pointer<Uint8> ptr;
  @Size()
  external int len;
}

/// Ranges stored flat (start, end, start, end, …); freed with
/// `aued_ranges_free`.
final class _Ranges extends Struct {
  external Pointer<Size> ptr;
  @Size()
  external int count;
}

/// The result of a file operation, as `AuedStatus` in the library.
enum AuedStatus {
  ok,
  notFound,
  permissionDenied,
  notUtf8,
  isFolder,
  invalidArgument,
  other;

  static AuedStatus fromCode(int code) =>
      code >= 0 && code < values.length ? values[code] : other;
}

/// A cursor movement, as `AuedMotion` in the library (same order).
enum Motion {
  left,
  right,
  up,
  down,
  lineStart,
  lineEnd,
  lineMiddle,
  documentStart,
  documentEnd,
  wordLeft,
  wordRight,
}

/// A file operation that failed.
class AuedFileException implements Exception {
  AuedFileException(this.status, this.message);

  final AuedStatus status;

  /// The system's message (not translated).
  final String message;

  @override
  String toString() => 'AuedFileException($status, $message)';
}

/// The library couldn't be loaded, or it is a different version.
class AuedLibraryException implements Exception {
  AuedLibraryException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The library's file name on this platform.
String libraryFileName() {
  if (Platform.isWindows) return 'aued_ffi.dll';
  if (Platform.isMacOS) return 'libaued_ffi.dylib';
  return 'libaued_ffi.so';
}

/// The loaded library and its functions.
class AuedLib {
  AuedLib._(this._lib) {
    final version = _lib.lookupFunction<Uint32 Function(), int Function()>(
      'aued_api_version',
    )();
    if (version != apiVersion) {
      throw AuedLibraryException(
        'aued library version $version, but this app needs $apiVersion',
      );
    }
  }

  /// Loads the library: from `path` if given (tests), from the
  /// `AUED_FFI_LIB` environment variable if set, else from the app's
  /// bundle (linked in on iOS).
  factory AuedLib.load({String? path}) {
    final DynamicLibrary lib;
    try {
      final override = path ?? Platform.environment['AUED_FFI_LIB'];
      if (override != null && override.isNotEmpty) {
        lib = DynamicLibrary.open(override);
      } else if (Platform.isIOS) {
        lib = DynamicLibrary.process();
      } else {
        lib = DynamicLibrary.open(libraryFileName());
      }
    } on ArgumentError catch (e) {
      throw AuedLibraryException("can't load the aued library: ${e.message}");
    }
    return AuedLib._(lib);
  }

  final DynamicLibrary _lib;

  // ------------------------------------------------------------ general

  late final _strFree = _lib
      .lookupFunction<Void Function(_Str), void Function(_Str)>(
        'aued_str_free',
      );
  late final _rangesFree = _lib
      .lookupFunction<Void Function(_Ranges), void Function(_Ranges)>(
        'aued_ranges_free',
      );
  late final _lastError = _lib.lookupFunction<_Str Function(), _Str Function()>(
    'aued_last_error',
  );
  late final _bufNew = _lib
      .lookupFunction<
        Pointer<Uint8> Function(Size),
        Pointer<Uint8> Function(int)
      >('aued_buf_new');
  late final _bufFree = _lib
      .lookupFunction<
        Void Function(Pointer<Uint8>, Size),
        void Function(Pointer<Uint8>, int)
      >('aued_buf_free');

  // ------------------------------------------------------------ language

  late final _langStartup = _lib
      .lookupFunction<
        _Str Function(Pointer<Uint8>, Size),
        _Str Function(Pointer<Uint8>, int)
      >('aued_lang_startup');
  late final _translate = _lib
      .lookupFunction<
        _Str Function(
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
        ),
        _Str Function(
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
        )
      >('aued_translate');

  // ------------------------------------------------------------ tabs

  late final _workspaceNew = _lib
      .lookupFunction<
        Pointer<_Workspace> Function(),
        Pointer<_Workspace> Function()
      >('aued_workspace_new');
  late final _workspaceFree = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>),
        void Function(Pointer<_Workspace>)
      >('aued_workspace_free');
  late final _tabCount = _size('aued_tab_count');
  late final _tabActive = _size('aued_tab_active');
  late final _tabSwitch = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_switch');
  late final _tabNew = _size('aued_tab_new');
  late final _tabOpen = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Size>,
        ),
        int Function(Pointer<_Workspace>, Pointer<Uint8>, int, Pointer<Size>)
      >('aued_tab_open');
  late final _tabClose = _voidAt('aued_tab_close');
  late final _tabMove = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Size),
        bool Function(Pointer<_Workspace>, int, int)
      >('aued_tab_move');
  late final _tabPath = _strAt('aued_tab_path');
  late final _tabIsDirty = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_is_dirty');

  // ------------------------------------------------------------ files

  late final _docSave = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Workspace>),
        int Function(Pointer<_Workspace>)
      >('aued_doc_save');
  late final _docSaveAs = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        int Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_save_as');
  late final _docIsDirty = _bool('aued_doc_is_dirty');

  // ------------------------------------------------------------ reading

  late final _docLenChars = _size('aued_doc_len_chars');
  late final _docLineCount = _size('aued_doc_line_count');
  late final _docLineText = _strAt('aued_doc_line_text');
  late final _docLineStart = _lib
      .lookupFunction<
        Size Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >('aued_doc_line_start');
  late final _docText = _lib
      .lookupFunction<
        _Str Function(Pointer<_Workspace>),
        _Str Function(Pointer<_Workspace>)
      >('aued_doc_text');

  // ------------------------------------------------------------ cursor

  late final _docCursor = _size('aued_doc_cursor');
  late final _docSetCursor = _voidAt('aued_doc_set_cursor');
  late final _docCursorLineCol = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>, Pointer<Size>, Pointer<Size>),
        void Function(Pointer<_Workspace>, Pointer<Size>, Pointer<Size>)
      >('aued_doc_cursor_line_col');
  late final _docMove = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Int32),
        bool Function(Pointer<_Workspace>, int)
      >('aued_doc_move');
  late final _docGotoLine = _voidAt('aued_doc_goto_line');

  // ------------------------------------------------------------ editing

  late final _docInsert = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        bool Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_insert');
  late final _docDeleteBackward = _voidAt('aued_doc_delete_backward');
  late final _docDeleteForward = _voidAt('aued_doc_delete_forward');
  late final _docUndo = _bool('aued_doc_undo');
  late final _docRedo = _bool('aued_doc_redo');

  // ------------------------------------------------------------ mark, copy

  late final _docMark = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>),
        int Function(Pointer<_Workspace>)
      >('aued_doc_mark');
  late final _docToggleMark = _void('aued_doc_toggle_mark');
  late final _docClearMark = _void('aued_doc_clear_mark');
  late final _docSetMark = _voidAt('aued_doc_set_mark');
  late final _docSelectedText = _optStr('aued_doc_selected_text');
  late final _docCopyWord = _optStr('aued_doc_copy_word');
  late final _docCopyLine = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Int32, Pointer<_Str>),
        bool Function(Pointer<_Workspace>, int, Pointer<_Str>)
      >('aued_doc_copy_line');
  late final _docWordRangeAt = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Pointer<Size>, Pointer<Size>),
        bool Function(Pointer<_Workspace>, int, Pointer<Size>, Pointer<Size>)
      >('aued_doc_word_range_at');

  // ------------------------------------------------------------ search

  late final _docFindAll = _lib
      .lookupFunction<
        _Ranges Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        _Ranges Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_find_all');
  late final _docReplaceRange = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Size, Pointer<Uint8>, Size),
        bool Function(Pointer<_Workspace>, int, int, Pointer<Uint8>, int)
      >('aued_doc_replace_range');
  late final _docReplaceAll = _lib
      .lookupFunction<
        Size Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
        ),
        int Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
        )
      >('aued_doc_replace_all');

  // ------------------------------------------------------------ shapes

  int Function(Pointer<_Workspace>) _size(String name) =>
      _lib.lookupFunction<
        Size Function(Pointer<_Workspace>),
        int Function(Pointer<_Workspace>)
      >(name);

  bool Function(Pointer<_Workspace>) _bool(String name) =>
      _lib.lookupFunction<
        Bool Function(Pointer<_Workspace>),
        bool Function(Pointer<_Workspace>)
      >(name);

  void Function(Pointer<_Workspace>) _void(String name) =>
      _lib.lookupFunction<
        Void Function(Pointer<_Workspace>),
        void Function(Pointer<_Workspace>)
      >(name);

  void Function(Pointer<_Workspace>, int) _voidAt(String name) =>
      _lib.lookupFunction<
        Void Function(Pointer<_Workspace>, Size),
        void Function(Pointer<_Workspace>, int)
      >(name);

  _Str Function(Pointer<_Workspace>, int) _strAt(String name) =>
      _lib.lookupFunction<
        _Str Function(Pointer<_Workspace>, Size),
        _Str Function(Pointer<_Workspace>, int)
      >(name);

  bool Function(Pointer<_Workspace>, Pointer<_Str>) _optStr(String name) =>
      _lib.lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<_Str>),
        bool Function(Pointer<_Workspace>, Pointer<_Str>)
      >(name);

  // ------------------------------------------------------------ helpers

  /// Takes a returned string, freeing the library's copy.
  String _take(_Str s) {
    if (s.ptr == nullptr) return '';
    final text = utf8.decode(s.ptr.asTypedList(s.len));
    _strFree(s);
    return text;
  }

  /// Runs `f` with `text` as UTF-8 in library memory.
  T _withText<T>(String text, T Function(Pointer<Uint8>, int) f) {
    final bytes = utf8.encode(text);
    final buf = _bufNew(bytes.length);
    buf.asTypedList(bytes.length).setAll(0, bytes);
    try {
      return f(buf, bytes.length);
    } finally {
      _bufFree(buf, bytes.length);
    }
  }

  /// Runs `f` with zeroed memory for `size` bytes of out values.
  T _withOut<T>(int size, T Function(Pointer<Uint8>) f) {
    final buf = _bufNew(size);
    try {
      return f(buf);
    } finally {
      _bufFree(buf, size);
    }
  }

  // ------------------------------------------------------------ public

  /// The language to start in (saved choice, system, `locale`, English),
  /// as a code: `en`, `es` or `zh-CN`.
  String startupLanguage(String locale) =>
      _withText(locale, (p, n) => _take(_langStartup(p, n)));

  /// The text for `key` in `lang`, with `{ $name }` variables filled.
  String translate(
    String lang,
    String key, [
    Map<String, String> args = const {},
  ]) {
    // name NUL value NUL …: file names can't contain NUL, so any value fits.
    final packed = args.entries
        .map((e) => '${e.key}\u0000${e.value}')
        .join('\u0000');
    return _withText(
      lang,
      (lp, ln) => _withText(
        key,
        (kp, kn) => _withText(
          packed,
          (ap, an) => _take(_translate(lp, ln, kp, kn, ap, an)),
        ),
      ),
    );
  }

  /// A new workspace with one empty tab. Call [Workspace.dispose] when
  /// done.
  Workspace newWorkspace() => Workspace._(this, _workspaceNew());
}

/// The open tabs and the active tab's document. Positions are char
/// (Unicode code point) indices, as in the library: see [charToUtf16].
class Workspace {
  Workspace._(this._l, this._ws);

  final AuedLib _l;
  Pointer<_Workspace> _ws;

  void dispose() {
    _l._workspaceFree(_ws);
    _ws = nullptr;
  }

  void _check(int code) {
    final status = AuedStatus.fromCode(code);
    if (status != AuedStatus.ok) {
      throw AuedFileException(status, _l._take(_l._lastError()));
    }
  }

  // ------------------------------------------------------------ tabs

  int get tabCount => _l._tabCount(_ws);
  int get activeTab => _l._tabActive(_ws);
  bool switchTab(int index) => _l._tabSwitch(_ws, index);
  int newTab() => _l._tabNew(_ws);

  /// Opens `path` in a new tab, or switches to its tab if already open.
  /// Returns the tab's index; throws [AuedFileException].
  int open(String path) => _l._withOut(8, (out) {
    final index = out.cast<Size>();
    _check(_l._withText(path, (p, n) => _l._tabOpen(_ws, p, n, index)));
    return index.value;
  });

  void closeTab(int index) => _l._tabClose(_ws, index);
  bool moveTab(int from, int to) => _l._tabMove(_ws, from, to);

  /// The tab's file path, or null for an untitled tab.
  String? tabPath(int index) {
    final path = _l._take(_l._tabPath(_ws, index));
    return path.isEmpty ? null : path;
  }

  bool tabIsDirty(int index) => _l._tabIsDirty(_ws, index);

  // ------------------------------------------------------------ files

  /// Saves the active tab; throws [AuedFileException] (`invalidArgument`
  /// for an untitled tab: use [saveAs]).
  void save() => _check(_l._docSave(_ws));

  void saveAs(String path) =>
      _check(_l._withText(path, (p, n) => _l._docSaveAs(_ws, p, n)));

  bool get isDirty => _l._docIsDirty(_ws);

  // ------------------------------------------------------------ reading

  int get lengthChars => _l._docLenChars(_ws);
  int get lineCount => _l._docLineCount(_ws);
  String lineText(int line) => _l._take(_l._docLineText(_ws, line));
  int lineStart(int line) => _l._docLineStart(_ws, line);
  String get text => _l._take(_l._docText(_ws));

  // ------------------------------------------------------------ cursor

  int get cursor => _l._docCursor(_ws);
  set cursor(int pos) => _l._docSetCursor(_ws, pos);

  /// The cursor's 0-based line and column (in chars).
  (int, int) get cursorLineCol => _l._withOut(16, (out) {
    final line = out.cast<Size>();
    final col = (out + 8).cast<Size>();
    _l._docCursorLineCol(_ws, line, col);
    return (line.value, col.value);
  });

  void move(Motion motion) => _l._docMove(_ws, motion.index);
  void gotoLine(int line) => _l._docGotoLine(_ws, line);

  // ------------------------------------------------------------ editing

  void insert(String text) =>
      _l._withText(text, (p, n) => _l._docInsert(_ws, p, n));
  void deleteBackward([int count = 1]) => _l._docDeleteBackward(_ws, count);
  void deleteForward([int count = 1]) => _l._docDeleteForward(_ws, count);
  bool undo() => _l._docUndo(_ws);
  bool redo() => _l._docRedo(_ws);

  // ------------------------------------------------------------ mark, copy

  /// The mark's position, or null if there is none.
  int? get mark {
    final m = _l._docMark(_ws);
    return m < 0 ? null : m;
  }

  void toggleMark() => _l._docToggleMark(_ws);
  void clearMark() => _l._docClearMark(_ws);
  void setMark(int pos) => _l._docSetMark(_ws, pos);

  String? _optional(bool Function(Pointer<_Str>) f) =>
      _l._withOut(sizeOf<_Str>(), (out) {
        final s = out.cast<_Str>();
        return f(s) ? _l._take(s.ref) : null;
      });

  /// The text from the mark to the cursor, or null without a mark.
  String? get selectedText => _optional((s) => _l._docSelectedText(_ws, s));
  String? copyWord() => _optional((s) => _l._docCopyWord(_ws, s));

  /// The line at `offset` from the cursor's, with its line break.
  String? copyLine(int offset) =>
      _optional((s) => _l._docCopyLine(_ws, offset, s));

  /// The word at `pos` as (start, end), or null on spaces or punctuation.
  (int, int)? wordRangeAt(int pos) => _l._withOut(16, (out) {
    final start = out.cast<Size>();
    final end = (out + 8).cast<Size>();
    return _l._docWordRangeAt(_ws, pos, start, end)
        ? (start.value, end.value)
        : null;
  });

  // ------------------------------------------------------------ search

  /// Every match of `query` as (start, end), ignoring case and accents.
  List<(int, int)> findAll(String query) {
    final r = _l._withText(query, (p, n) => _l._docFindAll(_ws, p, n));
    if (r.ptr == nullptr) return const [];
    final ranges = [
      for (var i = 0; i < r.count; i++) (r.ptr[2 * i], r.ptr[2 * i + 1]),
    ];
    _l._rangesFree(r);
    return ranges;
  }

  bool replaceRange(int start, int end, String text) =>
      _l._withText(text, (p, n) => _l._docReplaceRange(_ws, start, end, p, n));

  /// Replaces every match as one undo step; returns how many.
  int replaceAll(String query, String replacement) => _l._withText(
    query,
    (qp, qn) => _l._withText(
      replacement,
      (rp, rn) => _l._docReplaceAll(_ws, qp, qn, rp, rn),
    ),
  );
}

/// The UTF-16 offset in `text` of char (code point) index `chars`, for
/// Flutter's text APIs. Past the end gives the end.
int charToUtf16(String text, int chars) {
  var offset = 0;
  var seen = 0;
  while (seen < chars && offset < text.length) {
    final unit = text.codeUnitAt(offset);
    final isPair = unit >= 0xD800 && unit <= 0xDBFF && offset + 1 < text.length;
    offset += isPair ? 2 : 1;
    seen++;
  }
  return offset;
}

/// The char index of UTF-16 offset `units` in `text` (the inverse of
/// [charToUtf16]). An offset inside a surrogate pair rounds up to after
/// that char.
int utf16ToChar(String text, int units) =>
    text.substring(0, units.clamp(0, text.length)).runes.length;
