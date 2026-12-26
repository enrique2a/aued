// Hand-written dart:ffi bindings for crates/aued-ffi, and a Dart-friendly
// layer over them. The rules (handles, UTF-8 text, char positions, status
// codes, who frees what) are documented at the top of
// crates/aued-ffi/src/lib.rs; this file follows them.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// The API version this app was written for. Must match the library's.
const int apiVersion = 20;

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

/// What reads an image line's image, in the library: opaque on this side.
final class _ImageReader extends Opaque {}

/// A tab as an HTML page, to render, in the library: opaque on this side.
final class _HtmlExport extends Opaque {}

/// An open file browser in the library: opaque on this side.
final class _Browser extends Opaque {}

final class _Unsaved extends Opaque {}

/// What happened after an action in the file browser.
final class _BrowserAction extends Struct {
  @Int32()
  external int kind;
  external _Str path;
  external _Str error;
}

/// The result of a file operation, as `AuedStatus` in the library.
enum AuedStatus {
  ok,
  notFound,
  permissionDenied,
  notUtf8,
  isFolder,
  invalidArgument,
  other,
  alreadyExists,

  /// An encrypted (.age) file, and no key file to open it with.
  noKey,

  /// An encrypted file made for another key.
  wrongKey,

  /// An encrypted file that is damaged or cut short.
  damaged,

  /// A library built without encryption.
  noEncryption,

  /// The key file holds no usable key.
  badKey,

  /// An encrypted file whose text isn't UTF-8.
  decryptedNotUtf8,

  /// A file encrypted with a password, opened without one.
  needsPassword,

  /// The password does not open the file.
  wrongPassword,

  /// The tab isn't a file on this device yet (untitled, or handed out by
  /// the system), so it has no folder for images.
  notAFile,

  /// A tab to be encrypted when first saved (an `.age` name), not saved
  /// yet: its images can't be encrypted until it is.
  notSaved,

  /// The text holds a character the file's encoding can't (such as
  /// Chinese in a Windows-1252 file): nothing was written. The message is
  /// that character.
  unencodable;

  static AuedStatus fromCode(int code) =>
      code >= 0 && code < values.length ? values[code] : other;
}

/// How a file's text is stored, as `AuedEncoding` in the library (same
/// order); see aued-core's `encoding`.
enum TextEncoding {
  utf8('UTF-8'),
  windows1252('Windows-1252'),
  utf16le('UTF-16 LE'),
  utf16be('UTF-16 BE');

  const TextEncoding(this.label);

  /// Its usual name, as shown.
  final String label;
}

/// A match of Find in all tabs: its tab's id, its line (0-based), its
/// chars in the document, and the text to show it with, the match being
/// its chars from `from` to `to`.
typedef TabMatch = ({
  int tab,
  int line,
  int start,
  int end,
  String text,
  int from,
  int to,
});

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
  AuedLib._(this._lib, this._path) {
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
    return AuedLib._(lib, path);
  }

  final DynamicLibrary _lib;

  /// The `path` it was loaded with, to load it again in another isolate.
  final String? _path;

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
  late final _langList = _lib.lookupFunction<_Str Function(), _Str Function()>(
    'aued_lang_list',
  );
  late final _version = _lib.lookupFunction<_Str Function(), _Str Function()>(
    'aued_version',
  );
  late final _licenses = _lib.lookupFunction<_Str Function(), _Str Function()>(
    'aued_licenses',
  );
  late final _remoteSession = _lib
      .lookupFunction<Bool Function(), bool Function()>('aued_remote_session');
  late final _settingsPath = _lib
      .lookupFunction<_Str Function(), _Str Function()>('aued_settings_path');
  late final _langSave = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size),
        int Function(Pointer<Uint8>, int, Pointer<Uint8>, int)
      >('aued_lang_save');
  late final _settingGet = _lib
      .lookupFunction<
        _Str Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size),
        _Str Function(Pointer<Uint8>, int, Pointer<Uint8>, int)
      >('aued_setting_get');
  late final _settingSet = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
        ),
        int Function(
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
        )
      >('aued_setting_set');
  late final _recentList = _lib
      .lookupFunction<
        _Str Function(Pointer<Uint8>, Size),
        _Str Function(Pointer<Uint8>, int)
      >('aued_recent_list');
  late final _recentChange = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size, Bool),
        int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, bool)
      >('aued_recent_change');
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
  late final _tabOpenOrNew = _tabOpenFn('aued_tab_open_or_new');
  late final _tabId = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >('aued_tab_id');
  late final _tabReadOnly = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_read_only');
  late final _tabSetReadOnly = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Bool),
        bool Function(Pointer<_Workspace>, int, bool)
      >('aued_tab_set_read_only');
  late final _tabIndexOf = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>, Int64),
        int Function(Pointer<_Workspace>, int)
      >('aued_tab_index_of');
  int Function(Pointer<_Workspace>, Pointer<Uint8>, int, Pointer<Size>)
  _tabOpenFn(String name) =>
      _lib.lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Size>,
        ),
        int Function(Pointer<_Workspace>, Pointer<Uint8>, int, Pointer<Size>)
      >(name);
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
  late final _tabName = _strAt('aued_tab_name');
  late final _tabRename = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Workspace>, Size, Pointer<Uint8>, Size),
        int Function(Pointer<_Workspace>, int, Pointer<Uint8>, int)
      >('aued_tab_rename');
  late final _tabIsDirty = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_is_dirty');
  late final _tabCanUndo = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_can_undo');
  late final _tabCanRedo = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_can_redo');

  // ------------------------------------------------------------ views

  late final _viewCount = _size('aued_view_count');
  late final _viewFocused = _size('aued_view_focused');
  late final _viewTab = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >('aued_view_tab');
  late final _viewSplit = _bool('aued_view_split');
  late final _viewUnsplit = _void('aued_view_unsplit');
  late final _viewFocus = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_view_focus');
  late final _viewShowInOther = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_view_show_in_other');
  late final _viewCaret = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Pointer<Size>, Pointer<Int64>),
        bool Function(Pointer<_Workspace>, int, Pointer<Size>, Pointer<Int64>)
      >('aued_view_caret');
  late final _viewBlockRange = _lib
      .lookupFunction<
        Bool Function(
          Pointer<_Workspace>,
          Size,
          Size,
          Pointer<Size>,
          Pointer<Size>,
        ),
        bool Function(
          Pointer<_Workspace>,
          int,
          int,
          Pointer<Size>,
          Pointer<Size>,
        )
      >('aued_view_block_range');

  // ----------------------------------------------------------- groups

  late final _groupMaxColumns = _lib
      .lookupFunction<Size Function(), int Function()>(
        'aued_group_max_columns',
      );
  late final _groupMaxRows = _lib
      .lookupFunction<Size Function(), int Function()>('aued_group_max_rows');
  late final _groupColumns = _size('aued_group_columns');
  late final _groupColumnRows = _sizeAt('aued_group_column_rows');
  late final _groupPlace = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Pointer<Size>, Pointer<Size>),
        bool Function(Pointer<_Workspace>, int, Pointer<Size>, Pointer<Size>)
      >('aued_group_place');
  late final _groupId = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >('aued_group_id');
  late final _groupTabCount = _sizeAt('aued_group_tab_count');
  late final _groupTabAt = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>, Size, Size),
        int Function(Pointer<_Workspace>, int, int)
      >('aued_group_tab_at');
  late final _groupHolders = _sizeAt('aued_group_holders');
  late final _groupSplit = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Bool),
        bool Function(Pointer<_Workspace>, bool)
      >('aued_group_split');
  late final _groupClone = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Size),
        bool Function(Pointer<_Workspace>, int, int)
      >('aued_group_clone');
  late final _groupCloneNew = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Bool),
        bool Function(Pointer<_Workspace>, int, bool)
      >('aued_group_clone_new');
  late final _groupMove = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Size, Size),
        bool Function(Pointer<_Workspace>, int, int, int)
      >('aued_group_move');
  late final _groupMoveNew = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Size, Bool),
        bool Function(Pointer<_Workspace>, int, int, bool)
      >('aued_group_move_new');
  late final _groupClose = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Size),
        bool Function(Pointer<_Workspace>, int, int)
      >('aued_group_close');
  late final _tabLenChars = _sizeAt('aued_tab_len_chars');
  late final _tabLineCount = _sizeAt('aued_tab_line_count');
  late final _tabLineText = _lib
      .lookupFunction<
        _Str Function(Pointer<_Workspace>, Size, Size),
        _Str Function(Pointer<_Workspace>, int, int)
      >('aued_tab_line_text');
  late final _tabLineStart = _sizeAt2('aued_tab_line_start');
  late final _tabImagePath = _lib
      .lookupFunction<
        _Str Function(Pointer<_Workspace>, Size, Pointer<Uint8>, Size),
        _Str Function(Pointer<_Workspace>, int, Pointer<Uint8>, int)
      >('aued_tab_image_path');
  late final _tabImageReader = _lib
      .lookupFunction<
        Pointer<_ImageReader> Function(
          Pointer<_Workspace>,
          Size,
          Pointer<Uint8>,
          Size,
        ),
        Pointer<_ImageReader> Function(
          Pointer<_Workspace>,
          int,
          Pointer<Uint8>,
          int,
        )
      >('aued_tab_image_reader');
  late final _imageReaderRead = _lib
      .lookupFunction<
        Int32 Function(Pointer<_ImageReader>, Pointer<_Str>),
        int Function(Pointer<_ImageReader>, Pointer<_Str>)
      >('aued_image_reader_read');
  late final _imageReaderFree = _lib
      .lookupFunction<
        Void Function(Pointer<_ImageReader>),
        void Function(Pointer<_ImageReader>)
      >('aued_image_reader_free');
  late final _tabHtmlExport = _lib
      .lookupFunction<
        Pointer<_HtmlExport> Function(
          Pointer<_Workspace>,
          Size,
          Pointer<Uint8>,
          Size,
        ),
        Pointer<_HtmlExport> Function(
          Pointer<_Workspace>,
          int,
          Pointer<Uint8>,
          int,
        )
      >('aued_tab_html_export');
  late final _htmlExportRender = _lib
      .lookupFunction<
        _Str Function(Pointer<_HtmlExport>),
        _Str Function(Pointer<_HtmlExport>)
      >('aued_html_export_render');
  late final _htmlExportFree = _lib
      .lookupFunction<
        Void Function(Pointer<_HtmlExport>),
        void Function(Pointer<_HtmlExport>)
      >('aued_html_export_free');
  late final _tabEncoding = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >('aued_tab_encoding');
  late final _docUseUtf8 = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>),
        void Function(Pointer<_Workspace>)
      >('aued_doc_use_utf8');
  late final _tabImagesRefused = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >('aued_tab_images_refused');
  late final _docAddImage = _lib
      .lookupFunction<
        Int32 Function(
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
      >('aued_doc_add_image');
  late final _tabLineOf = _sizeAt2('aued_tab_line_of');

  // ------------------------------------------------------------ files

  late final _docSave = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Workspace>),
        int Function(Pointer<_Workspace>)
      >('aued_doc_save');
  late final _docSaveAs = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Bool>,
        ),
        int Function(Pointer<_Workspace>, Pointer<Uint8>, int, Pointer<Bool>)
      >('aued_doc_save_as');
  late final _tabOpenDocument = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Pointer<Size>,
        ),
        int Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Size>,
        )
      >('aued_tab_open_document');
  late final _docPrepareSave = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Int32,
          Pointer<Uint8>,
          Size,
          Pointer<Uint64>,
          Pointer<_Str>,
          Pointer<Bool>,
        ),
        int Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Uint64>,
          Pointer<_Str>,
          Pointer<Bool>,
        )
      >('aued_doc_prepare_save');
  late final _docFinishSave = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Uint64),
        bool Function(Pointer<_Workspace>, int)
      >('aued_doc_finish_save');
  late final _docDropSave = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>, Uint64),
        void Function(Pointer<_Workspace>, int)
      >('aued_doc_drop_save');
  late final _tabDisplayName = _strAt('aued_tab_display_name');
  late final _tabIsDocument = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_is_document');
  late final _docSaveAsWithKey = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Bool>,
        ),
        int Function(Pointer<_Workspace>, Pointer<Uint8>, int, Pointer<Bool>)
      >('aued_doc_save_as_with_key');
  late final _tabOpenWithPassword = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Pointer<Size>,
        ),
        int Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Size>,
        )
      >('aued_tab_open_with_password');
  late final _keyExists = _bool('aued_key_exists');
  late final _keyBackUp = _lib
      .lookupFunction<
        Int32 Function(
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
      >('aued_key_back_up');
  late final _keyRestore = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
          Bool,
          Pointer<Int32>,
          Pointer<_Str>,
        ),
        int Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          bool,
          Pointer<Int32>,
          Pointer<_Str>,
        )
      >('aued_key_restore');
  late final _docSaveAsWithPassword = _lib
      .lookupFunction<
        Int32 Function(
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
      >('aued_doc_save_as_with_password');
  late final _docAsksHowToEncrypt = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<Uint8>, Size, Bool),
        bool Function(Pointer<_Workspace>, Pointer<Uint8>, int, bool)
      >('aued_doc_asks_how_to_encrypt');
  late final _tabHasPassword = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_has_password');
  late final _tabIsEncrypted = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size),
        bool Function(Pointer<_Workspace>, int)
      >('aued_tab_is_encrypted');
  late final _workspaceUseKey = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        bool Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_workspace_use_key');
  late final _workspaceKeyPath = _lib
      .lookupFunction<
        _Str Function(Pointer<_Workspace>),
        _Str Function(Pointer<_Workspace>)
      >('aued_workspace_key_path');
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

  late final _docReplaceSelection = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        bool Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_replace_selection');
  late final _docInsert = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        bool Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_insert');
  late final _docDeleteBackward = _voidAt('aued_doc_delete_backward');
  late final _docDeleteForward = _voidAt('aued_doc_delete_forward');
  late final _docUndo = _bool('aued_doc_undo');
  late final _docRedo = _bool('aued_doc_redo');
  late final _docCanUndo = _bool('aued_doc_can_undo');
  late final _docCanRedo = _bool('aued_doc_can_redo');

  // ------------------------------------------------------------ mark, copy

  late final _docMark = _lib
      .lookupFunction<
        Int64 Function(Pointer<_Workspace>),
        int Function(Pointer<_Workspace>)
      >('aued_doc_mark');
  late final _docToggleMark = _void('aued_doc_toggle_mark');
  late final _docClearMark = _void('aued_doc_clear_mark');
  late final _docSelectAll = _void('aued_doc_select_all');
  late final _docSelectWord = _bool('aued_doc_select_word');
  late final _docSelectLine = _bool('aued_doc_select_line');
  late final _docSelectToStart = _bool('aued_doc_select_to_start');
  late final _docSelectToEnd = _bool('aued_doc_select_to_end');
  late final _docDuplicateLines = _void('aued_doc_duplicate_lines');
  late final _docDeleteLines = _bool('aued_doc_delete_lines');
  late final _docCut = _optStr('aued_doc_cut');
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

  // ------------------------------------------------------ column selection

  late final _docBlockToggle = _void('aued_doc_block_toggle');
  late final _docBlockClear = _void('aued_doc_block_clear');
  late final _docBlockStartAt = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>, Size, Size),
        void Function(Pointer<_Workspace>, int, int)
      >('aued_doc_block_start_at');
  late final _docBlockSetHead = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>, Size, Size),
        void Function(Pointer<_Workspace>, int, int)
      >('aued_doc_block_set_head');
  late final _docBlockMove = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Int32),
        bool Function(Pointer<_Workspace>, int)
      >('aued_doc_block_move');
  late final _docBlockFollowCursor = _void('aued_doc_block_follow_cursor');
  late final _docBlockBounds = _lib
      .lookupFunction<
        Bool Function(
          Pointer<_Workspace>,
          Pointer<Size>,
          Pointer<Size>,
          Pointer<Size>,
          Pointer<Size>,
        ),
        bool Function(
          Pointer<_Workspace>,
          Pointer<Size>,
          Pointer<Size>,
          Pointer<Size>,
          Pointer<Size>,
        )
      >('aued_doc_block_bounds');
  late final _docBlockRange = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Size, Pointer<Size>, Pointer<Size>),
        bool Function(Pointer<_Workspace>, int, Pointer<Size>, Pointer<Size>)
      >('aued_doc_block_range');
  late final _docScreenLineCol = _lib
      .lookupFunction<
        Void Function(Pointer<_Workspace>, Size, Pointer<Size>, Pointer<Size>),
        void Function(Pointer<_Workspace>, int, Pointer<Size>, Pointer<Size>)
      >('aued_doc_screen_line_col');
  late final _docBlockText = _optStr('aued_doc_block_text');
  late final _docBlockCut = _optStr('aued_doc_block_cut');
  late final _docBlockInsert = _lib
      .lookupFunction<
        Bool Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        bool Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_block_insert');
  late final _docBlockBackspace = _bool('aued_doc_block_backspace');
  late final _docBlockDeleteForward = _bool('aued_doc_block_delete_forward');

  // ------------------------------------------------------------ search

  late final _docFindAll = _lib
      .lookupFunction<
        _Ranges Function(Pointer<_Workspace>, Pointer<Uint8>, Size),
        _Ranges Function(Pointer<_Workspace>, Pointer<Uint8>, int)
      >('aued_doc_find_all');
  late final _findInTabs = _lib
      .lookupFunction<
        _Ranges Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          Size,
          Pointer<_Str>,
          Pointer<Bool>,
        ),
        _Ranges Function(
          Pointer<_Workspace>,
          Pointer<Uint8>,
          int,
          Pointer<_Str>,
          Pointer<Bool>,
        )
      >('aued_find_in_tabs');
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

  // ------------------------------------------------------------ browser

  late final _browserNew = _lib
      .lookupFunction<
        _BrowserAction Function(
          Int32,
          Pointer<Uint8>,
          Size,
          Pointer<Pointer<_Browser>>,
        ),
        _BrowserAction Function(
          int,
          Pointer<Uint8>,
          int,
          Pointer<Pointer<_Browser>>,
        )
      >('aued_browser_new');
  late final _unsavedOpen = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size, Pointer<Pointer<_Unsaved>>),
        int Function(Pointer<Uint8>, int, Pointer<Pointer<_Unsaved>>)
      >('aued_unsaved_open');
  late final _unsavedFree = _lib
      .lookupFunction<
        Void Function(Pointer<_Unsaved>),
        void Function(Pointer<_Unsaved>)
      >('aued_unsaved_free');
  late final _unsavedRestore = _lib
      .lookupFunction<
        Bool Function(
          Pointer<_Unsaved>,
          Pointer<_Workspace>,
          Bool,
          Pointer<Size>,
          Pointer<_Str>,
        ),
        bool Function(
          Pointer<_Unsaved>,
          Pointer<_Workspace>,
          bool,
          Pointer<Size>,
          Pointer<_Str>,
        )
      >('aued_unsaved_restore');
  late final _unsavedKeep = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Unsaved>, Pointer<_Workspace>, Bool),
        int Function(Pointer<_Unsaved>, Pointer<_Workspace>, bool)
      >('aued_unsaved_keep');
  late final _unsavedAllKept = _lib
      .lookupFunction<
        Bool Function(Pointer<_Unsaved>, Pointer<_Workspace>),
        bool Function(Pointer<_Unsaved>, Pointer<_Workspace>)
      >('aued_unsaved_all_kept');
  late final _unsavedIsKept = _lib
      .lookupFunction<
        Bool Function(Pointer<_Unsaved>, Pointer<_Workspace>, Size),
        bool Function(Pointer<_Unsaved>, Pointer<_Workspace>, int)
      >('aued_unsaved_is_kept');
  late final _unsavedOthers = _lib
      .lookupFunction<
        _Str Function(Pointer<Uint8>, Size),
        _Str Function(Pointer<Uint8>, int)
      >('aued_unsaved_others');
  late final _unsavedAskToQuit = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size, Uint64),
        int Function(Pointer<Uint8>, int, int)
      >('aued_unsaved_ask_to_quit');
  late final _unsavedQuitState = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size, Uint64),
        int Function(Pointer<Uint8>, int, int)
      >('aued_unsaved_quit_state');
  late final _unsavedQuitRequested = _lib
      .lookupFunction<
        Bool Function(Pointer<_Unsaved>),
        bool Function(Pointer<_Unsaved>)
      >('aued_unsaved_quit_requested');
  late final _unsavedAnswerQuit = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Unsaved>, Bool),
        int Function(Pointer<_Unsaved>, bool)
      >('aued_unsaved_answer_quit');
  late final _unsavedAdopt = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Unsaved>),
        int Function(Pointer<_Unsaved>)
      >('aued_unsaved_adopt');
  late final _unsavedDocuments = _lib
      .lookupFunction<
        _Str Function(Pointer<_Unsaved>),
        _Str Function(Pointer<_Unsaved>)
      >('aued_unsaved_documents');
  late final _unsavedAddDocument = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<_Unsaved>,
          Pointer<Uint8>,
          Size,
          Pointer<Uint8>,
          Size,
        ),
        int Function(
          Pointer<_Unsaved>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
        )
      >('aued_unsaved_add_document');
  late final _unsavedClear = _lib
      .lookupFunction<
        Int32 Function(Pointer<_Unsaved>),
        int Function(Pointer<_Unsaved>)
      >('aued_unsaved_clear');
  late final _browserFree = _lib
      .lookupFunction<
        Void Function(Pointer<_Browser>),
        void Function(Pointer<_Browser>)
      >('aued_browser_free');
  late final _browserDir = _browserStr('aued_browser_dir');
  late final _browserFilter = _browserStr('aued_browser_filter');
  late final _browserRows = _browserStr('aued_browser_rows');
  late final _browserSelected = _lib
      .lookupFunction<
        Size Function(Pointer<_Browser>),
        int Function(Pointer<_Browser>)
      >('aued_browser_selected');
  late final _browserSelect = _lib
      .lookupFunction<
        Void Function(Pointer<_Browser>, Size),
        void Function(Pointer<_Browser>, int)
      >('aued_browser_select');
  late final _browserMove = _lib
      .lookupFunction<
        Void Function(Pointer<_Browser>, IntPtr),
        void Function(Pointer<_Browser>, int)
      >('aued_browser_move');
  late final _browserSetFilter = _lib
      .lookupFunction<
        Bool Function(Pointer<_Browser>, Pointer<Uint8>, Size),
        bool Function(Pointer<_Browser>, Pointer<Uint8>, int)
      >('aued_browser_set_filter');
  late final _browserBackspace = _browserAct('aued_browser_backspace');
  late final _browserGoUp = _browserAct('aued_browser_go_up');
  late final _browserActivate = _browserAct('aued_browser_activate');
  late final _matchesFilter = _lib
      .lookupFunction<
        Bool Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size),
        bool Function(Pointer<Uint8>, int, Pointer<Uint8>, int)
      >('aued_matches_filter');

  late final _passwordStrength = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size),
        int Function(Pointer<Uint8>, int)
      >('aued_password_strength');

  late final _pathKind = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Size),
        int Function(Pointer<Uint8>, int)
      >('aued_path_kind');

  _Str Function(Pointer<_Browser>) _browserStr(String name) =>
      _lib.lookupFunction<
        _Str Function(Pointer<_Browser>),
        _Str Function(Pointer<_Browser>)
      >(name);

  _BrowserAction Function(Pointer<_Browser>) _browserAct(String name) =>
      _lib.lookupFunction<
        _BrowserAction Function(Pointer<_Browser>),
        _BrowserAction Function(Pointer<_Browser>)
      >(name);

  BrowserAction _action(_BrowserAction a) {
    final path = _take(a.path);
    final error = _take(a.error);
    return switch (a.kind) {
      1 => BrowserOpen(path),
      2 => BrowserSave(path),
      3 => BrowserFolderFailed(path, error),
      4 => BrowserNoSuchFolder(path),
      _ => const BrowserNone(),
    };
  }

  // ------------------------------------------------------------ shapes

  int Function(Pointer<_Workspace>) _size(String name) =>
      _lib.lookupFunction<
        Size Function(Pointer<_Workspace>),
        int Function(Pointer<_Workspace>)
      >(name);

  int Function(Pointer<_Workspace>, int) _sizeAt(String name) =>
      _lib.lookupFunction<
        Size Function(Pointer<_Workspace>, Size),
        int Function(Pointer<_Workspace>, int)
      >(name);

  int Function(Pointer<_Workspace>, int, int) _sizeAt2(String name) =>
      _lib.lookupFunction<
        Size Function(Pointer<_Workspace>, Size, Size),
        int Function(Pointer<_Workspace>, int, int)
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

  /// Like [_withText] for a password: both copies of its bytes are
  /// wiped once `f` is done. (The Dart string itself can't be.)
  T _withSecret<T>(String secret, T Function(Pointer<Uint8>, int) f) {
    final bytes = utf8.encode(secret);
    final buf = _bufNew(bytes.length);
    final native = buf.asTypedList(bytes.length)..setAll(0, bytes);
    try {
      return f(buf, bytes.length);
    } finally {
      native.fillRange(0, bytes.length, 0);
      bytes.fillRange(0, bytes.length, 0);
      _bufFree(buf, bytes.length);
    }
  }

  /// Runs `f` with `bytes` in library memory.
  T _withBytes<T>(Uint8List bytes, T Function(Pointer<Uint8>, int) f) {
    final buf = _bufNew(bytes.length);
    buf.asTypedList(bytes.length).setAll(0, bytes);
    try {
      return f(buf, bytes.length);
    } finally {
      _bufFree(buf, bytes.length);
    }
  }

  /// Reads the image of the reader at `address`, as
  /// [Workspace.tabImageBytes] does, in this isolate.
  Uint8List _readImageAt(int address) => _withOut(sizeOf<_Str>(), (out) {
    final str = out.cast<_Str>();
    final status = _imageReaderRead(Pointer.fromAddress(address), str);
    final bytes = _takeBytes(str.ref);
    if (status != 0) {
      throw AuedFileException(AuedStatus.fromCode(status), _take(_lastError()));
    }
    return bytes;
  });

  /// Takes returned bytes, freeing the library's copy.
  Uint8List _takeBytes(_Str s) {
    if (s.ptr == nullptr) return Uint8List(0);
    final bytes = Uint8List.fromList(s.ptr.asTypedList(s.len));
    _strFree(s);
    return bytes;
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

  /// The languages, as (code, name), each name in its own language.
  List<(String, String)> languages() {
    final parts = _take(_langList()).split('\u0000');
    return [
      for (var i = 0; i + 1 < parts.length; i += 2) (parts[i], parts[i + 1]),
    ];
  }

  /// Whether the app runs in a remote desktop session, as over RDP on
  /// Windows; false elsewhere.
  bool remoteSession() => _remoteSession();

  /// aued's version, as `0.1.0`.
  String version() => _take(_version());

  /// The libraries built into aued's library, each with the text of the
  /// license it is used under; a library may have more than one.
  List<(String, String)> licenses() {
    final parts = _take(_licenses()).split('\u0000');
    return [
      for (var i = 0; i + 1 < parts.length; i += 2) (parts[i], parts[i + 1]),
    ];
  }

  /// Where the settings file is, shared with the console; null if there
  /// is no folder for it.
  String? settingsPath() {
    final path = _take(_settingsPath());
    return path.isEmpty ? null : path;
  }

  /// Saves `lang` as the language in the settings file at `path`, keeping
  /// its other lines. Throws [AuedFileException].
  void saveLanguage(String lang, String path) {
    final status = _withText(
      lang,
      (l, ln) => _withText(path, (p, pn) => _langSave(l, ln, p, pn)),
    );
    if (status != 0) {
      throw AuedFileException(AuedStatus.fromCode(status), _take(_lastError()));
    }
  }

  /// The value of `key` in the settings file at `path`; empty if missing.
  String setting(String path, String key) => _withText(
    path,
    (p, pn) => _withText(key, (k, kn) => _take(_settingGet(p, pn, k, kn))),
  );

  /// Sets `key` to `value` in the settings file at `path`, keeping its
  /// other lines. Throws [AuedFileException].
  void setSetting(String path, String key, String value) {
    final status = _withText(
      path,
      (p, pn) => _withText(
        key,
        (k, kn) =>
            _withText(value, (v, vn) => _settingSet(p, pn, k, kn, v, vn)),
      ),
    );
    if (status != 0) {
      throw AuedFileException(AuedStatus.fromCode(status), _take(_lastError()));
    }
  }

  /// The recently used files, newest first, kept next to the settings
  /// file at `settings`.
  List<String> recentFiles(String settings) {
    final text = _withText(settings, (p, n) => _take(_recentList(p, n)));
    return text.isEmpty ? [] : text.split('\u0000');
  }

  /// Puts `file` first in the recent files (or, if not `add`, takes it
  /// out). Throws [AuedFileException].
  void changeRecent(String settings, String file, {required bool add}) {
    final status = _withText(
      settings,
      (p, pn) => _withText(file, (f, fn) => _recentChange(p, pn, f, fn, add)),
    );
    if (status != 0) {
      throw AuedFileException(AuedStatus.fromCode(status), _take(_lastError()));
    }
  }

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

  /// Opens a file browser in `dir`, or, if that is empty or can't be
  /// read, the current folder, then the home folder. Returns the browser,
  /// or the error if no folder could be opened.
  /// Opens the unsaved changes kept beside the settings file `settings`:
  /// the last run's, if no running aued holds them, else a new folder.
  /// Throws [AuedFileException]; free it with [UnsavedStore.dispose].
  UnsavedStore openUnsaved(String settings) => _withOut(8, (out) {
    final handle = out.cast<Pointer<_Unsaved>>();
    final code = _withText(settings, (p, n) => _unsavedOpen(p, n, handle));
    final status = AuedStatus.fromCode(code);
    if (status != AuedStatus.ok || handle.value == nullptr) {
      throw AuedFileException(status, _take(_lastError()));
    }
    return UnsavedStore._(this, handle.value);
  });

  /// The unsaved folders beside `settings` held by auds running in other
  /// sessions or on other screens, by number.
  List<int> unsavedOthers(String settings) {
    final text = _take(_withText(settings, _unsavedOthers));
    return [
      for (final n in text.split('\u0000'))
        if (n.isNotEmpty) int.parse(n),
    ];
  }

  /// Asks the aued holding unsaved folder `n` to keep its changes and
  /// close. Throws [AuedFileException].
  void askToQuit(String settings, int n) {
    final code = _withText(settings, (p, len) => _unsavedAskToQuit(p, len, n));
    final status = AuedStatus.fromCode(code);
    if (status != AuedStatus.ok) {
      throw AuedFileException(status, _take(_lastError()));
    }
  }

  /// How the aued asked to close unsaved folder `n` is doing.
  QuitState quitState(String settings, int n) =>
      switch (_withText(settings, (p, len) => _unsavedQuitState(p, len, n))) {
        0 => QuitState.running,
        1 => QuitState.closed,
        2 => QuitState.refused,
        _ => QuitState.unknown,
      };

  (FileBrowser?, BrowserAction) openBrowser(BrowserMode mode, String dir) =>
      _withOut(8, (out) {
        final handle = out.cast<Pointer<_Browser>>();
        final action = _action(
          _withText(dir, (p, n) => _browserNew(mode.index, p, n, handle)),
        );
        final b = handle.value;
        return (b == nullptr ? null : FileBrowser._(this, b, mode), action);
      });

  /// How strong a new password is, as a guide, and why if weak.
  PasswordRating passwordStrength(String password) {
    final code = _withSecret(password, (p, n) => _passwordStrength(p, n));
    return switch (code) {
      0 => (strength: PasswordStrength.strong, weakness: null),
      1 => (strength: PasswordStrength.fair, weakness: null),
      3 => (strength: PasswordStrength.weak, weakness: PasswordWeakness.common),
      4 => (
        strength: PasswordStrength.weak,
        weakness: PasswordWeakness.predictable,
      ),
      5 => (strength: PasswordStrength.weak, weakness: PasswordWeakness.simple),
      _ => (strength: PasswordStrength.weak, weakness: PasswordWeakness.short),
    };
  }

  /// What is at `path`.
  PathKind pathKind(String path) =>
      PathKind.values[_withText(path, (p, n) => _pathKind(p, n)).clamp(0, 2)];

  /// Whether `text` contains `filter`, ignoring case and accents, as
  /// the file browser filters names.
  bool matchesFilter(String text, String filter) => _withText(
    text,
    (t, tn) => _withText(filter, (f, fn) => _matchesFilter(t, tn, f, fn)),
  );

  /// A new workspace with one empty tab. Call [Workspace.dispose] when
  /// done.
  Workspace newWorkspace() => Workspace._(this, _workspaceNew());
}

/// The open tabs and the active tab's document. Positions are char
/// (Unicode code point) indices, as in the library: see [charToUtf16].
class Workspace {
  Workspace._(this._l, this._ws);

  final AuedLib _l;

  /// The library this workspace lives in.
  AuedLib get lib => _l;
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
  int open(String path) => _openWith(_l._tabOpen, path);

  /// Like [open], for a file encrypted with `password`, which later saves
  /// use again. Throws [AuedFileException] (`wrongPassword`).
  int openWithPassword(String path, String password) => _l._withOut(8, (out) {
    final index = out.cast<Size>();
    _check(
      _l._withText(
        path,
        (p, n) => _l._withSecret(
          password,
          (w, wn) => _l._tabOpenWithPassword(_ws, p, n, w, wn, index),
        ),
      ),
    );
    return index.value;
  });

  /// Like [open], but a path with nothing there yet opens an empty tab
  /// for it, which the first save creates.
  int openOrNew(String path) => _openWith(_l._tabOpenOrNew, path);

  int _openWith(
    int Function(Pointer<_Workspace>, Pointer<Uint8>, int, Pointer<Size>) f,
    String path,
  ) => _l._withOut(8, (out) {
    final index = out.cast<Size>();
    _check(_l._withText(path, (p, n) => f(_ws, p, n, index)));
    return index.value;
  });

  /// The tab's permanent id: it follows the tab when tabs move and is
  /// never given to another tab.
  int tabId(int index) => _l._tabId(_ws, index);

  /// Whether the tab is locked against edits (Ctrl+L, `--read-only`).
  /// The library only remembers it: the app blocks the edits.
  bool tabReadOnly(int index) => _l._tabReadOnly(_ws, index);
  bool setTabReadOnly(int index, bool readOnly) =>
      _l._tabSetReadOnly(_ws, index, readOnly);

  /// Where the tab with `id` is now, or null if it was closed.
  int? tabIndexOf(int id) {
    final index = _l._tabIndexOf(_ws, id);
    return index < 0 ? null : index;
  }

  void closeTab(int index) => _l._tabClose(_ws, index);
  bool moveTab(int from, int to) => _l._tabMove(_ws, from, to);

  /// Opens a document the system handed out (Android's picker) from its
  /// `bytes`: `address` (its `content://` URI) identifies it, `name` is
  /// shown and decides whether it is an age file; `password` opens one
  /// encrypted with it. One already open just becomes the active tab.
  /// Returns the tab's index; throws [AuedFileException].
  int openDocument(
    String address,
    String name,
    Uint8List bytes, {
    String password = '',
  }) => _l._withOut(8, (out) {
    final index = out.cast<Size>();
    _check(
      _l._withText(
        address,
        (a, an) => _l._withText(
          name,
          (n, nn) => _l._withBytes(
            bytes,
            (b, bn) => _l._withSecret(
              password,
              (w, wn) =>
                  _l._tabOpenDocument(_ws, a, an, n, nn, b, bn, w, wn, index),
            ),
          ),
        ),
      ),
    );
    return index.value;
  });

  /// Makes the bytes to save the active tab as a document, for the app to
  /// write: to its own address, or (Save as) to `address`, named `name`.
  /// [DocumentSave.auto] saves as before (an `.age` name to the key).
  /// Once written, [finishSave] marks it saved; if not, [dropSave].
  /// Throws [AuedFileException].
  PreparedSave prepareSave({
    String address = '',
    String name = '',
    DocumentSave how = DocumentSave.auto,
    String password = '',
  }) {
    const tokenSize = 8;
    final strSize = sizeOf<_Str>();
    return _l._withOut(tokenSize + strSize + 8, (out) {
      final token = out.cast<Uint64>();
      final bytes = Pointer<_Str>.fromAddress(out.address + tokenSize);
      final made = Pointer<Bool>.fromAddress(out.address + tokenSize + strSize);
      _check(
        _l._withText(
          address,
          (a, an) => _l._withText(
            name,
            (n, nn) => _l._withSecret(
              password,
              (w, wn) => _l._docPrepareSave(
                _ws,
                a,
                an,
                n,
                nn,
                how.index,
                w,
                wn,
                token,
                bytes,
                made,
              ),
            ),
          ),
        ),
      );
      return (
        token: token.value,
        bytes: _l._takeBytes(bytes.ref),
        keyMade: made.value,
      );
    });
  }

  /// The bytes of the save `token` were written: its tab is saved, unless
  /// it changed meanwhile. False if there is no such save or tab.
  bool finishSave(int token) => _l._docFinishSave(_ws, token);

  /// The bytes of the save `token` could not be written: it is forgotten.
  void dropSave(int token) => _l._docDropSave(_ws, token);

  /// The name to show for the tab at `index`: its document's, its file's,
  /// or the one given to it while untitled ('' for none).
  String tabDisplayName(int index) => _l._take(_l._tabDisplayName(_ws, index));

  /// Whether the tab at `index` is a document the system handed out
  /// rather than a file.
  bool tabIsDocument(int index) => _l._tabIsDocument(_ws, index);

  /// The tab's file path, or null for an untitled tab.
  String? tabPath(int index) {
    final path = _l._take(_l._tabPath(_ws, index));
    return path.isEmpty ? null : path;
  }

  bool tabIsDirty(int index) => _l._tabIsDirty(_ws, index);

  /// Whether the tab at `index` has an edit to undo, or one to redo.
  bool tabCanUndo(int index) => _l._tabCanUndo(_ws, index);
  bool tabCanRedo(int index) => _l._tabCanRedo(_ws, index);

  // ------------------------------------------------------------ views
  //
  // The window may show several views (groups), each on a tab (the same
  // or not), each with its own cursor and selection. The focused view's
  // tab is the active tab, which everything else here works on; these
  // draw the others.

  /// How many views (groups) the window is split into.
  int get viewCount => _l._viewCount(_ws);

  /// The view being edited, whose tab is the active tab.
  int get focusedView => _l._viewFocused(_ws);

  /// The index of the tab `view` shows, or null if there is no such view.
  int? viewTab(int view) {
    final index = _l._viewTab(_ws, view);
    return index < 0 ? null : index;
  }

  /// A second view on the active tab, from the same place, focused. False
  /// if there are two already.
  bool split() => _l._viewSplit(_ws);

  /// Back to one view, the focused one.
  void unsplit() => _l._viewUnsplit(_ws);

  /// Edits in `view` from now on; false if there is no such view.
  bool focusView(int view) => _l._viewFocus(_ws, view);

  /// Shows the tab at `index` in the other view (splitting first if
  /// needed) and focuses it.
  bool showInOtherView(int index) => _l._viewShowInOther(_ws, index);

  /// (cursor, mark or null) of `view` in its tab; null if no such view.
  (int, int?)? viewCaret(int view) => _l._withOut(16, (out) {
    final cursor = out.cast<Size>();
    final mark = (out + 8).cast<Int64>();
    if (!_l._viewCaret(_ws, view, cursor, mark)) return null;
    return (cursor.value, mark.value < 0 ? null : mark.value);
  });

  /// `view`'s column selection's char range on `line` of its tab, or
  /// null if it has none there.
  (int, int)? viewBlockRange(int view, int line) => _l._withOut(16, (out) {
    final start = out.cast<Size>();
    final end = (out + 8).cast<Size>();
    return _l._viewBlockRange(_ws, view, line, start, end)
        ? (start.value, end.value)
        : null;
  });

  // Views are groups, as in VS Code: columns side by side, each with
  // groups one above the other, numbered column by column, top to bottom.
  // Each group holds tabs of its own; a tab in several groups (a clone) is
  // one document with a cursor in each.

  /// The most columns of groups, and the most groups in a column.
  int get maxGroupColumns => _l._groupMaxColumns();
  int get maxGroupRows => _l._groupMaxRows();

  /// How many groups each column has, left to right.
  List<int> get groupColumns => [
    for (var c = 0; c < _l._groupColumns(_ws); c++) _l._groupColumnRows(_ws, c),
  ];

  /// (column, row) of group `view`, or null if there is no such group.
  (int, int)? groupPlace(int view) => _l._withOut(16, (out) {
    final column = out.cast<Size>();
    final row = (out + 8).cast<Size>();
    return _l._groupPlace(_ws, view, column, row)
        ? (column.value, row.value)
        : null;
  });

  /// The permanent id of group `view`, never reused; null if there is no
  /// such group.
  int? groupId(int view) {
    final id = _l._groupId(_ws, view);
    return id < 0 ? null : id;
  }

  /// The tabs group `view` holds, as indices, in the tab order.
  List<int> groupTabs(int view) => [
    for (var i = 0; i < _l._groupTabCount(_ws, view); i++)
      _l._groupTabAt(_ws, view, i),
  ];

  /// How many groups hold the tab at `index`: more than 1 for a clone.
  int groupsHolding(int index) => _l._groupHolders(_ws, index);

  /// A new group on the active tab, right of the focused one (a new
  /// column) or below it, focused. False if there is no room.
  bool splitGroup({bool below = false}) => _l._groupSplit(_ws, below);

  /// The tab at `index` also in group `to`, which shows it and is focused.
  bool cloneToGroup(int index, int to) => _l._groupClone(_ws, index, to);

  /// The tab at `index` also in a new group, right of the focused one or
  /// below it, focused.
  bool cloneToNewGroup(int index, {bool below = false}) =>
      _l._groupCloneNew(_ws, index, below);

  /// Moves the tab at `index` out of group `from` into group `to`,
  /// focused; `from` shows its next tab, or goes if that was its last.
  bool moveToGroup(int from, int index, int to) =>
      _l._groupMove(_ws, from, index, to);

  /// Moves the tab at `index` out of group `from` into a new group, right
  /// of `from` or below it, focused.
  bool moveToNewGroup(int from, int index, {bool below = false}) =>
      _l._groupMoveNew(_ws, from, index, below);

  /// Closes the tab at `index` in group `view`: a clone only leaves the
  /// group, the last copy closes the document. True if it closed.
  bool closeInGroup(int view, int index) => _l._groupClose(_ws, view, index);

  /// The tab at `index` read without switching to it, as [lengthChars],
  /// [lineCount], [lineText] and [lineStart] read the active one.
  int tabLengthChars(int index) => _l._tabLenChars(_ws, index);
  int tabLineCount(int index) => _l._tabLineCount(_ws, index);
  String tabLineText(int index, int line) =>
      _l._take(_l._tabLineText(_ws, index, line));
  int tabLineStart(int index, int line) => _l._tabLineStart(_ws, index, line);

  /// Where the image that `line` of the tab at `index` shows is, as a
  /// line of its own `![…](path)`; null if it isn't one, or the tab isn't
  /// a file on this device.
  String? tabImagePath(int index, String line) {
    final path = _l._take(
      _l._withText(line, (t, n) => _l._tabImagePath(_ws, index, t, n)),
    );
    return path.isEmpty ? null : path;
  }

  /// The bytes of the image that `line` of the tab at `index` shows,
  /// decrypted if the tab is encrypted; null if it isn't an image line.
  /// Read in another isolate, so a slow one (a password's, about a second)
  /// doesn't hold up the app. Throws [AuedFileException] if it can't be
  /// read or opened.
  Future<Uint8List?> tabImageBytes(int index, String line) async {
    final reader = _l._withText(
      line,
      (t, n) => _l._tabImageReader(_ws, index, t, n),
    );
    if (reader == nullptr) return null;
    try {
      return await _readImage(_l._path, reader.address);
    } finally {
      _l._imageReaderFree(reader);
    }
  }

  /// The tab at `index` as one HTML page titled `title`, with its images
  /// inside, decrypted if the tab is encrypted (File ▸ Export as HTML…);
  /// null for no such tab. Rendered in another isolate, as
  /// [tabImageBytes] reads.
  Future<Uint8List?> tabHtml(int index, String title) async {
    final export = _l._withText(
      title,
      (t, n) => _l._tabHtmlExport(_ws, index, t, n),
    );
    if (export == nullptr) return null;
    try {
      return await _renderHtml(_l._path, export.address);
    } finally {
      _l._htmlExportFree(export);
    }
  }

  static Future<Uint8List> _renderHtml(String? path, int export) => Isolate.run(
    () {
      final lib = AuedLib.load(path: path);
      return lib._takeBytes(lib._htmlExportRender(Pointer.fromAddress(export)));
    },
  );

  static Future<Uint8List> _readImage(String? path, int reader) =>
      Isolate.run(() => AuedLib.load(path: path)._readImageAt(reader));

  /// Why the tab at `index` can't take images ([AuedStatus.notAFile] or
  /// [AuedStatus.notSaved]); null if it can.
  AuedStatus? tabImagesRefused(int index) {
    final status = AuedStatus.fromCode(_l._tabImagesRefused(_ws, index));
    return status == AuedStatus.ok ? null : status;
  }

  /// Saves an image's `bytes` beside the active tab's file as `name` (such
  /// as `screenshot.png`; `-2`… added if taken) and inserts the line that
  /// shows it at the cursor, as one undo step. Throws [AuedFileException]
  /// (`notAFile`, `notSaved`, or why it couldn't be written). An encrypted
  /// tab's image is encrypted the same way, with `.age` added to `name`.
  void addImage(Uint8List bytes, String name) => _check(
    _l._withBytes(
      bytes,
      (b, bn) =>
          _l._withText(name, (n, nn) => _l._docAddImage(_ws, b, bn, n, nn)),
    ),
  );

  /// The line position `pos` is on in the tab at `index`.
  int tabLineOf(int index, int pos) => _l._tabLineOf(_ws, index, pos);

  /// The name given to an untitled tab, or null.
  String? tabName(int index) {
    final name = _l._take(_l._tabName(_ws, index));
    return name.isEmpty ? null : name;
  }

  /// Renames a tab: an untitled one takes `name`; one with a file has
  /// the file renamed in its folder. Throws [AuedFileException]
  /// (invalidArgument for a bad name, alreadyExists for a name taken).
  void renameTab(int index, String name) =>
      _check(_l._withText(name, (p, n) => _l._tabRename(_ws, index, p, n)));

  // ------------------------------------------------------------ files

  /// Saves the active tab; throws [AuedFileException] (`invalidArgument`
  /// for an untitled tab: use [saveAs]).
  void save() => _check(_l._docSave(_ws));

  /// Saves the active tab to `path`, which becomes its file. A name
  /// ending in `.age` saves it encrypted, and an encrypted tab stays
  /// encrypted. Returns whether the key file was just made (tell the
  /// user to keep a copy); throws [AuedFileException].
  bool saveAs(String path) => _l._withOut(8, (out) {
    final made = out.cast<Bool>();
    _check(_l._withText(path, (p, n) => _l._docSaveAs(_ws, p, n, made)));
    return made.value;
  });

  /// Saves the active tab to `path` encrypted to the key, whatever the
  /// name and however it was encrypted before (a password switches to the
  /// key); later saves use it again. Returns whether the key file was just
  /// made; throws [AuedFileException].
  bool saveAsWithKey(String path) => _l._withOut(8, (out) {
    final made = out.cast<Bool>();
    _check(_l._withText(path, (p, n) => _l._docSaveAsWithKey(_ws, p, n, made)));
    return made.value;
  });

  /// Saves the active tab to `path` encrypted with `password`, whatever
  /// the name; later saves use it again. Throws [AuedFileException].
  void saveAsWithPassword(String path, String password) => _check(
    _l._withText(
      path,
      (p, n) => _l._withSecret(
        password,
        (w, wn) => _l._docSaveAsWithPassword(_ws, p, n, w, wn),
      ),
    ),
  );

  /// Whether saving the active tab to `path` should first ask: the key or
  /// a password? `ownPath` for Ctrl+S to its own file.
  bool asksHowToEncrypt(String path, {bool ownPath = false}) =>
      _l._withText(path, (p, n) => _l._docAsksHowToEncrypt(_ws, p, n, ownPath));

  /// Uses the key file next to the settings file at `settings` for
  /// encrypted files. Without it they can't be opened or made.
  void useKey(String settings) =>
      _l._withText(settings, (p, n) => _l._workspaceUseKey(_ws, p, n));

  /// The key file in use, or null.
  /// Whether there is a key (made the first time a file is saved with
  /// it, or restored).
  bool get hasKey => _l._keyExists(_ws);

  /// Writes a backup of the key to `path`, encrypted with `password`.
  /// Throws [AuedFileException] (`noKey` if there is none yet).
  void backUpKey(String path, String password) => _check(
    _l._withText(
      path,
      (p, n) =>
          _l._withSecret(password, (w, wn) => _l._keyBackUp(_ws, p, n, w, wn)),
    ),
  );

  /// Makes the key in the file at `path` this one: a backup (opened with
  /// `password`) or a plain key file. Returns what happened and, when it
  /// replaced another key, where that one was kept. Throws
  /// [AuedFileException]: `needsPassword`, `wrongPassword`, `badKey` (not
  /// a key), `alreadyExists` (a different key is in use and `replace` is
  /// false).
  ({KeyRestored result, String? kept}) restoreKey(
    String path, {
    String? password,
    bool replace = false,
  }) => _l._withOut(2 * sizeOf<_Str>(), (out) {
    final result = out.cast<Int32>();
    final kept = Pointer<_Str>.fromAddress(out.address + sizeOf<_Str>());
    _check(
      _l._withText(
        path,
        (p, n) => _l._withSecret(
          password ?? '',
          (w, wn) => _l._keyRestore(_ws, p, n, w, wn, replace, result, kept),
        ),
      ),
    );
    final keptPath = _l._take(kept.ref);
    return (
      result: KeyRestored.values[result.value.clamp(0, 2)],
      kept: keptPath.isEmpty ? null : keptPath,
    );
  });

  String? get keyPath {
    final path = _l._take(_l._workspaceKeyPath(_ws));
    return path.isEmpty ? null : path;
  }

  /// How the tab at `index` is saved: UTF-8 for an encrypted one.
  TextEncoding tabEncoding(int index) {
    final code = _l._tabEncoding(_ws, index);
    return code >= 0 && code < TextEncoding.values.length
        ? TextEncoding.values[code]
        : TextEncoding.utf8;
  }

  /// Saves the active tab as UTF-8 from its next save on; until then it
  /// is unsaved, if it was another encoding.
  void useUtf8() => _l._docUseUtf8(_ws);

  /// Whether the tab is saved encrypted (a .age file).
  bool tabIsEncrypted(int index) => _l._tabIsEncrypted(_ws, index);

  /// Whether the tab is saved encrypted with a password.
  bool tabHasPassword(int index) => _l._tabHasPassword(_ws, index);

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

  /// Replaces the selection with `text` (empty deletes it) as one undo
  /// step and clears the mark; false if nothing is selected.
  bool replaceSelection(String text) =>
      _l._withText(text, (p, n) => _l._docReplaceSelection(_ws, p, n));
  void deleteBackward([int count = 1]) => _l._docDeleteBackward(_ws, count);
  void deleteForward([int count = 1]) => _l._docDeleteForward(_ws, count);
  bool undo() => _l._docUndo(_ws);
  bool redo() => _l._docRedo(_ws);
  bool get canUndo => _l._docCanUndo(_ws);
  bool get canRedo => _l._docCanRedo(_ws);

  // ------------------------------------------------------------ mark, copy

  /// The mark's position, or null if there is none.
  int? get mark {
    final m = _l._docMark(_ws);
    return m < 0 ? null : m;
  }

  void toggleMark() => _l._docToggleMark(_ws);
  void clearMark() => _l._docClearMark(_ws);

  /// The mark at the start and the cursor at the end.
  void selectAll() => _l._docSelectAll(_ws);

  /// Selects the word at the cursor; false on spaces or punctuation.
  bool selectWord() => _l._docSelectWord(_ws);

  /// Selects the cursor's line with its line break; false if it is empty.
  bool selectLine() => _l._docSelectLine(_ws);

  /// Selects from the cursor to the start of the document, the cursor
  /// staying; false with it already there.
  bool selectToStart() => _l._docSelectToStart(_ws);

  /// Selects from the cursor to the end of the document, the cursor
  /// staying; false with it already there.
  bool selectToEnd() => _l._docSelectToEnd(_ws);

  /// Duplicates the cursor's line, or the lines a selection or column
  /// selection covers, right below them, as one undo step; the cursor
  /// and the selection move to the copy.
  void duplicateLines() => _l._docDuplicateLines(_ws);

  /// Deletes the cursor's line with its line break, or the lines a
  /// selection or column selection covers, as one undo step; the cursor
  /// keeps its column. False if the document is empty.
  bool deleteLines() => _l._docDeleteLines(_ws);

  /// Deletes the text between the mark and the cursor as one undo step
  /// and returns it; null if nothing is selected.
  String? cut() => _optional((s) => _l._docCut(_ws, s));
  void setMark(int pos) => _l._docSetMark(_ws, pos);

  String? _optional(bool Function(Pointer<_Str>) f) =>
      _l._withOut(sizeOf<_Str>(), (out) {
        final s = out.cast<_Str>();
        return f(s) ? _l._take(s.ref) : null;
      });

  /// The text from the mark to the cursor, or null without a mark.
  String? get selectedText => _optional((s) => _l._docSelectedText(_ws, s));
  String? copyWord() => _optional((s) => _l._docCopyWord(_ws, s));

  /// The line at `offset` from the cursor's, without its line break.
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

  // ------------------------------------------------------ column selection

  /// Starts a column selection at the cursor, or ends the one there is.
  void toggleBlock() => _l._docBlockToggle(_ws);
  void clearBlock() => _l._docBlockClear(_ws);

  /// Starts one at (line, screen column), as Alt+drag does.
  void startBlockAt(int line, int col) => _l._docBlockStartAt(_ws, line, col);

  /// Moves its moving corner to (line, screen column).
  void setBlockHead(int line, int col) => _l._docBlockSetHead(_ws, line, col);

  /// Grows or shrinks it a line or a character, starting one at the
  /// cursor if there is none.
  void moveBlockHead(BlockMove dir) => _l._docBlockMove(_ws, dir.index);

  /// Its moving corner to the cursor, after Home, End or a page move.
  void blockFollowCursor() => _l._docBlockFollowCursor(_ws);

  /// (top line, bottom line, left column, right column), the right one
  /// not included; null without a column selection.
  (int, int, int, int)? get blockBounds => _l._withOut(32, (out) {
    final p = out.cast<Size>();
    return _l._docBlockBounds(_ws, p, p + 1, p + 2, p + 3)
        ? (p[0], p[1], p[2], p[3])
        : null;
  });

  bool get hasBlock => blockBounds != null;

  /// Its char range on `line`, or null if it doesn't cover the line.
  (int, int)? blockRange(int line) => _l._withOut(16, (out) {
    final start = out.cast<Size>();
    final end = (out + 8).cast<Size>();
    return _l._docBlockRange(_ws, line, start, end)
        ? (start.value, end.value)
        : null;
  });

  /// The (line, screen column) of position `pos`, as blocks count them.
  (int, int) screenLineCol(int pos) => _l._withOut(16, (out) {
    final line = out.cast<Size>();
    final col = (out + 8).cast<Size>();
    _l._docScreenLineCol(_ws, pos, line, col);
    return (line.value, col.value);
  });

  /// Its piece of each line, one per line; null without one.
  String? get blockText => _optional((s) => _l._docBlockText(_ws, s));

  /// Its text, removed from every line as one undo step.
  String? blockCut() => _optional((s) => _l._docBlockCut(_ws, s));

  /// `text` on every line (one line of text) or one line on each (as
  /// many as the block has), as one undo step. False for other text.
  bool blockInsert(String text) =>
      _l._withText(text, (p, n) => _l._docBlockInsert(_ws, p, n));

  /// Backspace and Delete on every line; false if nothing changed.
  bool blockBackspace() => _l._docBlockBackspace(_ws);
  bool blockDeleteForward() => _l._docBlockDeleteForward(_ws);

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

  /// Every match of `query` in every tab, in the tabs' order; `more` if
  /// there are more than the library lists.
  ({List<TabMatch> matches, bool more}) findInTabs(String query) =>
      _l._withOut(sizeOf<_Str>() + 1, (out) {
        final texts = out.cast<_Str>();
        final more = (out + sizeOf<_Str>()).cast<Bool>();
        final r = _l._withText(
          query,
          (p, n) => _l._findInTabs(_ws, p, n, texts, more),
        );
        final lines = _l._take(texts.ref).split('\n');
        if (r.ptr == nullptr) return (matches: const [], more: false);
        // Three ranges a match: (tab, line), (start, end), (from, to).
        int at(int match, int i) => r.ptr[6 * match + i];
        final matches = <TabMatch>[
          for (var m = 0; m < r.count ~/ 3; m++)
            (
              tab: at(m, 0),
              line: at(m, 1),
              start: at(m, 2),
              end: at(m, 3),
              text: lines[m],
              from: at(m, 4),
              to: at(m, 5),
            ),
        ];
        final hasMore = more.value;
        _l._rangesFree(r);
        return (matches: matches, more: hasMore);
      });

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

// ---------------------------------------------------------------- browser

enum BrowserMode { open, save }

/// A direction to grow a column selection in, in the library's order.
enum BlockMove { up, down, left, right }

/// What is at a path: for Save as, a folder can't be saved over and a
/// file needs consent.
enum PathKind { missing, file, folder }

/// What restoring a key did: there was none, it already was the key, or
/// it replaced another (kept beside it).
enum KeyRestored { installed, same, replaced }

/// How strong a new password is (a guide, not a guarantee).
enum PasswordStrength { weak, fair, strong }

/// Why a password is weak: under ten characters, one of the most used,
/// mostly repeats or sequences, or too few kinds of characters.
enum PasswordWeakness { short, common, predictable, simple }

/// A password's strength and, when weak, its main reason.
typedef PasswordRating = ({
  PasswordStrength strength,
  PasswordWeakness? weakness,
});

/// The kinds of rows the browser shows.
enum RowKind {
  /// `../`
  parent,
  folder,
  file,

  /// Open mode: create a file with the typed name.
  newFile,

  /// Save mode: save here under the typed name.
  saveHere,

  /// A typed path to a folder: go there.
  goToFolder,

  /// A typed path to a file: open or save there.
  typedFile,
}

class BrowserRow {
  const BrowserRow(this.kind, this.text);

  final RowKind kind;

  /// A name, a typed name or a typed path; empty for [RowKind.parent].
  final String text;

  @override
  bool operator ==(Object other) =>
      other is BrowserRow && other.kind == kind && other.text == text;

  @override
  int get hashCode => Object.hash(kind, text);

  @override
  String toString() => 'BrowserRow($kind, $text)';
}

/// What the app should do after an action in the browser.
sealed class BrowserAction {
  const BrowserAction();
}

class BrowserNone extends BrowserAction {
  const BrowserNone();
}

class BrowserOpen extends BrowserAction {
  const BrowserOpen(this.path);
  final String path;
}

class BrowserSave extends BrowserAction {
  const BrowserSave(this.path);
  final String path;
}

/// The folder can't be listed; `error` is the system's message.
class BrowserFolderFailed extends BrowserAction {
  const BrowserFolderFailed(this.dir, this.error);
  final String dir;
  final String error;
}

/// A typed path ending in `/` names no folder.
class BrowserNoSuchFolder extends BrowserAction {
  const BrowserNoSuchFolder(this.path);
  final String path;
}

/// The file browser for Open and Save as, shared with the console.
/// Call [dispose] when done.
/// What restoring the last run's unsaved changes did: how many tabs, and
/// the files (or names) to tell about: not found (kept in an untitled
/// tab), changed on disk since, with a password (kept in an untitled tab),
/// lost (couldn't be read) and failed (couldn't be opened).
/// How [Workspace.prepareSave] encrypts: as before, to the key, or with
/// a password (in the order the library numbers them).
enum DocumentSave { auto, key, password }

/// A document's bytes made for saving: written by the app, then
/// [Workspace.finishSave] or [Workspace.dropSave] with the token.
typedef PreparedSave = ({int token, Uint8List bytes, bool keyMade});

typedef RestoreReport = ({
  int tabs,
  List<String> notFound,
  List<String> changed,
  List<String> password,
  List<String> lost,
  List<String> failed,
});

/// How an aued asked to close ([AuedLib.askToQuit]) is doing: still
/// running, closed (its changes kept), refused (it has changes it can't
/// keep), or unknown (its folder can't be read).
enum QuitState { running, closed, refused, unknown }

/// Unsaved changes kept on disk between runs, beside the settings.
class UnsavedStore {
  UnsavedStore._(this._l, this._h);

  final AuedLib _l;
  Pointer<_Unsaved> _h;

  /// Frees the folder for the next run.
  void dispose() {
    _l._unsavedFree(_h);
    _h = nullptr;
  }

  /// The addresses of the last run's documents whose bytes [restore]
  /// needs: read each and give it with [addDocument].
  List<String> documents() {
    final text = _l._take(_l._unsavedDocuments(_h));
    return text.isEmpty ? [] : text.split('\u0000');
  }

  /// The bytes of the document at `address`, read for [restore]; one not
  /// given counts as not found.
  void addDocument(String address, Uint8List bytes) => _l._withText(
    address,
    (a, an) => _l._withBytes(
      bytes,
      (b, bn) => _l._unsavedAddDocument(_h, a, an, b, bn),
    ),
  );

  /// Reopens the last run's tabs in `ws` (once); without `all`, only
  /// those with unsaved changes and named untitled ones.
  RestoreReport restore(Workspace ws, {bool all = true}) =>
      _l._withOut(sizeOf<Size>() + sizeOf<_Str>(), (out) {
        final count = out.cast<Size>();
        final report = Pointer<_Str>.fromAddress(out.address + sizeOf<Size>());
        _l._unsavedRestore(_h, ws._ws, all, count, report);
        final lists = <String, List<String>>{};
        for (final line in _l._take(report.ref).split('\n')) {
          final tab = line.indexOf('\t');
          if (tab < 0) continue;
          (lists[line.substring(0, tab)] ??= []).add(line.substring(tab + 1));
        }
        return (
          tabs: count.value,
          notFound: lists['not_found'] ?? const [],
          changed: lists['changed'] ?? const [],
          password: lists['password'] ?? const [],
          lost: lists['lost'] ?? const [],
          failed: lists['failed'] ?? const [],
        );
      });

  /// Writes what changed in `ws`'s tabs; cheap when nothing did. Throws
  /// [AuedFileException].
  void keep(Workspace ws, {bool encryptAll = false}) =>
      ws._check(_l._unsavedKeep(_h, ws._ws, encryptAll));

  /// Whether every tab of `ws` has its changes kept (or none).
  bool allKept(Workspace ws) => _l._unsavedAllKept(_h, ws._ws);

  /// Whether the tab at `index` has its changes kept (or none).
  bool isKept(Workspace ws, int index) => _l._unsavedIsKept(_h, ws._ws, index);

  /// Whether another aued asked this one to close.
  bool get quitRequested => _l._unsavedQuitRequested(_h);

  /// Answers a request to close: `closing` (the changes kept, and this
  /// store about to be disposed) or refused.
  void answerQuit({required bool closing}) =>
      _l._unsavedAnswerQuit(_h, closing);

  /// Takes the tabs other auds left when they closed on request, for
  /// [restore]. Returns how many folders, or -1 on failure.
  int adopt() => _l._unsavedAdopt(_h);

  /// Deletes everything kept. Throws [AuedFileException].
  void clear() {
    final code = _l._unsavedClear(_h);
    final status = AuedStatus.fromCode(code);
    if (status != AuedStatus.ok) {
      throw AuedFileException(status, _l._take(_l._lastError()));
    }
  }
}

class FileBrowser {
  FileBrowser._(this._l, this._b, this.mode) {
    _refresh();
  }

  final AuedLib _l;
  Pointer<_Browser> _b;
  final BrowserMode mode;

  late String _dir;
  late String _filter;
  late List<BrowserRow> _rows;
  late int _selected;

  static const _kinds = {
    'u': RowKind.parent,
    'd': RowKind.folder,
    'f': RowKind.file,
    'n': RowKind.newFile,
    's': RowKind.saveHere,
    'g': RowKind.goToFolder,
    'p': RowKind.typedFile,
  };

  /// Reads the state back after a change: the rows in one call.
  void _refresh() {
    _dir = _l._take(_l._browserDir(_b));
    _filter = _l._take(_l._browserFilter(_b));
    final packed = _l._take(_l._browserRows(_b));
    _rows = packed.isEmpty
        ? const []
        : [
            for (final row in packed.split('\u0000'))
              BrowserRow(_kinds[row[0]] ?? RowKind.file, row.substring(1)),
          ];
    _selected = _l._browserSelected(_b);
  }

  void dispose() {
    _l._browserFree(_b);
    _b = nullptr;
  }

  String get dir => _dir;
  String get filter => _filter;
  List<BrowserRow> get rows => _rows;
  int get selected => _selected;

  void select(int index) {
    _l._browserSelect(_b, index);
    _selected = _l._browserSelected(_b);
  }

  void move(int delta) {
    _l._browserMove(_b, delta);
    _selected = _l._browserSelected(_b);
  }

  void setFilter(String text) {
    _l._withText(text, (p, n) => _l._browserSetFilter(_b, p, n));
    _refresh();
  }

  BrowserAction _act(_BrowserAction Function(Pointer<_Browser>) f) {
    final action = _l._action(f(_b));
    _refresh();
    return action;
  }

  /// Deletes the last typed character, or goes up if nothing is typed.
  BrowserAction backspace() => _act(_l._browserBackspace);
  BrowserAction goUp() => _act(_l._browserGoUp);

  /// Acts on the selected row (Enter, or a second click).
  BrowserAction activate() => _act(_l._browserActivate);
}
