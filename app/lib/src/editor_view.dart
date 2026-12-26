import 'dart:async';
import 'dart:io' show File, FileSystemException;
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;
import 'dart:ui' as ui show Image;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'rename.dart';
import 'ask.dart';
import 'file_dialogs.dart';
import 'layout.dart';
import 'line_images.dart';
import 'aued_ffi.dart';
import 'browser_panel.dart';
import 'clipboard_image.dart';
import 'editor_app.dart'
    show
        openFiles,
        EditorStyle,
        LanguageChoice,
        Translate,
        fileErrorText,
        openErrorMessage,
        themeSettings;
import 'find_bar.dart';
import 'edit_panel.dart';
import 'help_dialog.dart';
import 'key_bar.dart';
import 'key_dialogs.dart';
import 'key_press.dart';
import 'menus.dart';
import 'move_pad.dart';
import 'open_files.dart';
import 'password_dialogs.dart';
import 'paths.dart';
import 'preferences.dart';
import 'window.dart';
import 'recent.dart';
import 'scroll_bar.dart';
import 'instance.dart';
import 'storage.dart';
import 'open_folder.dart';
import 'settings_folder.dart';
import 'tab_search.dart';
import 'tab_strip.dart';
import 'unsaved_dialog.dart';
import 'touch.dart';
import 'trackpad.dart';

part 'other_view.dart';

/// The editing area and its status line. The editing logic is in the
/// Rust library; this widget draws the visible lines, turns keys, taps,
/// drags and IME input into library calls, and keeps the cursor in view.
///
/// Text input goes through Flutter's delta text input, so the system's
/// input methods work (Chinese pinyin, phone keyboards): text being
/// composed is drawn underlined at the cursor and only reaches the
/// document once committed, as one undo step.
class EditorView extends StatefulWidget {
  const EditorView({
    super.key,
    required this.workspace,
    required this.tr,
    this.lang = 'en',
    this.message,
    this.askPasswords = const [],
    this.autofocus = true,
    this.languageChoice,
    this.window,
    this.storage,
    this.instance,
    this.fileDialogs,
    this.openUnsaved,
    this.otherSessions,
    this.recent,
    this.preferences,
    this.remoteSession = false,
    this.themeMode = ThemeMode.system,
    this.onThemeMode,
  });

  /// Opens the unsaved changes kept between runs (beside the settings),
  /// while View ▸ Keep unsaved changes is on; null keeps none.
  final UnsavedStore Function()? openUnsaved;

  /// The app's settings, as whether the edit panel shows; null keeps
  /// them for this run only.
  final Preferences? preferences;

  /// Running over remote desktop, perhaps from a phone: the edit panel
  /// is on unless the menu turned it off.
  final bool remoteSession;

  /// The theme chosen in View ▸ Theme, and how to choose another; without
  /// `onThemeMode` the menu has no Theme.
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeMode;

  /// The recently used files: Open recent in the menu, and files opened
  /// or saved go first in it. Null for none.
  final RecentFiles? recent;

  /// The desktop window, sized from the menu and F11; null on phones.
  final WindowControl? window;

  /// On Android, access to the shared storage; null elsewhere.
  final Storage? storage;

  /// On desktops, the command lines later launches on this screen hand
  /// over; null elsewhere.
  final Instance? instance;

  /// auds running in other sessions or on other screens (desktops): at
  /// start, the user may bring their tabs here. Null never asks.
  final OtherSessions? otherSessions;

  /// The platform's Open and Save dialogs, used in place of the file
  /// browser while View ▸ System file dialogs is on; null where there
  /// are none.
  final FileDialogs? fileDialogs;

  final Workspace workspace;
  final Translate tr;

  /// The language code `tr` translates into.
  final String lang;

  /// Lets help change the language.
  final LanguageChoice? languageChoice;

  /// A first message for the status line, such as an error from opening.
  final String? message;

  /// Files from the command line encrypted with a password: each is
  /// asked for, and opened, once the editor is on screen.
  final List<String> askPasswords;
  final bool autofocus;

  @override
  State<EditorView> createState() => EditorViewState();
}

/// One line on screen: where it is and how it was laid out.
class _Visible {
  _Visible(
    this.line,
    this.y,
    this.painter,
    this.text,
    this.start, {
    this.image,
  });

  final int line;
  final double y;
  final TextPainter painter;
  final String text;

  /// The image an image line shows, below its text.
  final ui.Image? image;

  /// The char index where the line starts in the document.
  final int start;
}

class EditorViewState extends State<EditorView>
    with TextInputClient, DeltaTextInputClient, WidgetsBindingObserver {
  Workspace get _ws => widget.workspace;

  final FocusNode _focus = FocusNode(debugLabel: 'editor');
  final GlobalKey _areaKey = GlobalKey();

  // Laid-out lines, by line number; cleared on any edit or width change.
  final Map<int, TextPainter> _painters = {};
  final Map<int, String> _texts = {};
  TextPainter? _preeditPainter;

  double _textWidth = 0;

  // Word wrap: on, lines wrap at the view's width; off, each line is one
  // row and the view scrolls sideways, `_scrollX` pixels. Saved.
  late bool _wrap =
      widget.preferences?.flag(_wrapSetting, orElse: true) ?? true;
  double _scrollX = 0;
  static const _wrapSetting = 'word_wrap';

  /// With wrap off, how close to the view's edge the cursor may come.
  static const _sideMargin = 32.0;

  @visibleForTesting
  bool get wordWrap => _wrap;

  @visibleForTesting
  double get scrollX => _scrollX;
  double _height = 0;
  double _gutterWidth = 0;

  /// The width of one screen column of the text (the font is monospaced),
  /// for a column selection past the end of a line.
  double _cellWidth = 8;

  // Scroll position: the line at the top, and how far into it (pixels).
  int _topLine = 0;
  double _topOffset = 0;

  // Where ↑/↓ aim, so the column is kept across shorter rows.
  double? _goalX;
  bool _revealCursor = true;

  /// True if the mark was set by a drag, double-click or Shift+arrows:
  /// such a selection ends with the next plain move or click.
  bool _temporaryMark = false;

  String? _message;

  /// The size new tabs open at, in percent of [EditorStyle.body]'s: one
  /// of [zoomSteps], saved (View ▸ Use this zoom for new tabs).
  late int _defaultZoom = _savedZoom();
  static const _zoomSetting = 'zoom';

  /// Each tab's own size in each view, by (the view's group id, tab id),
  /// where it isn't the default: the same file shown in two views has
  /// one size in each. Not kept between runs.
  final Map<(int, int), int> _tabZooms = {};

  /// The size of tab `tab` in the view whose group is `group`.
  int _zoomIn(int? group, int tab) =>
      _tabZooms[(group ?? -1, tab)] ?? _defaultZoom;

  /// The active tab's size: one of [zoomSteps], or between them while
  /// pinching.
  int get _zoom =>
      _zoomIn(_ws.groupId(_ws.focusedView), _ws.tabId(_ws.activeTab));

  /// Each (group, tab) shown in a view now.
  Set<(int, int)> _viewTabs() => {
    for (var g = 0; g < _ws.viewCount; g++)
      for (final i in _ws.groupTabs(g)) (_ws.groupId(g) ?? -1, _ws.tabId(i)),
  };

  /// Runs `change` (tabs moved between views, shown in another, split,
  /// closed): a tab new to a view starts at the size it had where it
  /// came from (the view it left, else the one being edited), and the
  /// sizes of views it left are forgotten.
  void _keepZooms(void Function() change) {
    final before = _viewTabs();
    final sizes = Map.of(_tabZooms);
    final edited = _ws.groupId(_ws.focusedView) ?? -1;
    try {
      change();
    } finally {
      final now = _viewTabs();
      for (final (group, tab) in now.difference(before)) {
        final from =
            [
              for (final pair in before)
                if (pair.$2 == tab) pair,
            ]..sort((a, b) {
              int rank((int, int) p) =>
                  !now.contains(p) ? 0 : (p.$1 == edited ? 1 : 2);
              return rank(a) - rank(b);
            });
        final size = from.isEmpty ? null : sizes[from.first];
        if (size != null) _tabZooms[(group, tab)] = size;
      }
      _tabZooms.removeWhere((pair, _) => !now.contains(pair));
    }
  }

  /// The sizes Zoom in and Zoom out step through, as a browser's.
  static const zoomSteps = [
    50, 67, 75, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300, //
  ];

  /// The active tab's zoom, for tests.
  @visibleForTesting
  int get zoom => _zoom;

  /// The zoom new tabs open at, for tests.
  @visibleForTesting
  int get defaultZoom => _defaultZoom;

  /// File ▸ Open recent: read when the File menu opens.
  late List<String> _recentFiles = widget.recent?.list() ?? const [];

  // The edit panel: whether it is on (from the menu, saved), open (the
  // panel) or folded (its button), and how far it was dragged from the
  // bottom right corner.
  late bool _panelShown =
      widget.preferences?.flag(_panelSetting, orElse: _panelByDefault) ??
      _panelByDefault;
  // On phones the key bar comes instead, with a button for the panel;
  // over remote desktop the panel stands in for a missing keyboard.
  bool get _panelByDefault => widget.remoteSession;

  // The key bar above a phone's keyboard: whether it is on (from the
  // menu, saved), and its sticky Ctrl, Alt and Shift.
  late bool _keyBarShown =
      widget.preferences?.flag(_keyBarSetting, orElse: touchPlatform) ??
      touchPlatform;
  static const _keyBarSetting = 'key_bar';
  Sticky _barCtrl = Sticky.off;
  Sticky _barAlt = Sticky.off;
  Sticky _barShift = Sticky.off;
  late bool _panelOpen =
      widget.preferences?.flag(_panelOpenSetting, orElse: false) ?? false;
  int _panelSection = 0;

  /// The top left of the panel and its button in the text area; null
  /// for the start place.
  late Offset? _panelAt = _savedPanelAt();
  static const _panelSetting = 'edit_panel';
  static const _panelOpenSetting = 'edit_panel_open';
  static const _panelAtSetting = 'edit_panel_pos';

  /// The start place: this far from the left (about 3 cm on a desktop
  /// screen) and this many text lines down.
  static const _panelStartLeft = 120.0;
  static const _panelStartLines = 5;

  // Keyboard space: a band at the bottom, a percentage of the window's
  // height, for a phone's keyboard over remote desktop; saved. A tap on
  // the band hides it until a size is chosen again.
  late int _keyboardSpace = _savedKeyboardSpace();
  bool _keyboardSpaceHidden = false;

  /// The size the panel's button turns the band on with: the last one
  /// chosen, else a third.
  late int _keyboardSpaceSize = _keyboardSpace > 0 ? _keyboardSpace : 33;
  static const _keyboardSpaceSetting = 'keyboard_space';
  static const _keyboardSpaces = [0, 25, 33, 40, 50];

  // Open and Save as: the browser in place of the text.
  FileBrowser? _browser;
  final FocusNode _fieldFocus = FocusNode(debugLabel: 'browser field');

  /// The find bar's search, while it is open.
  _Search? _search;
  final _query = TextEditingController();
  final _replacement = TextEditingController();
  final FocusNode _queryFocus = FocusNode(debugLabel: 'find');
  final _tabQuery = TextEditingController();
  final FocusNode _tabQueryFocus = FocusNode(debugLabel: 'find in tabs');
  final FocusNode _replacementFocus = FocusNode(debugLabel: 'replace');

  /// What each tab not on screen was showing, by tab id.
  final Map<int, _TabView> _tabViews = {};

  // Groups (views): the editor is the focused group's; `_scrolls` keeps
  // where each other group is scrolled, by group id. Each column's share
  // of the width and, by column, each group's share of its height. With
  // two groups, how the window is split and the first one's share are
  // saved.
  final Map<int, _ViewScroll> _scrolls = {};

  /// Each group's place on screen, to drop a dragged tab on, by group id.
  final Map<int, GlobalKey> _groupKeys = {};
  List<double> _columnShares = [1.0];
  final Map<int, List<double>> _rowShares = {};
  late final double _splitRatio = _savedSplitRatio();
  final GlobalKey _editorKey = GlobalKey();
  // Before the layout was kept whole: how a window of two views was
  // split, and the first one's share. Read when there is no layout.
  static const _splitSetting = 'split';
  static const _splitRatioSetting = 'split_ratio';

  /// The views as they are, kept for next time (see layout.dart): what was
  /// last written, and a cheap summary of the views to see when to write
  /// again.
  static const _layoutSetting = 'layout';
  String? _layoutSaved;
  String? _layoutSummary;
  bool _layoutPending = false;

  /// A line between views being dragged: the sizes are kept once it is
  /// let go.
  bool _resizing = false;

  /// View ▸ Reopen files at start: each view's files open again in it
  /// next time. Off, the views and their sizes still come back. Saved.
  late bool _reopenFiles =
      widget.preferences?.flag(_reopenSetting, orElse: true) ?? true;
  static const _reopenSetting = 'reopen_files';

  @visibleForTesting
  bool get reopenFiles => _reopenFiles;

  void _toggleReopenFiles() {
    setState(() => _reopenFiles = !_reopenFiles);
    widget.preferences?.setFlag(_reopenSetting, _reopenFiles);
  }

  /// Asks before the app quits with unsaved changes, and keeps them
  /// when it leaves the foreground.
  late final AppLifecycleListener _lifecycle;

  /// View ▸ Keep unsaved changes: they are written beside the settings
  /// as you work and come back next time, and quitting doesn't ask about
  /// them. Saved; on unless turned off.
  late bool _keepUnsaved =
      widget.preferences?.flag(_keepUnsavedSetting, orElse: true) ?? true;
  static const _keepUnsavedSetting = 'keep_unsaved';

  @visibleForTesting
  bool get keepUnsaved => _keepUnsaved;

  /// Where they are kept, while on.
  UnsavedStore? _unsaved;

  /// Writes them every few seconds.
  Timer? _keepTimer;

  /// A failed write was told already (told once until one works).
  bool _keepFailed = false;

  /// Takes the folder of unsaved changes, brings back what the last run
  /// left (its tabs, or only those with changes when files aren't
  /// reopened), and starts keeping. Says how it went.
  void _openUnsaved() {
    final store = _takeUnsaved();
    if (store != null) _restoreUnsaved(store);
  }

  /// The store of unsaved changes, opened but not restored yet; null if
  /// not kept, or it couldn't be opened (said on the status line).
  UnsavedStore? _takeUnsaved() {
    final open = widget.openUnsaved;
    if (open == null || !_keepUnsaved || _unsaved != null) return null;
    try {
      return open();
    } on AuedFileException catch (e) {
      _message ??= widget.tr('unsaved-open-failed', {'error': e.message});
      return null;
    }
  }

  /// Brings back what `store` holds and starts keeping into it.
  void _restoreUnsaved(UnsavedStore store) {
    final tr = widget.tr;
    _unsaved = store;
    final report = store.restore(_ws, all: _reopenFiles);
    if (report.tabs > 0) {
      _message = tr('unsaved-restored', {'count': '${report.tabs}'});
    }
    if (reportHasNotes(report)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showRestoreReport(context, tr, report);
      });
    }
    _keepTimer = Timer.periodic(const Duration(seconds: 3), (_) => _keepNow());
  }

  /// Writes what changed since the last time; cheap when nothing did. A
  /// failure is told once.
  void _keepNow() {
    final store = _unsaved;
    if (store == null) return;
    if (store.quitRequested) {
      unawaited(_answerQuitRequest(store));
      return;
    }
    try {
      store.keep(_ws);
      _keepFailed = false;
    } on AuedFileException catch (e) {
      if (!_keepFailed && mounted) {
        _keepFailed = true;
        _say(widget.tr('unsaved-keep-failed', {'error': e.message}));
      }
    }
  }

  /// Another session asked this aued to close, to bring its tabs there:
  /// it does if every change can be kept, else says why and stays.
  Future<void> _answerQuitRequest(UnsavedStore store) async {
    try {
      store.keep(_ws);
    } on AuedFileException {
      // Not all kept: refused below.
    }
    if (!store.allKept(_ws)) {
      store.answerQuit(closing: false);
      if (mounted) _say(widget.tr('quit-request-refused'));
      return;
    }
    _writeLayout();
    store.answerQuit(closing: true);
    _releaseUnsaved();
    await exitApp();
  }

  /// Whether the store was let go by [_releaseUnsaved] while the app
  /// stays.
  bool _released = false;

  /// Writes what changed and lets the store's folder go, as the app ends:
  /// on Android the process may outlive the app, and its next start (in
  /// the same process) would find the folder still held and restore
  /// nothing.
  void _releaseUnsaved() {
    final store = _unsaved;
    if (store == null) return;
    _keepTimer?.cancel();
    _keepTimer = null;
    try {
      store.keep(_ws);
    } on AuedFileException {
      // Kept as far as it could be.
    }
    store.dispose();
    _unsaved = null;
    _released = true;
  }

  /// Back after [_releaseUnsaved] with the same tabs (Android brought the
  /// app back after all): keeps into the store again, restoring nothing.
  void _takeBackUnsaved() {
    if (!_released) return;
    _released = false;
    final store = _takeUnsaved();
    if (store == null) return;
    _unsaved = store;
    _keepTimer = Timer.periodic(const Duration(seconds: 3), (_) => _keepNow());
    _keepNow();
  }

  /// Whether the tab at `index` has its changes kept, so quitting needn't
  /// ask about it.
  bool _isKept(int index) => _unsaved?.isKept(_ws, index) ?? false;

  /// View ▸ Keep unsaved changes. Turning it off asks first, then deletes
  /// what is kept; on, it starts keeping (and brings back any left).
  Future<void> _toggleKeepUnsaved() async {
    final tr = widget.tr;
    if (_keepUnsaved) {
      if (!await askYesNo(context, tr, tr('unsaved-off-question'))) return;
      _keepTimer?.cancel();
      _keepTimer = null;
      try {
        _unsaved?.clear();
      } on AuedFileException catch (e) {
        _say(tr('unsaved-keep-failed', {'error': e.message}));
      }
      _unsaved?.dispose();
      _unsaved = null;
    }
    if (!mounted) return;
    setState(() => _keepUnsaved = !_keepUnsaved);
    widget.preferences?.setFlag(_keepUnsavedSetting, _keepUnsaved);
    if (_keepUnsaved) {
      setState(_openUnsaved);
      _keepNow();
    }
  }

  TextInputConnection? _input;
  TextEditingValue _ime = TextEditingValue.empty;

  /// Text the input method is composing, not in the document yet.
  String _preedit = '';
  Rect? _caretRect;

  // ------------------------------------------------------------ for tests

  @visibleForTesting
  double get textLeft => _gutterWidth;

  @visibleForTesting
  String get preedit => _preedit;

  @visibleForTesting
  int get topLine => _topLine;

  /// Where the caret is on the screen, if it shows.
  @visibleForTesting
  Rect? get caretOnScreen {
    final caret = _caretRect;
    final text = _focus.context;
    if (text == null || !text.mounted) return null;
    final box = text.findRenderObject();
    if (caret == null || box is! RenderBox || !box.attached) return null;
    return caret.shift(box.localToGlobal(Offset.zero));
  }

  @visibleForTesting
  double get topOffset => _topOffset;

  @visibleForTesting
  List<int> visibleLines() => [for (final v in _visible()) v.line];

  @visibleForTesting
  FileBrowser? get browser => _browser;

  /// The search matches and the current one; null while the find bar is
  /// closed.
  @visibleForTesting
  (List<(int, int)>, int)? get search =>
      _search == null ? null : (_search!.matches, _search!.current);

  /// The text style the lines are laid out with, colored by the theme.
  @visibleForTesting
  TextStyle get textStyle => _style;

  // ------------------------------------------------------------ lifecycle

  @override
  void initState() {
    super.initState();
    _message = widget.message;
    _focus.addListener(_focusChanged);
    _queryFocus.addListener(_typingChanged);
    _tabQueryFocus.addListener(_typingChanged);
    _replacementFocus.addListener(_typingChanged);
    _lifecycle = AppLifecycleListener(
      onExitRequested: _onExitRequested,
      // Leaving the foreground (a phone may then close the app unasked).
      onStateChange: (state) {
        switch (state) {
          case AppLifecycleState.resumed:
            _takeBackUnsaved();
          case AppLifecycleState.detached:
            _releaseUnsaved();
          default:
            _keepNow();
        }
      },
    );
    WidgetsBinding.instance.addObserver(this);
    _readWindow();
    // Before the views: their files then go back to them. On Android,
    // documents kept from the last run are read first, if there are any.
    widget.instance?.onOpen(_handedOver);
    // aued open elsewhere (another session or screen): ask first.
    final others = _keepUnsaved && widget.storage == null
        ? widget.otherSessions?.held() ?? const <int>[]
        : const <int>[];
    if (others.isNotEmpty) {
      _restoring = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_askAboutOthers()),
      );
      _askPasswordsLater();
      return;
    }
    final store = _takeUnsaved();
    final storage = widget.storage;
    final wanted = {
      ...?store?.documents(),
      if (_reopenFiles) ...?_savedLayout()?.documentAddresses(),
    }.toList();
    if (storage == null || wanted.isEmpty) {
      if (store != null) _restoreUnsaved(store);
      _restoreLayout();
      _startReceiving();
    } else {
      _restoring = true;
      unawaited(_restoreWithDocuments(storage, store, wanted));
    }
    _askPasswordsLater();
  }

  /// The files from the command line that need their password, asked
  /// once the editor shows.
  void _askPasswordsLater() {
    if (widget.askPasswords.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        for (final path in widget.askPasswords) {
          if (!mounted) return;
          await _openWithPassword(path);
        }
      });
    }
  }

  /// At start, with aued open in other sessions: asks whether to bring
  /// their tabs here (closing them), open another one, or not open; then
  /// restores as usual.
  Future<void> _askAboutOthers() async {
    final tr = widget.tr;
    final sessions = widget.otherSessions!;
    String? note;
    while (true) {
      if (!mounted) return;
      final choice = await askOtherSessions(context, tr, note: note);
      if (!mounted) return;
      switch (choice) {
        case OtherSessionChoice.cancel:
          await exitApp();
          return;
        case OtherSessionChoice.another:
          _finishStart(adopt: false);
          return;
        case OtherSessionChoice.bring:
          setState(() => _message = tr('other-session-closing'));
          note = await _closeOthers(sessions, sessions.held());
          if (!mounted) return;
          if (note == null) {
            _finishStart(adopt: true);
            return;
          }
          setState(() => _message = null);
      }
    }
  }

  /// Asks the auds holding `others` to close, and waits for them: null
  /// once all closed, else why not.
  Future<String?> _closeOthers(OtherSessions sessions, List<int> others) async {
    final tr = widget.tr;
    try {
      for (final n in others) {
        sessions.askToQuit(n);
      }
    } on AuedFileException catch (e) {
      return tr('unsaved-keep-failed', {'error': e.message});
    }
    final deadline = DateTime.now().add(closeOthersWait);
    var waiting = [...others];
    while (waiting.isNotEmpty) {
      final still = <int>[];
      for (final n in waiting) {
        switch (sessions.state(n)) {
          case QuitState.closed:
            break;
          case QuitState.refused:
            return tr('other-session-refused');
          case QuitState.running || QuitState.unknown:
            still.add(n);
        }
      }
      waiting = still;
      if (waiting.isEmpty) return null;
      if (DateTime.now().isAfter(deadline) || !mounted) {
        return tr('other-session-no-answer');
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return null;
  }

  /// How long to wait for other auds to close: they look every 3 s.
  @visibleForTesting
  static Duration closeOthersWait = const Duration(seconds: 15);

  /// Restores the unsaved changes (with `adopt`, also those left by the
  /// auds that closed when asked) and the views, then goes on as a start
  /// does.
  void _finishStart({required bool adopt}) {
    setState(() {
      final store = _takeUnsaved();
      if (store != null) {
        if (adopt) store.adopt();
        _restoreUnsaved(store);
      }
      _restoreLayout();
      _restoring = false;
    });
    _startReceiving();
    _focusEditor();
  }

  /// A later launch on this screen handed over its command line: its
  /// files open here, as at start, and the window comes forward (the
  /// runner does that).
  Future<void> _handedOver(List<String> args) async {
    if (!mounted) return;
    final asks = <String>[];
    String? message;
    _changeTabs(() {
      message = openFiles(_ws, widget.tr, args, needPassword: asks);
    });
    final paths = args.where((a) => !a.startsWith('-')).toList();
    if (paths.isNotEmpty && message == null && asks.isEmpty) {
      _remember(_ws.tabPath(_ws.activeTab));
      message = widget.tr('opened', {'file': shortName(paths.first)});
    }
    if (message != null) _say(message!);
    setState(() {});
    for (final path in asks) {
      if (!mounted) return;
      await _openWithPassword(path);
    }
    _focusEditor();
  }

  /// The start is still reading documents to restore: nothing is kept
  /// yet, so the last run's views and changes aren't written over.
  bool _restoring = false;

  /// Restores unsaved changes and views once the documents at `wanted`
  /// are read; then takes what other apps sent.
  Future<void> _restoreWithDocuments(
    Storage storage,
    UnsavedStore? store,
    List<String> wanted,
  ) async {
    var read = <PickedDocument>[];
    try {
      read = await storage.readDocuments(wanted);
    } on MissingPluginException {
      // No Android here: none can be read.
    } on PlatformException {
      // Counted as not found.
    }
    if (!mounted) {
      store?.dispose();
      return;
    }
    setState(() {
      if (store != null) {
        for (final doc in read) {
          store.addDocument(doc.address, doc.bytes);
        }
        _restoreUnsaved(store);
      }
      _restoreLayout({for (final doc in read) doc.address: doc});
      _restoring = false;
    });
    _startReceiving();
  }

  /// What other apps sent: after the restored tabs, so it is added to
  /// them, not replaced. Then the access to documents no longer used is
  /// given back.
  void _startReceiving() {
    final storage = widget.storage;
    if (storage == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      storage.onIncoming(_receive);
      try {
        await _receive(await storage.incoming());
      } on MissingPluginException {
        return; // No Android here.
      }
      if (mounted) await _tidyAccess();
    });
  }

  /// Keeps access only to the documents in the recent files or open.
  Future<void> _tidyAccess() async {
    final storage = widget.storage;
    if (storage == null) return;
    final keep = {
      for (final entry in widget.recent?.list() ?? const <String>[])
        if (splitEntry(entry).name != null) splitEntry(entry).path,
      for (var i = 0; i < _ws.tabCount; i++)
        if (_ws.tabIsDocument(i)) ?_ws.tabPath(i),
    };
    try {
      await storage.tidyAccess(keep.toList());
    } on MissingPluginException {
      // No Android here.
    } on PlatformException {
      // Tried again next start.
    }
  }

  @override
  void dispose() {
    widget.storage?.onIncoming(null);
    widget.instance?.onOpen(null);
    _keepTimer?.cancel();
    // A last write, with no message: the view is going away.
    try {
      _unsaved?.keep(_ws);
    } on AuedFileException {
      // Kept as far as it could be.
    }
    _unsaved?.dispose();
    _finishSaveAs();
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    _lineImages.dispose();
    _trackpad.dispose();
    _focus.removeListener(_focusChanged);
    _queryFocus.removeListener(_typingChanged);
    _tabQueryFocus.removeListener(_typingChanged);
    _replacementFocus.removeListener(_typingChanged);
    _focus.dispose();
    _fieldFocus.dispose();
    _query.dispose();
    _replacement.dispose();
    _queryFocus.dispose();
    _tabQuery.dispose();
    _tabQueryFocus.dispose();
    _tabSearchTimer?.cancel();
    _replacementFocus.dispose();
    _browser?.dispose();
    _input?.close();
    _longPress?.cancel();
    _searchTimer?.cancel();
    _selectionTimer?.cancel();
    _clearLayout();
    super.dispose();
  }

  /// The find fields' focus decides the keyboard space too.
  void _typingChanged() {
    if (_keyboardSpace > 0) setState(() {});
  }

  void _focusChanged() {
    if (_focus.hasFocus) {
      // Back from the phone's menu panel, the keyboard only as it was.
      final menu = _keyboardBeforeMenu;
      _keyboardBeforeMenu = null;
      _openInput(show: menu ?? _keyboardOnTap);
    } else {
      _input?.close();
      _input = null;
    }
    setState(() {});
  }

  // ------------------------------------------------------------ layout

  /// The text style with the theme's color; the laid-out lines use it.
  TextStyle _style = EditorStyle.body;
  _Colors _colors = const _Colors(
    gutter: Color(0xFF8A8A8A),
    selection: Color(0x553D7EFF),
    caret: Color(0xFF1E1E1E),
    match: Color(0x40FFC107),
    currentMatch: Color(0xA0FF9800),
  );

  /// Takes the theme's colors; a change (light to dark) lays the lines
  /// out again.
  void _useColors(ColorScheme scheme) {
    final style = _zoomed.copyWith(color: scheme.onSurface);
    if (style != _style) {
      _style = style;
      _clearLayout();
    }
    _colors = _Colors(
      gutter: scheme.outline,
      selection: scheme.primary.withValues(alpha: 0.28),
      caret: scheme.primary,
      match: scheme.tertiaryContainer.withValues(alpha: 0.6),
      currentMatch: scheme.tertiary.withValues(alpha: 0.45),
      selectionMatch: scheme.secondary.withValues(alpha: 0.16),
      lineHighlight: scheme.primary.withValues(alpha: 0.07),
      lineHighlightFaint: scheme.primary.withValues(alpha: 0.035),
      currentNumber: scheme.onSurface,
    );
  }

  void _clearLayout() {
    for (final p in _painters.values) {
      p.dispose();
    }
    _painters.clear();
    _texts.clear();
    _shownImages.clear();
    _preeditPainter?.dispose();
    _preeditPainter = null;
  }

  /// The images that image lines show, for both views.
  late final _lineImages = LineImages(() {
    if (!mounted) return;
    _clearLayout();
    setState(() {});
  });

  /// The image each laid-out line shows, by line.
  final Map<int, ui.Image> _shownImages = {};

  /// The image an image line of the tab at `tab` shows, once it is ready.
  ui.Image? _imageIn(int tab, String text) {
    if (!text.contains('![')) return null;
    final path = _ws.tabImagePath(tab, text);
    if (path == null) return null;
    return _lineImages.image(path, () => _ws.tabImageBytes(tab, text));
  }

  TextPainter _layout(
    String text, {
    String preedit = '',
    int at = 0,
    ui.Image? image,
  }) {
    final TextSpan span;
    if (preedit.isEmpty) {
      span = TextSpan(text: text, style: _style);
    } else {
      final split = charToUtf16(text, at);
      span = TextSpan(
        style: _style,
        children: [
          TextSpan(text: text.substring(0, split)),
          TextSpan(
            text: preedit,
            style: const TextStyle(decoration: TextDecoration.underline),
          ),
          TextSpan(text: text.substring(split)),
        ],
      );
    }
    final width = math.max(_textWidth, 1.0);
    return layoutLine(
      span,
      maxWidth: _wrap ? width : double.infinity,
      image: image,
      size: image == null
          ? Size.zero
          : imageSize(image, width - 4, MediaQuery.devicePixelRatioOf(context)),
    );
  }

  /// How many laid-out lines to keep before trimming, and how far above
  /// and below the top line they are kept then.
  static const _keepLayouts = 1000;
  static const _keepAround = 300;

  /// Forgets the laid-out lines far from the view, so scrolling through a
  /// long document doesn't keep every line it passed.
  void _trimLayout() {
    if (_painters.length <= _keepLayouts && _texts.length <= _keepLayouts) {
      return;
    }
    bool far(int line) => (line - _topLine).abs() > _keepAround;
    _painters.removeWhere((line, p) {
      if (!far(line)) return false;
      p.dispose();
      return true;
    });
    _shownImages.removeWhere((line, _) => far(line));
    _texts.removeWhere((line, _) => far(line));
  }

  /// How many lines are laid out now; for tests.
  @visibleForTesting
  int get layoutCount => _painters.length;

  /// How tall `line` is laid out, an image below it included; for tests.
  @visibleForTesting
  double lineHeight(int line) => _painter(line).height;

  /// The line's text as in the document.
  String _text(int line) => _texts[line] ??= _ws.lineText(line);

  /// The line laid out, including any text being composed in it.
  TextPainter _painter(int line) {
    if (_preedit.isNotEmpty && line == _ws.cursorLineCol.$1) {
      return _preeditPainter ??= _layout(
        _text(line),
        preedit: _preedit,
        at: _ws.cursorLineCol.$2,
      );
    }
    return _painters[line] ??= () {
      final text = _text(line);
      final image = _imageIn(_ws.activeTab, text);
      if (image != null) _shownImages[line] = image;
      return _layout(text, image: image);
    }();
  }

  double _rowHeight(int line) => _painter(line).preferredLineHeight;

  /// The caret's top-left within the line's layout.
  Offset _caretIn(int line, int col) {
    final offset = charToUtf16(_text(line), col + _preedit.runes.length);
    return _painter(line)
        .getOffsetForCaret(TextPosition(offset: offset), Rect.zero);
  }

  void _measureGutter() {
    final digits = '${_ws.lineCount}'.length;
    final p = TextPainter(
      text: TextSpan(text: '0' * digits, style: _zoomed),
      textDirection: TextDirection.ltr,
    )..layout();
    _cellWidth = p.width / digits;
    p.dispose();
    _gutterWidth = _gutterFor(_ws.lineCount);
  }

  // ------------------------------------------------------------ line numbers

  /// Whether lines are numbered (View ▸ Line numbers), saved.
  late bool _lineNumbers =
      widget.preferences?.flag(_lineNumbersSetting, orElse: true) ?? true;
  static const _lineNumbersSetting = 'line_numbers';

  @visibleForTesting
  bool get lineNumbers => _lineNumbers;

  void _toggleLineNumbers() {
    setState(() => _lineNumbers = !_lineNumbers);
    widget.preferences?.setFlag(_lineNumbersSetting, _lineNumbers);
  }

  /// Without numbers, room for the cursor at a line's start.
  static const _bareGutter = 4.0;

  /// The space left of the numbers and between them and the text: less on
  /// a phone, where the width is precious.
  static double get _numberLeft => touchPlatform ? 4 : 8;
  static double get _numberGap => touchPlatform ? 6 : 12;

  /// The numbers' style: smaller than the text on a phone.
  TextStyle get _numberStyle => _numberStyleOf(_style);

  /// The numbers' style beside text in `style`.
  static TextStyle _numberStyleOf(TextStyle style) =>
      touchPlatform ? style.copyWith(fontSize: style.fontSize! * 0.85) : style;

  /// The width of the line numbers' column for a document of `lines`
  /// lines (where the text starts), beside text in `style` (the edited
  /// tab's if none).
  double _gutterFor(int lines, [TextStyle? style]) {
    if (!_lineNumbers) return _bareGutter;
    final digits = '$lines'.length;
    final p = TextPainter(
      text: TextSpan(
        text: '0' * digits,
        style: style == null ? _numberStyle : _numberStyleOf(style),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = _numberLeft + p.width + _numberGap;
    p.dispose();
    return width;
  }

  // ------------------------------------------------------------ scrolling

  /// Moves the top of the view by `dy` pixels, between lines as needed.
  void _moveTop(double dy) {
    final count = _ws.lineCount;
    _topOffset += dy;
    while (_topOffset < 0 && _topLine > 0) {
      _topLine--;
      _topOffset += _painter(_topLine).height;
    }
    if (_topOffset < 0) _topOffset = 0;
    while (_topLine < count - 1 && _topOffset >= _painter(_topLine).height) {
      _topOffset -= _painter(_topLine).height;
      _topLine++;
    }
  }

  /// Scrolls by `dy` pixels, stopping when the last line reaches the
  /// bottom (as in the console).
  void _scrollBy(double dy) {
    _moveTop(dy);
    final count = _ws.lineCount;
    // The text ends at the bottom, or above the phone's menu panel while
    // it is open, so its last lines can show above it.
    final end = _height - _underMenu;
    var below = -_topOffset;
    for (var l = _topLine; l < count && below < end; l++) {
      below += _painter(l).height;
    }
    if (below < end) _moveTop(below - end);
  }

  /// How much of the text the phone's menu panel covers while open.
  double _underMenu = 0;

  /// Where the phone's menu acts, for its panel's top: the cursor's line
  /// and the start of its text.
  String _menuWhere() {
    final (line, _) = _ws.cursorLineCol;
    final text = _ws.lineText(line).trim();
    final number = '${line + 1}';
    return text.isEmpty
        ? widget.tr('menu-where-line', {'line': number})
        : widget.tr('menu-where', {'line': number, 'text': text});
  }

  /// The phone's menu panel opening over the bottom `share` of the
  /// screen: the cursor's line comes into the text left above it.
  void _menuOpening(double share) {
    // From the window: the Scaffold hides the keyboard's inset from us.
    _keyboardBeforeMenu = View.of(context).viewInsets.bottom > 0;
    // Not while the text isn't shown (the file browser in its place).
    final text = _focus.context;
    if (text == null || !text.mounted) return;
    final box = text.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final screen = MediaQuery.sizeOf(context).height;
    final above = math.min(_height, screen * (1 - share) - top);
    if (above < _rowHeight(_ws.cursorLineCol.$1)) return;
    setState(() {
      _underMenu = _height - above;
      _ensureCursorVisible(above);
    });
  }

  /// Whether the system keyboard showed as the phone's menu panel
  /// opened (taking the focus), to show it again, or not, as the panel
  /// gives the focus back.
  bool? _keyboardBeforeMenu;

  void _menuClosed() {
    // The focus came back already, if it was going to.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _keyboardBeforeMenu = null,
    );
    if (_underMenu == 0 || !mounted) return;
    setState(() => _underMenu = 0);
  }

  /// Scrolls so the cursor shows in the top `height` of the text (all of
  /// it by default).
  void _ensureCursorVisible([double? height]) {
    final shown = height ?? _height;
    final (line, col) = _ws.cursorLineCol;
    final caretY = _caretIn(line, col).dy;
    final rowH = _rowHeight(line);
    if (line < _topLine || (line == _topLine && caretY < _topOffset)) {
      _topLine = line;
      _topOffset = caretY;
      return;
    }
    var y = -_topOffset;
    for (var l = _topLine; l < line; l++) {
      y += _painter(l).height;
      if (y > shown) {
        // Far below: put the caret's row at the bottom.
        _topLine = line;
        _topOffset = caretY;
        _moveTop(rowH - shown);
        return;
      }
    }
    y += caretY;
    if (y + rowH > shown) _moveTop(y + rowH - shown);
  }

  List<_Visible> _visible() {
    final count = _ws.lineCount;
    final lines = <_Visible>[];
    var y = -_topOffset;
    for (var l = _topLine; l < count && y < _height; l++) {
      final p = _painter(l);
      lines.add(
        _Visible(l, y, p, _text(l), _ws.lineStart(l), image: _shownImages[l]),
      );
      y += p.height;
    }
    return lines;
  }

  // ------------------------------------------------------------ positions

  /// The document position at `point` in the text area.
  int _positionAt(Offset point) {
    final count = _ws.lineCount;
    var y = point.dy + _topOffset;
    var line = _topLine;
    if (y < 0) {
      // Above the view: walk up.
      while (y < 0 && line > 0) {
        line--;
        y += _painter(line).height;
      }
    } else {
      while (line < count - 1 && y >= _painter(line).height) {
        y -= _painter(line).height;
        line++;
      }
    }
    final p = _painter(line);
    final inside = Offset(
      point.dx - _gutterWidth + _scrollX,
      y.clamp(0, p.height - 1),
    );
    final offset = p.getPositionForOffset(inside).offset;
    return _ws.lineStart(line) + utf16ToChar(_text(line), offset);
  }

  /// Moves `rows` screen rows down (negative: up), aiming at the
  /// remembered column.
  void _vertical(int rows) {
    final count = _ws.lineCount;
    var (line, col) = _ws.cursorLineCol;
    final caret = _caretIn(line, col);
    _goalX ??= caret.dx;
    var p = _painter(line);
    final rowH = p.preferredLineHeight;
    var y = caret.dy + rowH / 2;
    for (var i = 0; i < rows.abs(); i++) {
      y += rows.sign * rowH;
      if (y < 0) {
        if (line == 0) {
          y = rowH / 2;
          break;
        }
        line--;
        p = _painter(line);
        // An image below the text is passed in one step.
        y = textHeightOf(p) - rowH / 2;
      } else if (y >= textHeightOf(p)) {
        if (line == count - 1) {
          y = textHeightOf(p) - rowH / 2;
          break;
        }
        line++;
        p = _painter(line);
        y = rowH / 2;
      }
    }
    final offset = p.getPositionForOffset(Offset(_goalX!, y)).offset;
    _ws.cursor = _ws.lineStart(line) + utf16ToChar(_text(line), offset);
  }

  // ------------------------------------------------------------ changes

  /// After an edit: the layout is stale and the status line may change.
  void _edited() {
    if (_search != null) {
      _searchLater(() {
        _search!.refresh(_ws, _query.text);
        setState(() {});
      });
    }
    _tabsChanged();
    _clearLayout();
    _goalX = null;
    _message = null;
    _revealCursor = true;
    setState(() {});
  }

  /// After a cursor move or a mark change.
  void _moved({bool keepGoal = false}) {
    if (!keepGoal) _goalX = null;
    _message = null;
    _revealCursor = true;
    setState(() {});
  }

  /// Starts or extends a Shift selection, or ends a temporary one.
  void _beforeMove(bool select) {
    if (select) {
      if (_ws.mark == null) {
        _ws.setMark(_ws.cursor);
        _temporaryMark = true;
      }
    } else if (_temporaryMark) {
      _ws.clearMark();
      _temporaryMark = false;
    }
  }

  /// Before an edit: a normal selection (a drag's, Shift's or the
  /// menu's, not the F8 mark) is replaced by `text`, empty deleting it.
  /// True if so; else, with an empty selection ended, the edit goes on as
  /// usual.
  ///
  /// A column selection takes the text on every line instead (an empty
  /// one, from a phone keyboard's Backspace, deletes there); Enter, or
  /// text it can't take, ends it and goes on as usual.
  bool _replaceSelection(String text) {
    if (_ws.hasBlock) {
      if (text.isEmpty) {
        _ws.blockBackspace();
        return true;
      }
      if (text != '\n' && _ws.blockInsert(text)) return true;
      _ws.clearBlock();
      return false;
    }
    if (!_temporaryMark) return false;
    _temporaryMark = false;
    if (_ws.replaceSelection(text)) return true;
    _ws.clearMark();
    return false;
  }

  void _say(String message) => setState(() => _message = message);

  /// View ▸ Language: the app changes at once; a message if it couldn't
  /// be saved.
  void _chooseLanguage(LanguageChoice choice, String lang) {
    final error = choice.choose(lang);
    if (error != null) _say(error);
  }

  /// Ctrl+S: saves a file that has a name; an untitled one goes to Save
  /// as.
  Future<void> _save() async {
    final path = _ws.tabPath(_ws.activeTab);
    if (path == null) {
      await _openSaveAs();
      return;
    }
    if (_ws.tabIsDocument(_ws.activeTab)) {
      if (_readOnlyDocuments.contains(_ws.tabId(_ws.activeTab))) {
        await _openSaveAs();
      } else {
        await _saveDocument();
      }
      return;
    }
    // A new file named .age (as from `aued notes.age`): the key or a
    // password, so it never lands unencrypted.
    if (_ws.asksHowToEncrypt(path, ownPath: true)) {
      await _saveEncrypted(path);
      _focusEditor();
      return;
    }
    try {
      _ws.save();
      _remember(_ws.tabPath(_ws.activeTab));
      _say(widget.tr('saved'));
    } on AuedFileException catch (e) {
      if (e.status == AuedStatus.unencodable) {
        if (await _askUtf8(e)) await _save();
        return;
      }
      _say(widget.tr('save-failed', {'error': _fileError(e)}));
    }
  }

  /// A save refused by `e` because the file's encoding can't hold a
  /// character: asks to save as UTF-8 instead, and switches the tab if
  /// so. True to save again.
  Future<bool> _askUtf8(AuedFileException e) async {
    final tr = widget.tr;
    final encoding = _ws.tabEncoding(_ws.activeTab);
    final yes = await askYesNo(
      context,
      tr,
      tr('save-utf8-question', {'char': e.message, 'encoding': encoding.label}),
    );
    if (!mounted) return false;
    if (!yes) {
      _say(tr('not-saved'));
      return false;
    }
    _ws.useUtf8();
    return true;
  }

  /// File ▸ Save as UTF-8: the tab is saved as UTF-8 from now on, and
  /// saved now.
  Future<void> _saveAsUtf8() async {
    final tab = _ws.activeTab;
    if (_ws.tabEncoding(tab) == TextEncoding.utf8) return;
    _ws.useUtf8();
    setState(() {});
    await _save();
    if (mounted && !_ws.isDirty && _ws.activeTab == tab) {
      _say(widget.tr('encoding-now-utf8', {'file': _ws.tabDisplayName(tab)}));
    }
  }

  /// The Save button: as Ctrl+S, over the file browser too, and back
  /// to the text after.
  Future<void> _saveButton() async {
    _closeBrowser();
    await _save();
    _focusEditor();
  }

  /// Save as: the platform's dialog while View ▸ System file dialogs is
  /// on, else the browser, both in the current file's folder (else the
  /// current folder, else home).
  Future<void> _openSaveAs() async {
    if (await _saveAsInPicker()) return;
    if (await _saveAsInDialog()) return;
    await _browseFrom(BrowserMode.save);
  }

  /// File ▸ Save encrypted…: Save as with the name ending in `.age` (added
  /// back if typed without it), always asking the key or a password, so
  /// it never saves the text unencrypted.
  Future<void> _openSaveEncrypted() async {
    if (await _saveAsInPicker(encrypt: true)) return;
    if (await _saveAsInDialog(encrypt: true)) return;
    await _browseFrom(BrowserMode.save, encrypt: true);
  }

  /// Whether the browser open now is Save encrypted's.
  bool _encrypting = false;

  /// What the browser open now is for, if it is for the key or an image.
  _BrowseTask? _browseTask;

  /// The name Save as offers: an untitled tab's name, else the file's;
  /// with `.age` added for Save encrypted.
  String? _offeredName({required bool encrypt}) {
    final name = _ws.tabDisplayName(_ws.activeTab);
    if (name.isEmpty) return null;
    return encrypt ? withAge(name) : name;
  }

  /// Ctrl+O: the platform's dialog (several files at once, each in a
  /// tab) or the browser in Open mode, in the current file's folder.
  Future<void> _openOpen() async {
    if (await _openInPicker()) return;
    if (await _openInDialog()) return;
    await _browseFrom(BrowserMode.open);
  }

  /// View ▸ System file dialogs (desktops): Open and Save as use the
  /// platform's own dialogs; off, the app's file browser. On at first,
  /// except over remote desktop, where the browser's large rows suit a
  /// finger better. Saved.
  late bool _systemDialogs =
      widget.preferences?.flag(
        _systemDialogsSetting,
        orElse: !widget.remoteSession,
      ) ??
      !widget.remoteSession;
  static const _systemDialogsSetting = 'system_file_dialogs';

  @visibleForTesting
  bool get systemFileDialogs => _systemDialogs;

  void _toggleSystemDialogs() {
    setState(() => _systemDialogs = !_systemDialogs);
    widget.preferences?.setFlag(_systemDialogsSetting, _systemDialogs);
  }

  /// The platform's dialogs, if there are any and they are wanted.
  FileDialogs? get _dialogs => _systemDialogs ? widget.fileDialogs : null;

  /// Opens the files picked in the platform's dialog. False if there is
  /// no dialog (or it failed), for the browser to be used instead.
  Future<bool> _openInDialog() async {
    final dialogs = _dialogs;
    if (dialogs == null) return false;
    final paths = await dialogs.open(
      folder: folderOf(_ws.tabPath(_ws.activeTab)),
      title: widget.tr('dialog-open-title'),
      allFiles: widget.tr('dialog-all-files'),
    );
    if (paths == null || !mounted) return paths != null;
    if (_browser != null) _closeBrowser();
    for (final path in paths) {
      _openFile(path);
    }
    _focusEditor();
    return true;
  }

  /// Saves the active tab where the platform's dialog says, which asked
  /// itself before replacing a file. False if there is no dialog (or it
  /// failed), for the browser to be used instead.
  Future<bool> _saveAsInDialog({bool encrypt = false}) async {
    final dialogs = _dialogs;
    if (dialogs == null) return false;
    final tr = widget.tr;
    final paths = await dialogs.save(
      folder: folderOf(_ws.tabPath(_ws.activeTab)),
      name: _offeredName(encrypt: encrypt) ?? '',
      title: tr(encrypt ? 'dialog-save-encrypted-title' : 'dialog-save-title'),
      allFiles: tr('dialog-all-files'),
    );
    if (paths == null || !mounted) return paths != null;
    if (_browser != null) _closeBrowser();
    if (paths.isNotEmpty) {
      final picked = paths.first;
      final path = encrypt ? withAge(picked) : picked;
      // The dialog asked about the name picked, not the one with `.age`.
      if (path != picked &&
          _ws.lib.pathKind(path) == PathKind.file &&
          !await askYesNo(
            context,
            tr,
            tr('confirm-overwrite', {'file': shortName(path)}),
          )) {
        if (mounted) _say(tr('not-saved'));
      } else if (mounted) {
        await _saveTo(path, encrypt: encrypt);
      }
    }
    _focusEditor();
    return true;
  }

  // ------------------------------------------------------------ picker

  /// Android: opens the documents picked in the system's picker, which
  /// needs no permission. False where there is none, for the browser.
  Future<bool> _openInPicker() async {
    final storage = widget.storage;
    if (storage == null) return false;
    final List<PickedDocument> docs;
    try {
      docs = await storage.openDocuments();
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      if (mounted) {
        _say(widget.tr('picker-read-failed', {'error': e.message ?? e.code}));
      }
      return true;
    }
    if (!mounted) return true;
    if (_browser != null) _closeBrowser();
    for (final doc in docs) {
      if (!mounted) return true;
      await _openDocument(doc);
    }
    if (mounted) _focusEditor();
    return true;
  }

  /// Opens a picked document in a tab, or switches to its tab; asks the
  /// password of one that has one, again after a wrong one.
  Future<bool> _openDocument(PickedDocument doc, {bool remember = true}) async {
    final tr = widget.tr;
    var password = '';
    var wrong = false;
    while (true) {
      try {
        _changeTabs(
          () => _ws.openDocument(
            doc.address,
            doc.name,
            doc.bytes,
            password: password,
          ),
        );
      } on AuedFileException catch (e) {
        final asks =
            e.status == AuedStatus.needsPassword ||
            e.status == AuedStatus.wrongPassword;
        if (!asks) {
          _say(openErrorMessage(tr, doc.name, e, keyPath: _ws.keyPath));
          return false;
        }
        final given = await askPassword(
          context,
          tr,
          doc.name,
          wrong: wrong || e.status == AuedStatus.wrongPassword,
          previous: password,
        );
        if (!mounted) return false;
        if (given == null) {
          _say(tr('not-opened'));
          return false;
        }
        password = given;
        wrong = true;
        continue;
      }
      if (remember) widget.recent?.addDocument(doc.address, doc.name);
      _say(tr('opened', {'file': doc.name}));
      return true;
    }
  }

  /// Documents the sender lets aued read only, by tab id: Ctrl+S on them
  /// goes to Save as, even unlocked.
  final Set<int> _readOnlyDocuments = {};

  /// What other apps sent (Open with, Share): documents in tabs (locked
  /// if they may not be written back), text in a new tab.
  Future<void> _receive(List<Incoming> items) async {
    final tr = widget.tr;
    for (final item in items) {
      if (!mounted) return;
      switch (item) {
        case IncomingDocument(:final document, :final writable, :final kept):
          final open = [
            for (var i = 0; i < _ws.tabCount; i++)
              if (_ws.tabPath(i) == document.address) i,
          ];
          if (!await _openDocument(document, remember: kept) || !mounted) {
            continue;
          }
          if (!writable && open.isEmpty) {
            final tab = _ws.activeTab;
            _readOnlyDocuments.add(_ws.tabId(tab));
            _ws.setTabReadOnly(tab, true);
            _say(tr('opened-read-only', {'file': document.name}));
          }
        case IncomingText(:final text):
          _changeTabs(_ws.newTab);
          _ws.insert(text);
          _say(tr('received-text'));
        case IncomingError(:final error):
          _say(tr('picker-read-failed', {'error': error}));
      }
    }
    if (mounted) {
      setState(() {});
      _focusEditor();
    }
  }

  /// Android: Save as (or Save encrypted) to a document made in the
  /// system's picker. False where there is none, for the browser.
  Future<bool> _saveAsInPicker({bool encrypt = false}) async {
    final storage = widget.storage;
    if (storage == null) return false;
    final tr = widget.tr;
    // Save encrypted asks how first, so nothing is made if cancelled.
    var how = encrypt
        ? await _askHow(
            _offeredName(encrypt: true) ?? withAge(tr('picker-new-name')),
          )
        : null;
    if (encrypt && how == null) return true;
    final NewDocument? made;
    try {
      made = await storage.createDocument(
        _offeredName(encrypt: encrypt) ??
            (encrypt ? withAge(tr('picker-new-name')) : tr('picker-new-name')),
      );
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      if (mounted) _say(tr('save-failed', {'error': e.message ?? e.code}));
      return true;
    }
    if (!mounted) return true;
    if (made == null) {
      _say(tr('not-saved'));
      return true;
    }
    if (_browser != null) _closeBrowser();
    // A name given in the picker ending in .age asks too.
    if (how == null && _ws.asksHowToEncrypt(made.name)) {
      how = await _askHow(made.name);
      if (!mounted) return true;
      if (how == null) {
        await storage.deleteDocument(made.address);
        return true;
      }
    }
    final saved = await _writeDocument(
      to: made,
      how: how?.$1 ?? DocumentSave.auto,
      password: how?.$2 ?? '',
    );
    if (!saved) await storage.deleteDocument(made.address);
    if (mounted) _focusEditor();
    return true;
  }

  /// Ctrl+S on a document: written through the system, as before (an
  /// unencrypted one named .age asks how, as a file does).
  Future<void> _saveDocument() async {
    final name = _ws.tabDisplayName(_ws.activeTab);
    var how = (DocumentSave.auto, '');
    if (_ws.asksHowToEncrypt(name, ownPath: true)) {
      final asked = await _askHow(name);
      if (asked == null || !mounted) return;
      how = asked;
    }
    await _writeDocument(how: how.$1, password: how.$2);
    if (mounted) _focusEditor();
  }

  /// Asks "the key or a password?" for `name`, and the password: null if
  /// cancelled (said on the status line).
  Future<(DocumentSave, String)?> _askHow(String name) async {
    final tr = widget.tr;
    final how = await askEncryption(context, tr, name);
    if (!mounted) return null;
    if (how == null) {
      _say(tr('not-saved'));
      return null;
    }
    if (how == EncryptWith.key) return (DocumentSave.key, '');
    final password = await askNewPassword(
      context,
      tr,
      name,
      rate: _ws.lib.passwordStrength,
    );
    if (!mounted) return null;
    if (password == null) {
      _say(tr('not-saved'));
      return null;
    }
    return (DocumentSave.password, password);
  }

  /// Saves the active tab as a document, to `to` (Save as) or its own:
  /// the core makes the bytes, the system writes them. Says how it went;
  /// whether it was saved.
  Future<bool> _writeDocument({
    NewDocument? to,
    DocumentSave how = DocumentSave.auto,
    String password = '',
  }) async {
    final tr = widget.tr;
    final storage = widget.storage!;
    final tab = _ws.activeTab;
    final address = to?.address ?? _ws.tabPath(tab)!;
    final name = to?.name ?? _ws.tabDisplayName(tab);
    final PreparedSave prepared;
    try {
      prepared = _ws.prepareSave(
        address: to?.address ?? '',
        name: to?.name ?? '',
        how: how,
        password: password,
      );
    } on AuedFileException catch (e) {
      if (e.status == AuedStatus.unencodable) {
        if (!await _askUtf8(e)) return false;
        return _writeDocument(to: to, how: how, password: password);
      }
      _say(tr('save-failed', {'error': _fileError(e)}));
      return false;
    }
    try {
      await storage.writeDocument(address, prepared.bytes);
    } on PlatformException catch (e) {
      _ws.dropSave(prepared.token);
      if (mounted) _say(tr('save-failed', {'error': e.message ?? e.code}));
      return false;
    }
    _ws.finishSave(prepared.token);
    // A copy of its own now: it may be written.
    if (to != null) {
      _readOnlyDocuments.remove(_ws.tabId(tab));
      widget.recent?.addDocument(to.address, to.name);
    }
    if (!mounted) return true;
    _say(switch ((prepared.keyMade, how)) {
      (true, _) => tr('key-created', {'file': name, 'path': _ws.keyPath!}),
      (_, DocumentSave.password) => tr('saved-with-password', {'file': name}),
      _ when to != null => tr('saved-as', {'file': name}),
      _ => tr('saved'),
    });
    if (prepared.keyMade) unawaited(_offerKeyBackup());
    return true;
  }

  Future<void> _browseFrom(
    BrowserMode mode, {
    bool encrypt = false,
    _BrowseTask? key,
  }) async {
    final (dir, note) = await _startFolder();
    _showBrowser(mode, dir, encrypt: encrypt, key: key);
    if (note != null && mounted && _browser != null) _say(note);
  }

  /// Whether the user was asked for storage access in this run already.
  bool _askedAccess = false;

  /// Where the browser starts: the current file's folder. Without one,
  /// on Android the shared storage, asking for access the first time it
  /// is missing; if refused, the app's own folder, with a note saying
  /// why. Elsewhere, empty: the library then picks the current folder,
  /// else home.
  Future<(String, String?)> _startFolder() async {
    final dir = folderOf(_ws.tabPath(_ws.activeTab));
    final storage = widget.storage;
    if (dir.isNotEmpty || storage == null) return (dir, null);
    var access = await storage.hasAccess();
    if (!access && !_askedAccess && mounted) {
      _askedAccess = true;
      final tr = widget.tr;
      if (await askYesNo(context, tr, tr('storage-access-question'))) {
        access = await storage.requestAccess();
      }
    }
    if (access) return (await storage.sharedFolder(), null);
    return (await storage.appFolder(), widget.tr('storage-app-folder-only'));
  }

  void _showBrowser(
    BrowserMode mode,
    String dir, {
    bool encrypt = false,
    _BrowseTask? key,
  }) {
    if (!mounted) return;
    final (browser, error) = _ws.lib.openBrowser(mode, dir);
    if (browser == null) {
      _onBrowserAction(error);
      return;
    }
    // An untitled tab with a name offers it as the file's; Save encrypted
    // offers the file's name too, with `.age`.
    final given = key == _BrowseTask.backUp
        ? keyBackupName
        : key == _BrowseTask.output
        ? _output?.name
        : encrypt
        ? _offeredName(encrypt: true)
        : _ws.tabName(_ws.activeTab);
    if (mode == BrowserMode.save && given != null) browser.setFilter(given);
    _browser?.dispose();
    // Another browser in place of a Save as a close waits on.
    _finishSaveAs();
    setState(() {
      _encrypting = encrypt && mode == BrowserMode.save;
      _browseTask = key;
      _browser = browser;
      _message = null;
    });
  }

  void _closeBrowser() {
    _browser?.dispose();
    setState(() {
      _browser = null;
      _encrypting = false;
      _browseTask = null;
    });
    _finishSaveAs();
    // The editor's focus node is back in the tree after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _onBrowserAction(BrowserAction action) {
    final tr = widget.tr;
    switch (action) {
      case BrowserSave(:final path) when _browseTask == _BrowseTask.backUp:
        final to = withAge(path);
        if (_ws.lib.pathKind(to) == PathKind.folder) {
          _say(tr('is-folder', {'name': shortName(to)}));
        } else {
          _closeBrowser();
          unawaited(_backUpKeyTo(to));
        }
      case BrowserSave(:final path) when _browseTask == _BrowseTask.output:
        final output = _output;
        if (_ws.lib.pathKind(path) == PathKind.folder) {
          _say(tr('is-folder', {'name': shortName(path)}));
        } else if (output != null) {
          _closeBrowser();
          unawaited(_writeOutTo(output, path));
        }
      case BrowserOpen(:final path) when _browseTask == _BrowseTask.restore:
        _closeBrowser();
        unawaited(_restoreKeyFrom(path));
      case BrowserOpen(:final path) when _browseTask == _BrowseTask.image:
        _closeBrowser();
        unawaited(_addImageFrom(path));
      case BrowserSave(:final path):
        final encrypt = _encrypting;
        final to = encrypt ? withAge(path) : path;
        switch (_ws.lib.pathKind(to)) {
          // Stay in the browser so another name can be picked.
          case PathKind.folder:
            _say(tr('is-folder', {'name': shortName(to)}));
          case PathKind.file:
            _confirmOverwrite(to, encrypt: encrypt);
          case PathKind.missing:
            _saveTo(to, encrypt: encrypt);
        }
      case BrowserFolderFailed(:final dir, :final error):
        _say(tr('folder-open-failed', {'dir': dir, 'error': error}));
      case BrowserNoSuchFolder(:final path):
        _say(tr('no-such-folder', {'path': path}));
      case BrowserOpen(:final path):
        _openFile(path);
      case BrowserNone():
        break;
    }
  }

  /// Saves the tab to `path`; `encrypt` (Save encrypted) always asks the
  /// key or a password.
  Future<void> _saveTo(String path, {bool encrypt = false}) async {
    if (encrypt || _ws.asksHowToEncrypt(path)) {
      if (await _saveEncrypted(path)) {
        if (mounted && _browser != null) _closeBrowser();
      } else if (mounted && _browser != null) {
        // Stay in the browser to pick another place or name.
        _fieldFocus.requestFocus();
      }
      return;
    }
    try {
      final keyMade = _ws.saveAs(path);
      _remember(path);
      _closeBrowser();
      final file = shortName(path);
      _say(
        keyMade
            ? widget.tr('key-created', {'file': file, 'path': _ws.keyPath!})
            : widget.tr('saved-as', {'file': file}),
      );
      if (keyMade) unawaited(_offerKeyBackup());
    } on AuedFileException catch (e) {
      if (e.status == AuedStatus.unencodable) {
        if (await _askUtf8(e)) {
          await _saveTo(path);
        } else if (mounted && _browser != null) {
          _fieldFocus.requestFocus();
        }
        return;
      }
      // Stay in the browser (if any) to pick another place.
      if (_browser != null) _fieldFocus.requestFocus();
      _say(widget.tr('save-failed', {'error': _fileError(e)}));
    }
  }

  /// Asks "the key or a password?" for a `.age` name and saves to `path`
  /// that way; says how it went. False if not saved (cancelled or
  /// failed).
  Future<bool> _saveEncrypted(String path) async {
    final tr = widget.tr;
    final file = shortName(path);
    // A plain file this tab came from stays on disk: say so after.
    final tab = _ws.activeTab;
    final before = _ws.tabPath(tab);
    final plain =
        before != null &&
        before != path &&
        !_ws.tabIsEncrypted(tab) &&
        _ws.lib.pathKind(before) == PathKind.file;
    final leftNote = plain
        ? tr('saved-encrypted-plain-left', {
            'file': file,
            'plain': shortName(before),
          })
        : null;
    final how = await askEncryption(context, tr, file);
    if (!mounted) return false;
    if (how == null) {
      _say(tr('not-saved'));
      return false;
    }
    try {
      if (how == EncryptWith.key) {
        // With the key even if the tab had a password.
        final keyMade = _ws.saveAsWithKey(path);
        _say(
          keyMade
              ? tr('key-created', {'file': file, 'path': _ws.keyPath!})
              : leftNote ?? tr('saved-as', {'file': file}),
        );
        if (keyMade) unawaited(_offerKeyBackup());
      } else {
        final password = await askNewPassword(
          context,
          tr,
          file,
          rate: _ws.lib.passwordStrength,
        );
        if (!mounted) return false;
        if (password == null) {
          _say(tr('not-saved'));
          return false;
        }
        _ws.saveAsWithPassword(path, password);
        _say(leftNote ?? tr('saved-with-password', {'file': file}));
      }
    } on AuedFileException catch (e) {
      _say(tr('save-failed', {'error': _fileError(e)}));
      return false;
    }
    _remember(path);
    setState(() {});
    return true;
  }

  // ------------------------------------------------------------ key

  /// Right after the key was made: says where, and offers a backup.
  Future<void> _offerKeyBackup() async {
    final path = _ws.keyPath;
    if (path == null || !mounted) return;
    if (await askBackUpNewKey(context, widget.tr, path) && mounted) {
      await _backUpKey();
    }
  }

  /// File ▸ Encryption key ▸ Back up key…: where to (the platform's
  /// dialog, else the browser), then a password for the copy.
  Future<void> _backUpKey() async {
    final tr = widget.tr;
    if (!_ws.hasKey) {
      _say(tr('key-none-yet'));
      return;
    }
    final dialogs = _dialogs;
    if (dialogs != null) {
      final paths = await dialogs.save(
        folder: folderOf(_ws.tabPath(_ws.activeTab)),
        name: keyBackupName,
        title: tr('dialog-key-backup-title'),
        allFiles: tr('dialog-all-files'),
      );
      if (paths != null) {
        if (!mounted) return;
        if (_browser != null) _closeBrowser();
        if (paths.isNotEmpty) {
          final to = withAge(paths.first);
          // The dialog asked about the name picked, not one with `.age`.
          await _backUpKeyTo(to, asked: to == paths.first);
        }
        return;
      }
    }
    await _browseFrom(BrowserMode.save, key: _BrowseTask.backUp);
  }

  /// Backs the key up to `to`, asking before replacing a file there
  /// (unless `asked`) and for the copy's password.
  Future<void> _backUpKeyTo(String to, {bool asked = false}) async {
    final tr = widget.tr;
    final file = shortName(to);
    if (!asked &&
        _ws.lib.pathKind(to) == PathKind.file &&
        !await askYesNo(context, tr, tr('confirm-overwrite', {'file': file}))) {
      if (mounted) _say(tr('not-saved'));
      return;
    }
    if (!mounted) return;
    final password = await askNewPassword(
      context,
      tr,
      file,
      rate: _ws.lib.passwordStrength,
    );
    if (!mounted) return;
    if (password == null) {
      _say(tr('not-saved'));
      return;
    }
    try {
      _ws.backUpKey(to, password);
      _say(tr('key-backed-up', {'file': file}));
    } on AuedFileException catch (e) {
      _say(tr('save-failed', {'error': _fileError(e)}));
    }
    _focusEditor();
  }

  // ------------------------------------------------------------ export

  /// The name the active tab is exported as: its own with `.html`.
  String _exportName() {
    final name = _ws.tabDisplayName(_ws.activeTab);
    return htmlName(name.isEmpty ? widget.tr('picker-new-name') : name);
  }

  /// File ▸ Export as HTML…: the text and its images in one page (see
  /// [Workspace.tabHtml]), written out as [_writeOut] does. An encrypted
  /// tab asks first, as the page is not encrypted.
  Future<void> _exportHtml() async {
    final tr = widget.tr;
    final tab = _ws.activeTab;
    final name = _exportName();
    if (_ws.tabIsEncrypted(tab) &&
        !await askYesNo(
          context,
          tr,
          tr('export-not-encrypted', {'file': name}),
        )) {
      if (mounted) _say(tr('not-exported'));
      return;
    }
    if (!mounted) return;
    final title = _ws.tabDisplayName(tab);
    await _writeOut(
      _Output(
        name: name,
        dialogTitle: 'dialog-export-title',
        bytes: () =>
            _ws.tabHtml(tab, title.isEmpty ? tr('picker-new-name') : title),
        doing: 'exporting',
        done: 'exported',
        notDone: 'not-exported',
        failed: 'export-failed',
      ),
    );
  }

  /// The file `output` is for, written where picked: the system's picker
  /// on Android, else the platform's dialog, else the browser.
  Future<void> _writeOut(_Output output) async {
    final tr = widget.tr;
    final storage = widget.storage;
    if (storage != null) {
      final NewDocument? made;
      try {
        made = await storage.createDocument(output.name);
      } on MissingPluginException {
        return;
      } on PlatformException catch (e) {
        if (mounted) {
          _say(tr(output.failed, {'error': e.message ?? e.code}));
        }
        return;
      }
      if (!mounted) return;
      if (made == null) {
        _say(tr(output.notDone));
        return;
      }
      await _writeOutWith(
        output,
        made.name,
        (bytes) => storage.writeDocument(made!.address, bytes),
      );
      return;
    }
    final dialogs = _dialogs;
    if (dialogs != null) {
      final paths = await dialogs.save(
        folder: folderOf(_ws.tabPath(_ws.activeTab)),
        name: output.name,
        title: tr(output.dialogTitle),
        allFiles: tr('dialog-all-files'),
      );
      if (paths != null) {
        if (!mounted) return;
        if (_browser != null) _closeBrowser();
        if (paths.isEmpty) {
          _say(tr(output.notDone));
        } else {
          // The dialog asked before replacing a file.
          await _writeOutTo(output, paths.first, asked: true);
        }
        return;
      }
    }
    _output = output;
    await _browseFrom(BrowserMode.save, key: _BrowseTask.output);
  }

  /// Writes `output` to the file `path`, asking before replacing one
  /// there (unless `asked`).
  Future<void> _writeOutTo(
    _Output output,
    String path, {
    bool asked = false,
  }) async {
    final tr = widget.tr;
    final file = shortName(path);
    if (!asked &&
        _ws.lib.pathKind(path) == PathKind.file &&
        !await askYesNo(context, tr, tr('confirm-overwrite', {'file': file}))) {
      if (mounted) _say(tr(output.notDone));
      return;
    }
    if (!mounted) return;
    await _writeOutWith(
      output,
      file,
      (bytes) => File(path).writeAsBytes(bytes),
    );
  }

  /// Makes `output`'s bytes and hands them to `write`; says how it went,
  /// `file` naming the result.
  Future<void> _writeOutWith(
    _Output output,
    String file,
    Future<void> Function(Uint8List bytes) write,
  ) async {
    final tr = widget.tr;
    _say(tr(output.doing, {'file': file}));
    try {
      final bytes = await output.bytes();
      if (bytes == null) return;
      await write(bytes);
    } on AuedFileException catch (e) {
      if (mounted) _say(tr(output.failed, {'error': _fileError(e)}));
      return;
    } on FileSystemException catch (e) {
      if (mounted) _say(tr(output.failed, {'error': e.message}));
      return;
    } on PlatformException catch (e) {
      if (mounted) _say(tr(output.failed, {'error': e.message ?? e.code}));
      return;
    }
    if (!mounted) return;
    _say(tr(output.done, {'file': file}));
    _focusEditor();
  }

  /// What the browser writes out, when it is open for [_writeOut].
  _Output? _output;

  // ------------------------------------------------------------ images

  /// The kinds of image that can be shown, by file extension.
  static const _imageKinds = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

  /// Whether the active tab can take an image now; if not, says why (an
  /// untitled one is to be saved first, and Save as opens for it; one to
  /// be encrypted is to be saved, which asks how).
  bool _readyForImages() {
    if (_blocked()) return false;
    final tr = widget.tr;
    switch (_ws.tabImagesRefused(_ws.activeTab)) {
      case null:
        return true;
      case AuedStatus.notSaved:
        _say(tr('image-save-first'));
        unawaited(_save());
      case _ when _ws.tabIsDocument(_ws.activeTab):
        _say(tr('image-not-a-file'));
      case _:
        _say(tr('image-save-first'));
        unawaited(_openSaveAs());
    }
    return false;
  }

  /// Edit ▸ Insert image…: picks an image file, copied beside the
  /// document, its line at the cursor.
  Future<void> _insertImage() async {
    if (!_readyForImages()) return;
    final tr = widget.tr;
    final dialogs = _dialogs;
    if (dialogs != null) {
      final paths = await dialogs.open(
        folder: folderOf(_ws.tabPath(_ws.activeTab)),
        title: tr('dialog-image-title'),
        allFiles: tr('dialog-all-files'),
      );
      if (paths != null) {
        if (!mounted) return;
        if (_browser != null) _closeBrowser();
        if (paths.isNotEmpty) await _addImageFrom(paths.first);
        return;
      }
    }
    await _browseFrom(BrowserMode.open, key: _BrowseTask.image);
  }

  /// Adds the image file at `path` to the document (see [_addImage]).
  Future<void> _addImageFrom(String path) async {
    final tr = widget.tr;
    final name = shortName(path);
    final dot = name.lastIndexOf('.');
    final kind = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
    if (!_imageKinds.contains(kind)) {
      _say(tr('image-not-supported', {'file': name}));
      _focusEditor();
      return;
    }
    final Uint8List bytes;
    try {
      bytes = await File(path).readAsBytes();
    } on FileSystemException catch (e) {
      if (mounted) _say(tr('image-failed', {'error': e.message}));
      return;
    }
    if (!mounted) return;
    _addImage(bytes, name);
    _focusEditor();
  }

  /// Saves an image's `bytes` beside the document as `name` and puts its
  /// line at the cursor.
  void _addImage(Uint8List bytes, String name) {
    if (!_readyForImages()) return;
    final tr = widget.tr;
    try {
      _ws.addImage(bytes, name);
    } on AuedFileException catch (e) {
      _say(tr('image-failed', {'error': _fileError(e)}));
      return;
    }
    _edited();
    _say(tr('image-added'));
  }

  /// The text of the line at document position `pos`, if it is an image
  /// line of a file on this device (whose image Copy image and Save image
  /// as… take); else null.
  String? _imageLineAt(int pos) {
    final text = _ws.lineText(_lineOf(pos));
    if (!text.contains('![')) return null;
    return _ws.tabImagePath(_ws.activeTab, text) == null ? null : text;
  }

  /// Copy image: the image of image line `line` on the system clipboard,
  /// decrypted if the tab is encrypted, to paste in other programs.
  Future<void> _copyImage(String line) async {
    final tr = widget.tr;
    final tab = _ws.activeTab;
    final path = _ws.tabImagePath(tab, line);
    if (path == null) return;
    final Uint8List? bytes;
    try {
      bytes = await _ws.tabImageBytes(tab, line);
    } on AuedFileException catch (e) {
      if (mounted) _say(tr('image-copy-failed', {'error': _fileError(e)}));
      return;
    }
    if (!mounted || bytes == null) return;
    final copied = await copyClipboardImage(bytes, imageType(path));
    if (!mounted) return;
    _say(tr(copied ? 'image-copied' : 'image-not-copied'));
    _focusEditor();
  }

  /// Save image as…: the image of image line `line` in a file of its own,
  /// named as it is beside the document (without `.age`), written out as
  /// [_writeOut] does. An encrypted tab asks first, as the copy is not
  /// encrypted.
  Future<void> _saveImage(String line) async {
    final tr = widget.tr;
    final tab = _ws.activeTab;
    final path = _ws.tabImagePath(tab, line);
    if (path == null) return;
    final name = withoutAge(shortName(path));
    if (_ws.tabIsEncrypted(tab) &&
        !await askYesNo(
          context,
          tr,
          tr('image-not-encrypted', {'file': name}),
        )) {
      if (mounted) _say(tr('image-not-saved'));
      return;
    }
    if (!mounted) return;
    await _writeOut(
      _Output(
        name: name,
        dialogTitle: 'dialog-save-image-title',
        bytes: () => _ws.tabImageBytes(tab, line),
        doing: 'image-saving',
        done: 'image-saved',
        notDone: 'image-not-saved',
        failed: 'image-save-failed',
      ),
    );
  }

  /// File ▸ Encryption key ▸ Restore key…: picks the backup (or a key
  /// file) and makes it the key.
  Future<void> _restoreKey() async {
    final tr = widget.tr;
    final dialogs = _dialogs;
    if (dialogs != null) {
      final paths = await dialogs.open(
        folder: folderOf(_ws.tabPath(_ws.activeTab)),
        title: tr('dialog-key-restore-title'),
        allFiles: tr('dialog-all-files'),
      );
      if (paths != null) {
        if (!mounted) return;
        if (_browser != null) _closeBrowser();
        if (paths.isNotEmpty) await _restoreKeyFrom(paths.first);
        return;
      }
    }
    await _browseFrom(BrowserMode.open, key: _BrowseTask.restore);
  }

  /// Restores the key in `path`: asks its password (again when wrong),
  /// and before replacing a different key; says how it went.
  Future<void> _restoreKeyFrom(String path) async {
    final tr = widget.tr;
    final file = shortName(path);
    String? password;
    var replace = false;
    while (mounted) {
      try {
        final done = _ws.restoreKey(path, password: password, replace: replace);
        _say(switch (done.result) {
          KeyRestored.installed => tr('key-restored'),
          KeyRestored.same => tr('key-same'),
          KeyRestored.replaced => tr('key-replaced', {
            'file': shortName(done.kept ?? ''),
          }),
        });
        _focusEditor();
        return;
      } on AuedFileException catch (e) {
        if (!mounted) return;
        switch (e.status) {
          case AuedStatus.needsPassword || AuedStatus.wrongPassword:
            password = await askPassword(
              context,
              tr,
              file,
              wrong: e.status == AuedStatus.wrongPassword,
              previous: password ?? '',
            );
            if (password == null) {
              if (mounted) _say(tr('key-not-restored'));
              return;
            }
          case AuedStatus.alreadyExists:
            if (!await askYesNo(context, tr, tr('key-replace-question'))) {
              if (mounted) _say(tr('key-not-restored'));
              return;
            }
            replace = true;
          case AuedStatus.badKey:
            _say(tr('key-not-a-key', {'file': file}));
            return;
          default:
            _say(tr('key-restore-failed', {'error': _fileError(e)}));
            return;
        }
      }
    }
  }

  /// File ▸ Encryption key ▸ Where is my key?
  /// File ▸ Settings folder…: the folder of the settings, the key and
  /// the unsaved changes, to open or copy.
  Future<void> _showSettingsFolder() async {
    final folder = folderOf(_ws.keyPath);
    if (folder.isEmpty) return;
    await showSettingsFolder(context, widget.tr, folder, onError: _say);
  }

  Future<void> _showKeyPlace() async {
    final path = _ws.keyPath;
    if (path == null) return;
    await showKeyPlace(context, widget.tr, path, exists: _ws.hasKey);
    _focusEditor();
  }

  String _fileError(AuedFileException e) =>
      fileErrorText(widget.tr, e, keyPath: _ws.keyPath);

  /// Asks before replacing a file: yes saves, no goes back to the
  /// browser to pick another name.
  Future<void> _confirmOverwrite(String path, {bool encrypt = false}) async {
    final yes = await askYesNo(
      context,
      widget.tr,
      widget.tr('confirm-overwrite', {'file': shortName(path)}),
    );
    if (!mounted || _browser == null) return;
    if (yes) {
      _saveTo(path, encrypt: encrypt);
    } else {
      _fieldFocus.requestFocus();
    }
  }

  // ------------------------------------------------------------ copy

  bool get _readOnly => _ws.tabReadOnly(_ws.activeTab);

  /// True, with a hint, if the active tab is locked against edits.
  // ------------------------------------------------------------ commands
  // Shared by the keys and the edit panel.

  /// A cursor motion; `select` (Shift) starts or extends a selection.
  void _move(Motion motion, {bool select = false}) {
    if (_ws.hasBlock && !select) {
      // A column selection grows a character sideways (a column past a
      // line's end); other moves take its corner along.
      switch (motion) {
        case Motion.left:
          _ws.moveBlockHead(BlockMove.left);
        case Motion.right:
          _ws.moveBlockHead(BlockMove.right);
        default:
          _ws.move(motion);
          _ws.blockFollowCursor();
      }
      _moved();
      return;
    }
    if (select) _ws.clearBlock();
    _beforeMove(select);
    _ws.move(motion);
    _moved();
  }

  /// Up or down by screen rows, keeping the column.
  void _moveRows(int rows, {bool select = false}) {
    if (_ws.hasBlock && !select) {
      // A line at a time, keeping the block's column; a page takes its
      // corner along.
      if (rows.abs() == 1) {
        _ws.moveBlockHead(rows < 0 ? BlockMove.up : BlockMove.down);
      } else {
        _vertical(rows);
        _ws.blockFollowCursor();
      }
      _moved();
      return;
    }
    if (select) _ws.clearBlock();
    _beforeMove(select);
    _vertical(rows);
    _moved(keepGoal: true);
  }

  /// Ctrl+B, the panel's or the menu's Column select: starts a column
  /// selection at the cursor, or ends the one there is.
  void _toggleBlock() {
    _temporaryMark = false;
    _ws.toggleBlock();
    _moved();
  }

  /// The (line, screen column) under `point`, for Alt+drag: past the end
  /// of a line, the columns beyond it count too.
  (int, int) _lineColAt(Offset point) {
    final pos = _positionAt(point);
    var (line, col) = _ws.screenLineCol(pos);
    final length = _text(line).runes.length;
    if (pos == _ws.lineStart(line) + length) {
      final end = _caretIn(line, length).dx;
      final x = point.dx - _gutterWidth + _scrollX;
      if (x > end) col += ((x - end) / _cellWidth).round();
    }
    return (line, col);
  }

  /// PgUp (-1) and PgDn (1): the view and the cursor move a screen.
  void _page(int direction, {bool select = false}) {
    final rows = math.max(1, (_height / _rowHeight(_topLine)).floor() - 1);
    _scrollBy(direction * rows * _rowHeight(_topLine));
    _moveRows(direction * rows, select: select);
  }

  void _deleteBackward() {
    if (_blocked()) return;
    if (_ws.hasBlock) {
      _ws.blockBackspace();
    } else if (!_replaceSelection('')) {
      _ws.deleteBackward();
    }
    _edited();
  }

  void _deleteForward() {
    if (_blocked()) return;
    if (_ws.hasBlock) {
      _ws.blockDeleteForward();
    } else if (!_replaceSelection('')) {
      _ws.deleteForward();
    }
    _edited();
  }

  /// Ctrl+C: the column selection, or from the mark (or the selection) to
  /// the cursor; with neither, the cursor's word, as Copy word.
  void _copySelection() {
    if (!_ws.hasBlock && _ws.mark == null) {
      final word = _ws.copyWord();
      if (word == null) return _say(widget.tr('no-word'));
      return _copy(word, 'copied-word', 'no-word', said: _wordSaid(word));
    }
    if (_ws.hasBlock) {
      final text = _ws.blockText;
      _ws.clearBlock();
      _copy(text, 'copied', 'nothing-marked');
      return;
    }
    _copy(_ws.selectedText, 'copied', 'nothing-marked', clearMark: true);
  }

  /// Alt+W: the current or next word.
  void _copyWord() => _copy(_ws.copyWord(), 'copied-word', 'no-word');

  /// The word at `pos`, as the context menu's Copy word: from its start,
  /// since at a word's end Alt+W takes the next one.
  void _copyWordAt(int pos) {
    final range = _ws.wordRangeAt(pos);
    if (range == null) return _copyWord();
    final cursor = _ws.cursor;
    _ws.cursor = range.$1;
    final text = _ws.copyWord();
    _ws.cursor = cursor;
    _copy(text, 'copied-word', 'no-word');
  }

  /// Alt+L, Alt+↑ and Alt+↓: the current (0), previous (-1) or next (1)
  /// line.
  void _copyLine(int offset) => switch (offset) {
    0 => _copy(_ws.copyLine(0), 'copied-line', 'no-word'),
    < 0 => _copy(_ws.copyLine(-1), 'copied-previous-line', 'no-previous-line'),
    _ => _copy(_ws.copyLine(1), 'copied-next-line', 'no-next-line'),
  };

  // ------------------------------------------------------------ panel

  /// The menu's Edit panel: shows or hides the panel's button, saved.
  void _toggleEditPanel() {
    setState(() {
      _panelShown = !_panelShown;
      _panelOpen = false;
    });
    widget.preferences?.setFlag(_panelSetting, _panelShown);
    widget.preferences?.setFlag(_panelOpenSetting, false);
  }

  // ------------------------------------------------------------ key bar

  // ------------------------------------------------------------ split views

  Axis? _savedSplit() => switch (widget.preferences?[_splitSetting]) {
    'right' => Axis.horizontal,
    'down' => Axis.vertical,
    _ => null,
  };

  double _savedSplitRatio() {
    final value = double.tryParse(
      widget.preferences?[_splitRatioSetting] ?? '',
    );
    return value != null && value > 0.1 && value < 0.9 ? value : 0.5;
  }

  /// Whether the window shows more than one group.
  bool get _split => _ws.viewCount > 1;

  /// The tabs of the group being edited, as indices, in the tab order.
  List<int> get _myTabs => _ws.groupTabs(_ws.focusedView);

  /// The views as they were last time, with their files if Reopen files
  /// at start is on; else, from older settings, a split in two.
  /// The views saved last time, if any.
  SavedLayout? _savedLayout() => SavedLayout.decode(
    widget.preferences?[_layoutSetting],
    maxColumns: _ws.maxGroupColumns,
    maxRows: _ws.maxGroupRows,
  );

  /// The views as they were last time; documents in them open from
  /// `documents`, read before.
  void _restoreLayout([Map<String, PickedDocument> documents = const {}]) {
    _layoutSaved = widget.preferences?[_layoutSetting];
    final layout = _savedLayout();
    // A phone splits in two, one above the other, at most.
    final fits =
        layout != null &&
        (!touchPlatform ||
            layout.columns.length == 1 && layout.columns.first <= 2);
    if (fits) {
      final failed = restoreLayout(
        _ws,
        layout,
        reopen: _reopenFiles,
        documents: documents,
      );
      _columnShares = [...layout.widths];
      for (var c = 0; c < layout.heights.length; c++) {
        _rowShares[c] = [...layout.heights[c]];
      }
      if (failed > 0) {
        _message ??= widget.tr('reopen-failed', {'count': '$failed'});
      }
      return;
    }
    final split = _savedSplit();
    if (split != null && _ws.viewCount == 1) {
      _ws.splitGroup(below: split == Axis.vertical || touchPlatform);
    }
  }

  /// After a frame that changed the views (their tabs, sizes, the one
  /// being edited), keeps them for next time. Nothing is written for one
  /// view with no files, until something else was.
  void _keepLayout() {
    if (widget.preferences == null ||
        _layoutPending ||
        _resizing ||
        _restoring) {
      return;
    }
    _layoutPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutPending = false;
      if (!mounted || _resizing) return;
      _writeLayout();
    });
  }

  /// Saves the views for next time, if they changed.
  void _writeLayout() {
    if (widget.preferences == null || _restoring) return;
    final columns = _ws.groupColumns;
    final heights = [
      for (var c = 0; c < columns.length; c++) _fit(_rowShares[c], columns[c]),
    ];
    final widths = _fit(_columnShares, columns.length);
    final summary = [
      columns,
      widths,
      heights,
      _ws.focusedView,
      for (var g = 0; g < _ws.viewCount; g++) ...[
        _ws.viewTab(g),
        for (final i in _ws.groupTabs(g))
          '${_ws.tabId(i)} ${_ws.tabPath(i)} ${_ws.tabIsDirty(i)}',
      ],
    ].toString();
    if (summary == _layoutSummary) return;
    _layoutSummary = summary;
    final layout = SavedLayout.of(_ws, widths, heights);
    final text = layout.encode();
    if (text == _layoutSaved) return;
    if (_layoutSaved == null &&
        columns.length == 1 &&
        columns.first == 1 &&
        layout.views.first.files.isEmpty) {
      return;
    }
    _layoutSaved = text;
    widget.preferences?[_layoutSetting] = text;
  }

  /// Whether a new group fits to the right of the one being edited
  /// (desktops only), or below it (on a phone, only a second one).
  bool get _canSplitRight =>
      !touchPlatform && _ws.groupColumns.length < _ws.maxGroupColumns;

  bool get _canSplitDown {
    if (touchPlatform) return !_split;
    final (column, _) = _ws.groupPlace(_ws.focusedView)!;
    return _ws.groupColumns[column] < _ws.maxGroupRows;
  }

  /// View ▸ Split right or Split down: a new group on this tab, from the
  /// same place, which takes the focus; the group it came from stays
  /// where it was.
  void _splitGroup({required bool below}) {
    if (_preedit.isNotEmpty) _commitIme();
    if (!(below ? _canSplitDown : _canSplitRight)) return;
    final left = _ws.groupId(_ws.focusedView)!;
    final scroll = _ViewScroll(
      _ws.tabId(_ws.activeTab),
      _topLine,
      _topOffset,
      _scrollX,
    );
    var split = false;
    _keepZooms(() => split = _ws.splitGroup(below: below));
    if (!split) return;
    _scrolls[left] = scroll;
    setState(() {});
    _focusEditor();
  }

  /// View ▸ Unsplit: back to one group, the one being edited, which
  /// takes every tab.
  void _unsplit() {
    if (!_split) return;
    _ws.unsplit();
    _scrolls.clear();
    setState(() {});
    _focusEditor();
  }

  /// Ctrl+\: on a desktop, a new group to the right; on a phone, split
  /// (one above the other) or unsplit.
  void _ctrlBackslash() {
    if (!touchPlatform) {
      _splitGroup(below: false);
    } else if (_split) {
      _unsplit();
    } else {
      _splitGroup(below: true);
    }
  }

  /// Edits in group `view` (a tap on it, F6), its cursor at `at` if
  /// given.
  void _focusView(int view, {int? at}) {
    if (view == _ws.focusedView || view >= _ws.viewCount) return;
    _closeBrowser();
    _changeTabs(() => _ws.focusView(view));
    if (at != null) {
      _beforeMove(false);
      _ws.clearBlock();
      _ws.cursor = at;
      _moved();
    }
  }

  /// F6 and Shift+F6: the next or the previous group, round.
  void _nextView(int delta) {
    final count = _ws.viewCount;
    if (count > 1) _focusView((_ws.focusedView + delta) % count);
  }

  /// A tab's "Open in other view": shows it in the next group, splitting
  /// first if there is one group, and edits there.
  void _openInOtherView(int index) {
    final id = _ws.tabId(index);
    if (_split) {
      _nextView(1);
    } else {
      _splitGroup(below: touchPlatform);
    }
    final now = _ws.tabIndexOf(id);
    if (now != null) _switchTab(now);
  }

  /// Shows the tab at `index` where it is: in the group being edited if
  /// that holds it, else in the first group that does.
  void _reveal(int index) {
    if (!_myTabs.contains(index)) {
      for (var g = 0; g < _ws.viewCount; g++) {
        if (_ws.groupTabs(g).contains(index)) {
          _focusView(g);
          break;
        }
      }
    }
    _switchTab(index);
  }

  /// The groups: columns side by side, each with groups one above the
  /// other, and a line to drag between each two.
  Widget _grid(FileBrowser? browser) {
    final columns = _ws.groupColumns;
    final ids = [for (var g = 0; g < _ws.viewCount; g++) _ws.groupId(g)];
    _scrolls.removeWhere((id, _) => !ids.contains(id));
    _groupKeys.removeWhere((id, _) => !ids.contains(id));
    _rowShares.removeWhere((column, _) => column >= columns.length);
    _columnShares = _fit(_columnShares, columns.length);
    final cells = <Widget>[];
    var first = 0;
    for (var c = 0; c < columns.length; c++) {
      final shares = _rowShares[c] = _fit(_rowShares[c], columns[c]);
      cells.add(
        _lineUp(Axis.vertical, [
          for (var r = 0; r < columns[c]; r++) _group(first + r, browser),
        ], shares),
      );
      first += columns[c];
    }
    return _lineUp(Axis.horizontal, cells, _columnShares);
  }

  /// `shares` if there are `count`, else even ones (two as saved).
  List<double> _fit(List<double>? shares, int count) {
    if (shares != null && shares.length == count) return shares;
    if (count == 2) return [_splitRatio, 1 - _splitRatio];
    return List.filled(count, 1 / count);
  }

  /// `children` side by side (horizontal) or one above the other, each
  /// taking its share of the room, with a line between each two that
  /// drags to share it out again (a double click evens out the two).
  Widget _lineUp(Axis axis, List<Widget> children, List<double> shares) {
    if (children.length == 1) return children.single;
    final across = axis == Axis.horizontal;
    return LayoutBuilder(
      builder: (context, constraints) {
        final n = children.length;
        const grip = 8.0;
        const least = 48.0;
        final total = across ? constraints.maxWidth : constraints.maxHeight;
        final room = math.max(total - grip * (n - 1), 0.0);
        final line = Theme.of(context).colorScheme.outlineVariant;
        Widget divider(int i) => MouseRegion(
          cursor: across
              ? SystemMouseCursors.resizeColumn
              : SystemMouseCursors.resizeRow,
          child: GestureDetector(
            key: const Key('split-divider'),
            behavior: HitTestBehavior.opaque,
            // The line follows the pointer.
            onPanUpdate: (d) => setState(() {
              _resizing = true;
              final box = context.findRenderObject() as RenderBox?;
              if (room <= 0 || box == null) return;
              final at = box.globalToLocal(d.globalPosition);
              var start = 0.0;
              for (var k = 0; k < i; k++) {
                start += shares[k] * room + grip;
              }
              final pair = (shares[i] + shares[i + 1]) * room;
              final keep = math.min(least, pair / 2);
              final size = ((across ? at.dx : at.dy) - start - grip / 2).clamp(
                keep,
                pair - keep,
              );
              shares[i] = size / room;
              shares[i + 1] = pair / room - shares[i];
            }),
            onPanEnd: (_) => setState(() => _resizing = false),
            onDoubleTap: () => setState(() {
              final half = (shares[i] + shares[i + 1]) / 2;
              shares[i] = half;
              shares[i + 1] = half;
            }),
            child: SizedBox(
              width: across ? grip : null,
              height: across ? null : grip,
              child: Center(
                child: Container(
                  width: across ? 1 : null,
                  height: across ? null : 1,
                  color: line,
                ),
              ),
            ),
          ),
        );
        return Flex(
          direction: axis,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < n; i++) ...[
              if (i > 0) divider(i - 1),
              if (i < n - 1)
                SizedBox(
                  width: across ? shares[i] * room : null,
                  height: across ? null : shares[i] * room,
                  child: children[i],
                )
              else
                Expanded(child: children[i]),
            ],
          ],
        );
      },
    );
  }

  /// Group `view`: its own tab strip over its text. The focused group
  /// shows the editor (or the file browser); the others are drawn from
  /// where they are scrolled, and a tap on one edits there.
  Widget _group(int view, FileBrowser? browser) {
    final id = _ws.groupId(view)!;
    final focused = view == _ws.focusedView;
    final tabs = _ws.groupTabs(view);
    final shown = _ws.viewTab(view) ?? 0;
    // Acting on another group's strip edits there first.
    void inGroup(void Function() action) {
      _focusView(view);
      action();
    }

    final strip = TabStrip(
      key: ValueKey('tab-strip-$id'),
      tabs: [for (final i in tabs) _tabInfo(i)],
      active: tabs.indexOf(shown),
      focused: focused || !_split,
      tr: widget.tr,
      onSelect: (at) => inGroup(() => _switchTab(tabs[at])),
      onClose: (at) => inGroup(() => _closeTab(tabs[at])),
      onMove: (from, to) => _moveTab(tabs[from], tabs[to]),
      onNew: () => inGroup(_newTab),
      onOpen: () => inGroup(_openOpen),
      onSave: () => inGroup(_saveButton),
      // Greyed out with nothing to undo or redo, or a locked tab.
      onUndo: _ws.tabCanUndo(shown) && !_ws.tabReadOnly(shown)
          ? () => inGroup(_undo)
          : null,
      onRedo: _ws.tabCanRedo(shown) && !_ws.tabReadOnly(shown)
          ? () => inGroup(_redo)
          : null,
      onList: () => inGroup(_openFiles),
      onMenu: (at, position) => inGroup(() => _showTabMenu(tabs[at], position)),
      onRename: (at) => inGroup(() => _renameTab(tabs[at])),
      onDropOutside: _split
          ? (at, position) => _dropTab(view, tabs[at], position)
          : null,
      // A phone has the menus behind ⋮, on the top strip.
      trailing: touchPlatform && view == 0
          ? AppMenuButton(
              groups: _menuGroups,
              where: _menuWhere,
              onOpening: _menuOpening,
              onClosed: _menuClosed,
            )
          : null,
    );
    final Widget area;
    if (!focused) {
      final tab = _ws.tabId(shown);
      var scroll = _scrolls[id];
      if (scroll == null || scroll.tabId != tab) {
        scroll = _scrolls[id] = _ViewScroll(tab);
      }
      // Drawn at its own tab's zoom.
      final style = _styleAt(_zoomIn(id, tab)).copyWith(color: _style.color);
      area = _OtherView(
        key: const Key('other-view'),
        ws: _ws,
        view: view,
        scroll: scroll,
        style: style,
        colors: _colors,
        wrap: _wrap,
        gutter: (lines) => _gutterFor(lines, style),
        numberStyle: _numberStyleOf(style),
        numbers: _lineNumbers,
        numberGap: _numberGap,
        // The same tab shows what the editor highlights.
        selectionMatches: shown == _ws.activeTab ? _selectionMatches : const [],
        onActivate: (at) => _focusView(view, at: at),
        imageOf: (text) => _imageIn(shown, text),
      );
    } else if (browser != null) {
      area = BrowserPanel(
        key: ObjectKey(browser),
        browser: browser,
        tr: widget.tr,
        fieldFocus: _fieldFocus,
        onAction: _onBrowserAction,
        onCancel: _closeBrowser,
      );
    } else {
      area = KeyedSubtree(key: _editorKey, child: _area());
    }
    return KeyedSubtree(
      key: _groupKeys.putIfAbsent(id, GlobalKey.new),
      child: Column(
        key: ValueKey('group-$id'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          strip,
          Expanded(child: area),
        ],
      ),
    );
  }

  /// View ▸ Key bar: shows or hides it, saved.
  void _toggleKeyBar() {
    setState(() => _keyBarShown = !_keyBarShown);
    widget.preferences?.setFlag(_keyBarSetting, _keyBarShown);
  }

  /// A key of the bar, with its sticky modifiers, as the keyboard's.
  void _barKey(LogicalKeyboardKey key) => runKey(
    KeyPress(
      key,
      ctrl: _barCtrl != Sticky.off,
      shift: _barShift != Sticky.off,
      alt: _barAlt != Sticky.off,
    ),
  );

  /// After a key: the modifiers on for one key turn off.
  void _barRelease() {
    Sticky spent(Sticky s) => s == Sticky.once ? Sticky.off : s;
    setState(() {
      _barCtrl = spent(_barCtrl);
      _barAlt = spent(_barAlt);
      _barShift = spent(_barShift);
    });
  }

  /// A tap turns a modifier on for the next key, or off.
  static Sticky _tapped(Sticky s) => s == Sticky.off ? Sticky.once : Sticky.off;

  /// Whether a letter typed now is a command (Ctrl or Alt is on).
  bool get _barCommand => _barCtrl != Sticky.off || _barAlt != Sticky.off;

  /// Whether the phone's keyboard is up. The window's own inset: the
  /// Scaffold takes it out of what the editor's MediaQuery says.
  bool get _keyboardUp => View.of(context).viewInsets.bottom > 0;

  /// The bar's ⌨: hides the phone's keyboard, or brings it back.
  void _toggleKeyboard() {
    if (_keyboardUp) {
      _hideKeyboard();
    } else {
      _showKeyboard();
    }
  }

  /// Puts the phone's keyboard away (⌨, or Hide keyboard in the
  /// long-press menu); the text keeps the focus.
  void _hideKeyboard() =>
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');

  /// Brings up the phone's keyboard (⌨, or Show keyboard in the
  /// long-press menu).
  void _showKeyboard() {
    _focus.requestFocus();
    _openInput();
    _input?.show();
  }

  /// View ▸ Keyboard on tap (phones): whether a tap on the text brings
  /// up the keyboard, or only ⌨ and Show keyboard do; saved.
  late bool _tapKeyboard =
      widget.preferences?.flag(_tapKeyboardSetting, orElse: true) ?? true;
  static const _tapKeyboardSetting = 'keyboard_on_tap';

  @visibleForTesting
  bool get keyboardOnTap => _tapKeyboard;

  void _toggleTapKeyboard() {
    setState(() => _tapKeyboard = !_tapKeyboard);
    widget.preferences?.setFlag(_tapKeyboardSetting, _tapKeyboard);
  }

  /// View ▸ Keyboard suggestions (phones): the keyboard's suggestions,
  /// corrections, spelling and grammar checks and voice typing; saved.
  /// Off, it is asked not to change what is typed (for code, say).
  late bool _suggestions =
      widget.preferences?.flag(_suggestionsSetting, orElse: true) ?? true;
  static const _suggestionsSetting = 'keyboard_suggestions';

  @visibleForTesting
  bool get keyboardSuggestions => _suggestions;

  void _toggleSuggestions() {
    if (_preedit.isNotEmpty) _commitIme();
    setState(() => _suggestions = !_suggestions);
    widget.preferences?.setFlag(_suggestionsSetting, _suggestions);
    // The keyboard reads these when it connects: connect again, keeping
    // it up if it is.
    final input = _input;
    if (input == null) return;
    final up = _keyboardUp;
    input.close();
    _input = null;
    _composingInDoc = false;
    if (_focus.hasFocus) _openInput(show: up);
  }

  /// Whether a tap (or the focus coming back) brings up the keyboard:
  /// always on a desktop; on a phone if the setting says so, and never in
  /// a locked tab, where typing is blocked anyway.
  bool get _keyboardOnTap => !touchPlatform || (_tapKeyboard && !_readOnly);

  /// The bar's panel button: opens the edit panel (turning it on if it
  /// was off), or folds it.
  void _barPanel() {
    if (!_panelShown) {
      setState(() => _panelShown = true);
      widget.preferences?.setFlag(_panelSetting, true);
      _setPanelOpen(true);
    } else {
      _setPanelOpen(!_panelOpen);
    }
  }

  List<List<BarKey>> _keyBarRows() {
    final keyboardUp = _keyboardUp;
    BarKey key(String id, LogicalKeyboardKey k, {IconData? icon}) =>
        BarKey(id, () => _barKey(k), icon: icon, repeat: true);
    return [
      [
        BarKey('keybar-esc', () => _barKey(LogicalKeyboardKey.escape)),
        BarKey(
          'keybar-ctrl',
          () => setState(() => _barCtrl = _tapped(_barCtrl)),
          sticky: _barCtrl,
          onLock: () => setState(() => _barCtrl = Sticky.locked),
        ),
        BarKey(
          'keybar-alt',
          () => setState(() => _barAlt = _tapped(_barAlt)),
          sticky: _barAlt,
          onLock: () => setState(() => _barAlt = Sticky.locked),
        ),
        BarKey(
          'keybar-shift',
          () => setState(() => _barShift = _tapped(_barShift)),
          sticky: _barShift,
          onLock: () => setState(() => _barShift = Sticky.locked),
        ),
        key('keybar-home', LogicalKeyboardKey.home),
        key('keybar-up', LogicalKeyboardKey.arrowUp, icon: Icons.arrow_upward),
        key('keybar-end', LogicalKeyboardKey.end),
        key('keybar-pgup', LogicalKeyboardKey.pageUp),
      ],
      [
        BarKey('menu-edit-panel', _barPanel, icon: Icons.touch_app_outlined),
        BarKey('context-undo', _undo, icon: Icons.undo),
        BarKey('context-paste', _paste, icon: Icons.content_paste),
        key(
          'keybar-left',
          LogicalKeyboardKey.arrowLeft,
          icon: Icons.arrow_back,
        ),
        key(
          'keybar-down',
          LogicalKeyboardKey.arrowDown,
          icon: Icons.arrow_downward,
        ),
        key(
          'keybar-right',
          LogicalKeyboardKey.arrowRight,
          icon: Icons.arrow_forward,
        ),
        key('keybar-pgdn', LogicalKeyboardKey.pageDown),
        BarKey(
          'keybar-keyboard',
          _toggleKeyboard,
          icon: keyboardUp ? Icons.keyboard_hide_outlined : Icons.keyboard,
        ),
      ],
    ];
  }

  /// Opens or folds the panel, kept for the next start.
  void _setPanelOpen(bool open) {
    setState(() => _panelOpen = open);
    widget.preferences?.setFlag(_panelOpenSetting, open);
  }

  /// Where the panel was dragged to, saved as `left,top` in the text
  /// area; it is kept inside it when shown.
  Offset? _savedPanelAt() {
    final parts = (widget.preferences?[_panelAtSetting] ?? '').split(',');
    if (parts.length != 2) return null;
    final x = double.tryParse(parts[0]);
    final y = double.tryParse(parts[1]);
    if (x == null || y == null || x < 0 || y < 0) return null;
    return Offset(x, y);
  }

  void _savePanelAt() {
    final at = _panelAt;
    widget.preferences?[_panelAtSetting] = at == null
        ? ''
        : '${at.dx.round()},${at.dy.round()}';
  }

  /// A double tap on the panel's grip: back to the start place.
  void _resetPanelAt() {
    setState(() => _panelAt = null);
    _savePanelAt();
  }

  /// The panel's buttons, as the keys and the context menu do it.
  List<PanelSection> _panelSections() {
    final editable = !_readOnly;
    final selected = _canCopy;
    final hasText = _ws.lengthChars > 0;
    final imageLine = _imageLineAt(_ws.cursor);
    return [
      (
        'panel-move',
        [
          PanelAction(
            'panel-left',
            Icons.arrow_back,
            () => _move(Motion.left),
            repeat: true,
          ),
          PanelAction(
            'panel-right',
            Icons.arrow_forward,
            () => _move(Motion.right),
            repeat: true,
          ),
          PanelAction(
            'panel-up',
            Icons.arrow_upward,
            () => _moveRows(-1),
            repeat: true,
          ),
          PanelAction(
            'panel-down',
            Icons.arrow_downward,
            () => _moveRows(1),
            repeat: true,
          ),
          PanelAction(
            'panel-word-left',
            Icons.keyboard_double_arrow_left,
            () => _move(Motion.wordLeft),
            repeat: true,
          ),
          PanelAction(
            'panel-word-right',
            Icons.keyboard_double_arrow_right,
            () => _move(Motion.wordRight),
            repeat: true,
          ),
          PanelAction(
            'panel-page-up',
            Icons.keyboard_double_arrow_up,
            () => _page(-1),
            repeat: true,
          ),
          PanelAction(
            'panel-page-down',
            Icons.keyboard_double_arrow_down,
            () => _page(1),
            repeat: true,
          ),
          PanelAction(
            'panel-line-start',
            Icons.first_page,
            () => _move(Motion.lineStart),
          ),
          PanelAction(
            'panel-line-middle',
            Icons.format_align_center,
            () => _move(Motion.lineMiddle),
          ),
          PanelAction(
            'panel-line-end',
            Icons.last_page,
            () => _move(Motion.lineEnd),
          ),
          PanelAction('panel-goto', Icons.numbers, _goToLine),
          PanelAction(
            'panel-document-start',
            Icons.vertical_align_top,
            () => _move(Motion.documentStart),
          ),
          PanelAction(
            'panel-document-end',
            Icons.vertical_align_bottom,
            () => _move(Motion.documentEnd),
          ),
        ],
      ),
      (
        'panel-select',
        [
          PanelAction(
            'panel-mark',
            Icons.flag_outlined,
            _toggleMark,
            on: _ws.mark != null && !_temporaryMark,
          ),
          PanelAction(
            'context-column-select',
            Icons.view_week_outlined,
            hasText ? _toggleBlock : null,
            on: _ws.hasBlock,
          ),
          PanelAction(
            'context-select-word',
            Icons.text_fields,
            _ws.wordRangeAt(_ws.cursor) == null
                ? null
                : () => _selectWith(_ws.selectWord),
          ),
          PanelAction(
            'context-select-line',
            Icons.short_text,
            hasText ? () => _selectWith(_ws.selectLine) : null,
          ),
          PanelAction(
            'context-select-to-start',
            Icons.vertical_align_top,
            _ws.cursor > 0 ? () => _selectWith(_ws.selectToStart) : null,
          ),
          PanelAction(
            'context-select-to-end',
            Icons.vertical_align_bottom,
            _ws.cursor < _ws.lengthChars
                ? () => _selectWith(_ws.selectToEnd)
                : null,
          ),
          PanelAction(
            'context-select-all',
            Icons.select_all,
            hasText ? _selectAll : null,
          ),
          PanelAction('panel-copy-word', Icons.content_copy, _copyWord),
          PanelAction('panel-copy-line', Icons.copy_all, () => _copyLine(0)),
          PanelAction(
            'panel-copy-previous-line',
            Icons.upload_outlined,
            () => _copyLine(-1),
          ),
          PanelAction(
            'panel-copy-next-line',
            Icons.download_outlined,
            () => _copyLine(1),
          ),
          PanelAction('context-copy-line-number', Icons.tag, _copyLineNumber),
          PanelAction(
            'context-copy-line-at',
            Icons.format_list_numbered,
            hasText ? _copyLineAt : null,
          ),
        ],
      ),
      (
        'panel-edit',
        [
          PanelAction(
            'context-undo',
            Icons.undo,
            editable && _ws.canUndo ? _undo : null,
          ),
          PanelAction(
            'context-redo',
            Icons.redo,
            editable && _ws.canRedo ? _redo : null,
          ),
          PanelAction(
            'context-cut',
            Icons.content_cut,
            editable && selected ? _cut : null,
          ),
          PanelAction('context-copy', Icons.content_copy, _copySelection),
          PanelAction(
            'context-paste',
            Icons.content_paste,
            editable ? _paste : null,
          ),
          PanelAction(
            'menu-insert-image',
            Icons.image_outlined,
            editable ? _insertImage : null,
          ),
          PanelAction(
            'context-copy-image',
            Icons.photo_library_outlined,
            imageLine == null ? null : () => _copyImage(imageLine),
          ),
          PanelAction(
            'context-save-image',
            Icons.save_alt,
            imageLine == null ? null : () => _saveImage(imageLine),
          ),
          PanelAction(
            'panel-delete',
            Icons.backspace_outlined,
            editable ? _deleteForward : null,
            repeat: true,
          ),
          PanelAction(
            'context-duplicate-line',
            Icons.control_point_duplicate,
            editable ? _duplicateLines : null,
          ),
          PanelAction(
            'context-delete-line',
            Icons.playlist_remove,
            editable && hasText ? _deleteLines : null,
          ),
          PanelAction(
            'menu-find',
            Icons.search,
            () => _openFind(replace: false),
          ),
          PanelAction(
            'menu-replace',
            Icons.find_replace,
            editable ? () => _openFind(replace: true) : null,
          ),
          PanelAction(
            'menu-read-only',
            _readOnly ? Icons.lock : Icons.lock_open,
            _toggleReadOnly,
            on: _readOnly,
          ),
        ],
      ),
    ];
  }

  /// The panel, or its button, over the text where it was dragged to
  /// (at first near the top left), kept inside the `area` beside the
  /// scroll bar `right` wide.
  Widget _panelLayer(Size area, double right) {
    final open = _panelOpen;
    // The panel's height isn't known before layout; this is about its
    // tallest.
    final size = open
        ? const Size(EditPanel.width, EditPanel.tileHeight * 4 + 64)
        : const Size(40, 40);
    final want =
        _panelAt ??
        Offset(_panelStartLeft, _panelStartLines * _rowHeight(_topLine));
    final at = Offset(
      want.dx.clamp(0.0, math.max(0.0, area.width - right - size.width)),
      want.dy.clamp(0.0, math.max(0.0, area.height - size.height)),
    );
    void drag(Offset delta) => setState(() => _panelAt = at + delta);
    return Positioned(
      left: at.dx,
      top: at.dy,
      child: open
          ? EditPanel(
              tr: widget.tr,
              sections: _panelSections(),
              section: _panelSection,
              onSection: (i) => setState(() => _panelSection = i),
              onDrag: drag,
              onDragEnd: _savePanelAt,
              onReset: _resetPanelAt,
              onClose: () => _setPanelOpen(false),
              // Phones make room for their own keyboard.
              keyboardSpace: touchPlatform ? null : _keyboardBandOn,
              onKeyboardSpace: _toggleKeyboardSpace,
            )
          // The button moves too: a drag moves it, a tap opens the panel
          // in its place.
          : GestureDetector(
              key: const Key('panel-button-drag'),
              onPanUpdate: (d) => drag(d.delta),
              onPanEnd: (_) => _savePanelAt(),
              child: ExcludeFocus(
                child: FloatingActionButton.small(
                  key: const Key('panel-button'),
                  heroTag: null,
                  tooltip: widget.tr('menu-edit-panel'),
                  onPressed: () => _setPanelOpen(true),
                  child: const Icon(Icons.touch_app_outlined),
                ),
              ),
            ),
    );
  }

  // ------------------------------------------------------------ keyboard space

  /// Phones make room for their own keyboard: always Off there.
  int _savedKeyboardSpace() {
    if (touchPlatform) return 0;
    final value = int.tryParse(
      widget.preferences?[_keyboardSpaceSetting] ?? '',
    );
    return _keyboardSpaces.contains(value) ? value! : 0;
  }

  void _setKeyboardSpace(int percent) {
    setState(() {
      _keyboardSpace = percent;
      if (percent > 0) _keyboardSpaceSize = percent;
      _keyboardSpaceHidden = false;
    });
    widget.preferences?[_keyboardSpaceSetting] = '$percent';
  }

  /// Whether the band is on, whether or not it shows right now.
  bool get _keyboardBandOn => _keyboardSpace > 0 && !_keyboardSpaceHidden;

  /// The panel's keyboard button: the band off, or on at the last size.
  void _toggleKeyboardSpace() =>
      _setKeyboardSpace(_keyboardBandOn ? 0 : _keyboardSpaceSize);

  /// The band's height in a window `height` tall: none unless it is on,
  /// not hidden, and the text or the find bar is being typed in.
  double _keyboardBand(double height) {
    if (_keyboardSpace == 0 || _keyboardSpaceHidden || _browser != null) {
      return 0;
    }
    final typing =
        _focus.hasFocus ||
        _queryFocus.hasFocus ||
        _replacementFocus.hasFocus ||
        _tabQueryFocus.hasFocus;
    return typing ? height * _keyboardSpace / 100 : 0;
  }

  Widget _keyboardSpaceBand(double height, ColorScheme scheme) => Semantics(
    button: true,
    child: GestureDetector(
      key: const Key('keyboard-space'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        setState(() => _keyboardSpaceHidden = true);
        _focusEditor();
      },
      child: Container(
        height: height,
        color: scheme.surfaceContainerLowest,
        alignment: Alignment.center,
        child: Text(
          widget.tr('keyboard-space-band'),
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: scheme.outline),
        ),
      ),
    ),
  );

  // ------------------------------------------------------------ zoom

  /// The text style at the active tab's zoom.
  TextStyle get _zoomed => _styleAt(_zoom);

  /// The text style at `zoom` percent.
  static TextStyle _styleAt(int zoom) => EditorStyle.body.copyWith(
    fontSize: EditorStyle.body.fontSize! * zoom / 100,
  );

  int _savedZoom() {
    final value = int.tryParse(widget.preferences?[_zoomSetting] ?? '');
    return zoomSteps.contains(value) ? value! : 100;
  }

  /// Zooms the active tab in (1), out (-1), or back to the default (0).
  /// The top line stays at the top; a cursor that was in view stays in
  /// view.
  void _zoomBy(int step) {
    final at = zoomSteps.indexOf(_zoom);
    final next = step == 0
        ? _defaultZoom
        : at < 0
        ? _nearestStep(_zoom)
        : zoomSteps[(at + step).clamp(0, zoomSteps.length - 1)];
    _setZoom(next);
    _sayZoom();
  }

  /// View ▸ Use this zoom for new tabs: the active tab's zoom becomes the
  /// default, saved.
  void _useZoomForNewTabs() {
    final zoom = _zoom;
    widget.preferences?[_zoomSetting] = '$zoom';
    setState(() {
      _defaultZoom = zoom;
      // Tabs at it now just follow the default.
      _tabZooms.removeWhere((_, z) => z == zoom);
    });
    _say(widget.tr('zoom-default-set', {'percent': '$zoom'}));
  }

  /// The step nearest to `zoom`.
  static int _nearestStep(int zoom) {
    var nearest = zoomSteps.first;
    for (final step in zoomSteps) {
      if ((step - zoom).abs() < (nearest - zoom).abs()) nearest = step;
    }
    return nearest;
  }

  /// Sets the zoom to `percent`, a step or, while pinching, between
  /// them.
  void _setZoom(int percent) {
    if (percent == _zoom) return;
    final cursorShown = _caretRect != null;
    // The same part of the top line stays at the top.
    _topOffset = _topOffset * percent / _zoom;
    final id = (_ws.groupId(_ws.focusedView) ?? -1, _ws.tabId(_ws.activeTab));
    if (percent == _defaultZoom) {
      _tabZooms.remove(id);
    } else {
      _tabZooms[id] = percent;
    }
    _revealCursor = cursorShown;
    setState(() {});
  }

  /// Says the active tab's zoom.
  void _sayZoom() => _say(widget.tr('zoom-level', {'percent': '$_zoom'}));

  // A pinch: two fingers on the text zoom it as they part or close, and
  // it snaps to the nearest step when one lifts.
  int? _pinchPointer;
  Offset _pinchFirst = Offset.zero;
  Offset _pinchSecond = Offset.zero;
  double _pinchDistance = 0;
  int _pinchZoom = 100;

  bool get _pinching => _pinchPointer != null;

  void _startPinch(PointerDownEvent second, Offset first) {
    _longPress?.cancel();
    _pinchPointer = second.pointer;
    _pinchFirst = first;
    _pinchSecond = second.localPosition;
    _pinchDistance = math.max((_pinchSecond - _pinchFirst).distance, 1);
    _pinchZoom = _zoom;
    // The first finger no longer taps, scrolls or long-presses.
    _touchScrolling = false;
    _longPressed = true;
  }

  void _pinchMove(PointerMoveEvent e) {
    if (e.pointer == _pinchPointer) {
      _pinchSecond = e.localPosition;
    } else {
      _pinchFirst = e.localPosition;
    }
    final scale = (_pinchSecond - _pinchFirst).distance / _pinchDistance;
    _setZoom(
      (_pinchZoom * scale).round().clamp(zoomSteps.first, zoomSteps.last),
    );
  }

  /// A finger lifted: the pinch ends at the nearest step, and the finger
  /// still down does nothing more.
  void _endPinch() {
    _pinchPointer = null;
    _setZoom(_nearestStep(_zoom));
    _sayZoom();
  }

  // ------------------------------------------------------------ word wrap

  /// Alt+Z and View ▸ Word wrap: on or off, saved.
  void _toggleWrap() {
    _wrap = !_wrap;
    _scrollX = 0;
    _clearLayout();
    _revealCursor = true;
    widget.preferences?.setFlag(_wrapSetting, _wrap);
    setState(() {});
  }

  /// Scrolls sideways by `dx`, with wrap off; kept in range when laid out.
  void _scrollSideways(double dx) {
    if (_wrap || dx == 0) return;
    setState(() => _scrollX = math.max(0, _scrollX + dx));
  }

  /// With wrap off: the widest line in view, for how far the view may
  /// scroll sideways.
  double _widestShown(List<_Visible> visible) {
    var widest = 0.0;
    for (final v in visible) {
      widest = math.max(widest, v.painter.width);
    }
    return widest;
  }

  /// Keeps the sideways scroll in range, and the caret in view when it
  /// was asked for.
  void _fitSideways(List<_Visible> visible, {required bool reveal}) {
    if (_wrap) {
      _scrollX = 0;
      return;
    }
    if (reveal) {
      final (line, col) = _ws.cursorLineCol;
      final x = _caretIn(line, col).dx;
      final margin = math.min(_sideMargin, _textWidth / 3);
      if (x < _scrollX + margin) {
        _scrollX = math.max(0, x - margin);
      } else if (x > _scrollX + _textWidth - margin) {
        _scrollX = x - _textWidth + margin;
      }
    }
    // Not past the widest line in view (and its margin), unless a caret
    // was just revealed there.
    final most = math.max(
      0.0,
      _widestShown(visible) - _textWidth + _sideMargin,
    );
    if (!reveal) _scrollX = _scrollX.clamp(0.0, most);
  }

  // ------------------------------------------------------------ scroll marks

  // The search matches' marks on the scroll bar, kept until the matches,
  // the line count or the track's height change.
  List<double> _marks = const [];
  Object? _marksKey;

  /// Where the lines with search matches are, 0 to 1, at most one mark
  /// per pixel of a track `track` high: after a mark, the search goes on
  /// from the first line of the next pixel, so a million matches cost
  /// about as many steps as the track has pixels.
  List<double> _searchMarks(double track) {
    final search = _search;
    if (search == null) return _marksOf(_selectionMatches, track);
    if (_pendingSearch != null) return const [];
    return _marksOf(search.matches, track);
  }

  List<double> _marksOf(List<(int, int)> matches, double track) {
    if (matches.isEmpty) return const [];
    final count = _ws.lineCount;
    final rows = math.max(1, track.round());
    final key = (matches, count, rows);
    if (key == _marksKey) return _marks;
    final marks = <double>[];
    var i = 0;
    while (i < matches.length) {
      final line = _lineOf(matches[i].$1);
      marks.add((line + 0.5) / count);
      final row = line * rows ~/ count;
      final next = ((row + 1) * count / rows).ceil();
      if (next >= count) break;
      final from = _ws.lineStart(math.max(next, line + 1));
      // The first match at or after `from`.
      var lo = i + 1, hi = matches.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (matches[mid].$1 < from) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      i = lo;
    }
    _marksKey = key;
    return _marks = marks;
  }

  /// The current match's line, 0 to 1; null without one.
  double? _currentMark() {
    final search = _search;
    if (search == null || _pendingSearch != null) return null;
    final i = search.current;
    if (i < 0 || i >= search.matches.length) return null;
    return (_lineOf(search.matches[i].$1) + 0.5) / _ws.lineCount;
  }

  /// The search marks, for tests.
  @visibleForTesting
  List<double> get searchMarks => _marks;

  // ------------------------------------------------------- selection matches

  /// Whether the other places with the selected text are highlighted
  /// (View ▸ Highlight selection matches), saved.
  late bool _selectionHighlight =
      widget.preferences?.flag(_selectionHighlightSetting, orElse: true) ??
      true;
  static const _selectionHighlightSetting = 'selection_matches';

  /// Where the selected text is, and for which text, tab and length of
  /// document they were found.
  List<(int, int)> _selectionMatches = const [];
  (String, int, int)? _selectionKey;
  (String, int, int)? _selectionWanted;
  Timer? _selectionTimer;
  static const _selectionDelay = Duration(milliseconds: 150);
  static const _selectionLongest = 200;

  @visibleForTesting
  List<(int, int)> get selectionMatches => _selectionMatches;

  /// What another group showing the active tab highlights: the same.
  @visibleForTesting
  List<(int, int)> get otherViewMatches =>
      [
        for (var g = 0; g < _ws.viewCount; g++)
          if (g != _ws.focusedView && _ws.viewTab(g) == _ws.activeTab) g,
      ].isEmpty
      ? const []
      : _selectionMatches;

  void _toggleSelectionHighlight() {
    setState(() => _selectionHighlight = !_selectionHighlight);
    widget.preferences?.setFlag(
      _selectionHighlightSetting,
      _selectionHighlight,
    );
  }

  /// The text to highlight elsewhere: a selection on one line, 2 to 200
  /// characters, not only spaces; none while the find bar shows its own
  /// matches, or with a column selection.
  String? _selectionQuery() {
    if (!_selectionHighlight || _search != null || _ws.hasBlock) return null;
    final mark = _ws.mark;
    if (mark == null) return null;
    final length = (_ws.cursor - mark).abs();
    if (length < 2 || length > _selectionLongest) return null;
    final text = _ws.selectedText;
    if (text == null || text.contains('\n') || text.trim().isEmpty) {
      return null;
    }
    return text;
  }

  /// Before drawing: the matches as the selection is now. A changed
  /// selection hides them at once and finds them again once it has
  /// stopped changing for a moment, so a drag stays smooth.
  void _updateSelectionMatches() {
    final query = _selectionQuery();
    final key = query == null
        ? null
        : (query, _ws.tabId(_ws.activeTab), _ws.lengthChars);
    if (key != null && (key == _selectionKey || key == _selectionWanted)) {
      return;
    }
    _selectionTimer?.cancel();
    _selectionMatches = const [];
    _selectionKey = null;
    _selectionWanted = key;
    if (key == null) return;
    _selectionTimer = Timer(_selectionDelay, () {
      if (!mounted || _selectionQuery() != key.$1) return;
      setState(() {
        _selectionMatches = _ws.findAll(key.$1);
        _selectionKey = key;
        _selectionWanted = null;
      });
    });
  }

  // ------------------------------------------------------------ line highlight

  /// Whether the cursor's line is highlighted: View ▸ Highlight current
  /// line, saved, on at first.
  late bool _lineHighlight =
      widget.preferences?.flag(_lineHighlightSetting, orElse: true) ?? true;
  static const _lineHighlightSetting = 'line_highlight';

  void _toggleLineHighlight() {
    setState(() => _lineHighlight = !_lineHighlight);
    widget.preferences?.setFlag(_lineHighlightSetting, _lineHighlight);
  }

  /// The cursor line's background: fainter while the focus is elsewhere
  /// (as in the find bar); null when it is off.
  @visibleForTesting
  Color? get lineHighlightColor => _lineHighlightColor;

  Color? get _lineHighlightColor => !_lineHighlight
      ? null
      : _focus.hasFocus
      ? _colors.lineHighlight
      : _colors.lineHighlightFaint;

  bool _blocked() {
    if (!_readOnly) return false;
    _say(widget.tr('read-only-hint'));
    return true;
  }

  /// Ctrl+L: locks or unlocks the active tab.
  void _toggleReadOnly() {
    final locked = !_readOnly;
    _ws.setTabReadOnly(_ws.activeTab, locked);
    if (locked && _search != null) _search!.replace = false;
    _say(widget.tr(locked ? 'read-only-on' : 'read-only-off'));
  }

  /// F8 / Ctrl+K: sets the mark at the cursor, or cancels it.
  void _toggleMark() {
    if (_temporaryMark) _ws.clearMark();
    _temporaryMark = false;
    _ws.toggleMark();
    _moved();
  }

  /// Puts `text` on the clipboard and says `done`, or says `none` if
  /// there was nothing to copy.
  /// "Copied word: hola", shortened if the word is long.
  String _wordSaid(String word) => widget.tr('copied-word-is', {
    'word': word.length > 40 ? '${word.substring(0, 40)}…' : word,
  });

  /// `said` in place of `done`'s text, if given.
  void _copy(
    String? text,
    String done,
    String none, {
    bool clearMark = false,
    String? said,
  }) {
    if (text == null) {
      _say(widget.tr(none));
      return;
    }
    Clipboard.setData(ClipboardData(text: text));
    if (clearMark) {
      _ws.clearMark();
      _temporaryMark = false;
    }
    _moved();
    _say(said ?? widget.tr(done));
  }

  /// Ctrl+V: the clipboard's text at the cursor, as one undo step.
  Future<void> _paste() async {
    if (_blocked()) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || _blocked()) return;
    // No text: an image, such as a screenshot, if there is one.
    if (text == null || text.isEmpty) {
      final image = await clipboardImage();
      if (!mounted || image == null) return;
      _addImage(image.bytes, pastedImageName(DateTime.now(), image.type));
      return;
    }
    // Line breaks as the document keeps them.
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (!_replaceSelection(lines)) _ws.insert(lines);
    _edited();
  }

  void _undo() {
    if (_blocked()) return;
    _ws.undo() ? _edited() : _say(widget.tr('nothing-to-undo'));
  }

  void _redo() {
    if (_blocked()) return;
    _ws.redo() ? _edited() : _say(widget.tr('nothing-to-redo'));
  }

  /// Ctrl+X: the selection (or from the mark) to the clipboard, and out
  /// of the document as one undo step.
  void _cut() {
    if (_blocked()) return;
    final text = _ws.hasBlock ? _ws.blockCut() : _ws.cut();
    if (text == null) {
      _say(widget.tr('nothing-marked'));
      return;
    }
    Clipboard.setData(ClipboardData(text: text));
    _temporaryMark = false;
    _edited();
    _say(widget.tr('cut-done'));
  }

  /// Ctrl+D: copies the cursor's line, or the selected lines, right
  /// below them; the cursor and the selection move to the copy.
  void _duplicateLines() {
    if (_blocked()) return;
    _ws.duplicateLines();
    _edited();
  }

  /// Ctrl+E: deletes the cursor's line, or the selected lines.
  void _deleteLines() {
    if (_blocked()) return;
    if (!_ws.deleteLines()) return;
    _temporaryMark = false;
    _edited();
  }

  /// Ctrl+A: selects the whole document, as a drag would; moving the
  /// cursor ends it.
  void _selectAll() {
    _ws.selectAll();
    _temporaryMark = true;
    _moved();
  }

  /// The context menu's Select word and Select line: a selection like a
  /// drag's, which moving ends.
  void _selectWith(bool Function() select) {
    if (!select()) return;
    _temporaryMark = true;
    _moved();
  }

  /// The line (0-based) that document position `pos` is on.
  int _lineOf(int pos) {
    var lo = 0;
    var hi = _ws.lineCount - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_ws.lineStart(mid) <= pos) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Copy line #…: asks for a line number (the cursor's to start with)
  /// and copies that line's text, without its line break, as Copy line
  /// does; the cursor and the view stay where they are.
  Future<void> _copyLineAt() async {
    final line = await showDialog<int>(
      context: context,
      builder: (context) => _NumberDialog(
        id: 'copy-line',
        title: widget.tr('copy-line-prompt'),
        range: widget.tr('goto-range', {'last': '${_ws.lineCount}'}),
        current: _ws.cursorLineCol.$1 + 1,
        last: _ws.lineCount,
      ),
    );
    if (!mounted) return;
    if (line != null) {
      Clipboard.setData(
        ClipboardData(text: _ws.tabLineText(_ws.activeTab, line - 1)),
      );
      _say(widget.tr('copied-line-at', {'number': '$line'}));
    }
    _focusEditor();
  }

  /// The context menu's Copy line number: the cursor's line, as "1234",
  /// or the lines a selection covers, as "1234-1240".
  void _copyLineNumber() {
    var first = _ws.cursorLineCol.$1;
    var last = first;
    final mark = _ws.mark;
    final block = _ws.blockBounds;
    if (block != null) {
      first = block.$1;
      last = block.$2;
    } else if (_hasSelection) {
      final cursor = _ws.cursor;
      first = _lineOf(math.min(mark!, cursor));
      // The last selected char's line: a selection ending just after a
      // line break doesn't reach the next line.
      last = _lineOf(math.max(mark, cursor) - 1);
    }
    final number = first == last ? '${first + 1}' : '${first + 1}-${last + 1}';
    Clipboard.setData(ClipboardData(text: number));
    _say(widget.tr('copied-line-number', {'number': number}));
  }

  bool get _hasSelection {
    final mark = _ws.mark;
    return mark != null && mark != _ws.cursor;
  }

  // ------------------------------------------------------------ paths

  /// Copies the path of the tab at `index`, or its folder's: the status
  /// line says what, or that it hasn't been saved.
  void _copyPath(int index, {bool folder = false}) {
    // A document has no path to tell: its name.
    final path = _ws.tabIsDocument(index)
        ? _ws.tabDisplayName(index)
        : _ws.tabPath(index);
    if (path == null) {
      _say(widget.tr('path-not-saved'));
      return;
    }
    final text = folder ? folderOf(path) : path;
    Clipboard.setData(ClipboardData(text: text));
    _say(widget.tr('path-copied', {'path': text}));
  }

  /// Shows the folder of the tab at `index` in the file manager, the file
  /// selected where it can be.
  Future<void> _openContainingFolder(int index) async {
    final path = _ws.tabPath(index);
    final command = path == null
        ? null
        : revealCommand(defaultTargetPlatform, path);
    if (command == null) {
      _say(widget.tr('path-not-saved'));
      return;
    }
    try {
      await launchFolder(command.$1, command.$2);
    } on Exception catch (e) {
      if (mounted) {
        _say(widget.tr('settings-folder-failed', {'error': launchError(e)}));
      }
    }
  }

  /// The path commands for the tab at `index`: their ids and actions,
  /// none when it has no file (Open containing folder only on desktops).
  List<(String, VoidCallback?)> _pathCommands(int index) {
    final saved = _ws.tabPath(index) != null;
    // A document's folder isn't told by the system.
    final file = saved && !_ws.tabIsDocument(index);
    VoidCallback? when(bool can, VoidCallback action) => can ? action : null;
    return [
      ('path-copy-full', when(saved, () => _copyPath(index))),
      ('path-copy-folder', when(file, () => _copyPath(index, folder: true))),
      if (folderOpener(defaultTargetPlatform) != null)
        ('path-open-folder', when(file, () => _openContainingFolder(index))),
    ];
  }

  /// Alt+P: the path commands as a menu at the cursor.
  Future<void> _pathMenuAtCursor() async {
    if (_ws.tabPath(_ws.activeTab) == null) {
      _say(widget.tr('path-not-saved'));
      return;
    }
    final at = _cursorMenuPoint();
    if (at == null) return;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<void Function()>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final (id, action) in _pathCommands(_ws.activeTab))
          _menuItem(
            id,
            widget.tr(id),
            '',
            action ?? () {},
            enabled: action != null,
          ),
      ],
    );
    if (!mounted) return;
    _focusEditor();
    action?.call();
  }

  /// Where a menu from the keyboard opens (global): just below the
  /// cursor, or the text's top left if the cursor is out of sight.
  Offset? _cursorMenuPoint() {
    final box = _areaKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final caret = _caretRect;
    return box.localToGlobal(caret == null ? Offset.zero : caret.bottomLeft);
  }

  /// The right-click menu from the keyboard: just below the cursor, or
  /// at the text's top left if the cursor is out of sight; Copy word
  /// takes the cursor's word.
  void _menuAtCursor() {
    final at = _cursorMenuPoint();
    if (at != null) _showContextMenu(at);
  }

  /// Whether Copy and Cut have something: a selection, or a column
  /// selection.
  bool get _canCopy => _hasSelection || _ws.hasBlock;

  /// The menu of a right-click or a long press, at `at` (global): undo,
  /// redo, cut, copy, the word or line under it, paste and the
  /// selections, greyed when they can't act.
  /// `word` is where the click or press was, whose word Copy word takes.
  Future<void> _showContextMenu(Offset at, {int? word}) async {
    final tr = widget.tr;
    final wordAt = word ?? _ws.cursor;
    final imageLine = _imageLineAt(wordAt);
    final editable = !_readOnly;
    final selected = _canCopy;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<void Function()>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        // On a phone the keyboard may be down on purpose: here it comes
        // back, or goes away, without the key bar; and the choice of
        // View ▸ Keyboard on tap, the same setting.
        if (touchPlatform) ...[
          if (_keyboardUp)
            _menuItem(
              'context-hide-keyboard',
              tr('context-hide-keyboard'),
              '',
              _hideKeyboard,
            )
          else
            _menuItem(
              'context-show-keyboard',
              tr('context-show-keyboard'),
              '',
              _showKeyboard,
            ),
          CheckedPopupMenuItem<void Function()>(
            key: const Key('context-keyboard-on-tap'),
            value: _toggleTapKeyboard,
            checked: _tapKeyboard,
            child: Text(tr('menu-keyboard-on-tap')),
          ),
          const PopupMenuDivider(),
        ],
        _menuItem('context-goto-line', tr('menu-goto'), 'Ctrl+G', _goToLine),
        const PopupMenuDivider(),
        _menuItem(
          'context-undo',
          tr('context-undo'),
          'Ctrl+Z',
          _undo,
          enabled: editable && _ws.canUndo,
        ),
        _menuItem(
          'context-redo',
          tr('context-redo'),
          'Ctrl+Y',
          _redo,
          enabled: editable && _ws.canRedo,
        ),
        const PopupMenuDivider(),
        _menuItem(
          'context-cut',
          tr('context-cut'),
          'Ctrl+X',
          _cut,
          enabled: editable && selected,
        ),
        _menuItem('context-copy', tr('context-copy'), 'Ctrl+C', _copySelection),
        _menuItem(
          'context-copy-line-number',
          tr('context-copy-line-number'),
          '',
          _copyLineNumber,
        ),
        _menuItem(
          'context-copy-word',
          tr('panel-copy-word'),
          'Alt+W',
          () => _copyWordAt(wordAt),
          enabled: _ws.wordRangeAt(wordAt) != null,
        ),
        _menuItem(
          'context-copy-line',
          tr('panel-copy-line'),
          'Alt+L',
          () => _copyLine(0),
          enabled: _ws.lengthChars > 0,
        ),
        _menuItem(
          'context-copy-line-at',
          tr('context-copy-line-at'),
          '',
          _copyLineAt,
          enabled: _ws.lengthChars > 0,
        ),
        _menuItem(
          'context-paste',
          tr('context-paste'),
          'Ctrl+V',
          _paste,
          enabled: editable,
        ),
        _menuItem(
          'menu-insert-image',
          tr('menu-insert-image'),
          '',
          () => unawaited(_insertImage()),
          enabled: editable,
        ),
        _menuItem(
          'context-copy-image',
          tr('context-copy-image'),
          '',
          () => unawaited(_copyImage(imageLine!)),
          enabled: imageLine != null,
        ),
        _menuItem(
          'context-save-image',
          tr('context-save-image'),
          '',
          () => unawaited(_saveImage(imageLine!)),
          enabled: imageLine != null,
        ),
        _menuItem(
          'context-duplicate-line',
          tr('context-duplicate-line'),
          'Ctrl+D',
          _duplicateLines,
          enabled: editable,
        ),
        _menuItem(
          'context-delete-line',
          tr('context-delete-line'),
          'Ctrl+E',
          _deleteLines,
          enabled: editable && _ws.lengthChars > 0,
        ),
        const PopupMenuDivider(),
        _menuItem(
          'context-select-all',
          tr('context-select-all'),
          'Ctrl+A',
          _selectAll,
          enabled: _ws.lengthChars > 0,
        ),
        _menuItem(
          'context-select-word',
          tr('context-select-word'),
          '',
          () => _selectWith(_ws.selectWord),
          enabled: _ws.wordRangeAt(_ws.cursor) != null,
        ),
        _menuItem(
          'context-select-line',
          tr('context-select-line'),
          '',
          () => _selectWith(_ws.selectLine),
          enabled: _ws.lengthChars > 0,
        ),
        _menuItem(
          'context-select-to-start',
          tr('context-select-to-start'),
          'Ctrl+Shift+Home',
          () => _selectWith(_ws.selectToStart),
          enabled: _ws.cursor > 0,
        ),
        _menuItem(
          'context-select-to-end',
          tr('context-select-to-end'),
          'Ctrl+Shift+End',
          () => _selectWith(_ws.selectToEnd),
          enabled: _ws.cursor < _ws.lengthChars,
        ),
        _menuItem(
          'context-column-select',
          tr('context-column-select'),
          'Ctrl+B',
          _toggleBlock,
          enabled: _ws.lengthChars > 0,
        ),
      ],
    );
    if (!mounted) return;
    if (action == _hideKeyboard) {
      // The text gets the focus back first, which may bring the
      // keyboard up; then it goes away.
      _focusEditor();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _hideKeyboard();
      });
      return;
    }
    action?.call();
    _focusEditor();
  }

  /// A menu entry: its label, and its keys at the right. Touch screens
  /// leave the keys out: there is seldom a keyboard, and little width.
  PopupMenuItem<void Function()> _menuItem(
    String key,
    String label,
    String keys,
    void Function() action, {
    bool enabled = true,
  }) => PopupMenuItem(
    key: Key(key),
    value: action,
    enabled: enabled,
    child: touchPlatform || keys.isEmpty
        ? Text(label)
        : Row(
            children: [
              Expanded(child: Text(label)),
              const SizedBox(width: 24),
              Text(
                keys,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
  );

  // ------------------------------------------------------------ find

  /// Ctrl+F (find) and Ctrl+R (find and replace): opens the bar, or
  /// switches it to replace, with the find field's text selected.
  void _openFind({required bool replace}) {
    final search = _search;
    if (search == null) {
      _search = _Search(replace: replace)..refresh(_ws, _query.text);
      if (_search!.matches.isNotEmpty) {
        _search!.current = _search!.firstFrom(_ws.cursor);
      }
    } else if (replace) {
      search.replace = true;
    }
    _query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _query.text.length,
    );
    _message = null;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _queryFocus.requestFocus();
    });
  }

  void _restoreSearch(_SavedSearch? saved) {
    if (saved == null) {
      _search = null;
      return;
    }
    _query.text = saved.query;
    _replacement.text = saved.replacement;
    _search = _Search(replace: saved.replace)
      ..current = saved.current
      ..refresh(_ws, saved.query);
  }

  void _closeFind() {
    _searchTimer?.cancel();
    _pendingSearch = null;
    _search = null;
    setState(() {});
    _focus.requestFocus();
  }

  /// From this many chars on, a search takes long enough (tens of
  /// milliseconds and up) to wait for a pause in typing.
  static const _bigDocument = 1000000;
  static const _searchDelay = Duration(milliseconds: 150);
  Timer? _searchTimer;
  void Function()? _pendingSearch;

  /// Runs `search` at once in a small document; in a big one, once
  /// typing (in the document or the find field) pauses. Until then the
  /// matches aren't shown, as they may be out of date.
  void _searchLater(void Function() search) {
    _searchTimer?.cancel();
    if (_ws.lengthChars < _bigDocument) {
      _pendingSearch = null;
      search();
      return;
    }
    _pendingSearch = search;
    _searchTimer = Timer(_searchDelay, _flushSearch);
    setState(() {});
  }

  /// Runs a waiting search now, before its matches are used.
  void _flushSearch() {
    _searchTimer?.cancel();
    final search = _pendingSearch;
    _pendingSearch = null;
    if (search != null && mounted && _search != null) search();
  }

  /// After typing in the find field.
  void _queryChanged() => _searchLater(_findQuery);

  /// The first match of the find field's text from the cursor.
  void _findQuery() {
    final search = _search!;
    search.current = -1;
    search.refresh(_ws, _query.text);
    if (search.matches.isNotEmpty) {
      search.current = search.firstFrom(_ws.cursor);
      _showMatch();
    } else {
      setState(() {});
    }
  }

  /// Puts the cursor at the current match and scrolls to it.
  void _showMatch() {
    final search = _search!;
    if (search.current >= 0) {
      _ws.clearMark();
      _temporaryMark = false;
      _ws.cursor = search.matches[search.current].$1;
    }
    _moved();
  }

  void _step(int delta) {
    _flushSearch();
    final search = _search!;
    final n = search.matches.length;
    if (n == 0) {
      _say(widget.tr('find-no-matches'));
      return;
    }
    search.current = (search.current + delta) % n;
    _showMatch();
  }

  /// Replaces the current match and goes on to the next one.
  void _replaceOne() {
    if (_blocked()) return;
    _flushSearch();
    final search = _search!;
    if (search.current < 0) {
      _say(widget.tr('replace-none'));
      return;
    }
    final (start, end) = search.matches[search.current];
    _ws.replaceRange(start, end, _replacement.text);
    _edited();
    _flushSearch();
    // The next match now has the replaced one's index.
    _showMatch();
  }

  void _replaceAll() {
    if (_blocked()) return;
    final count = _ws.replaceAll(_query.text, _replacement.text);
    _edited();
    _say(
      count == 0
          ? widget.tr('replace-none')
          : widget.tr('replaced-count', {'count': '$count'}),
    );
  }

  String _counter() {
    final search = _search!;
    if (_query.text.isEmpty) return '';
    if (_pendingSearch != null) return '…';
    if (search.matches.isEmpty) return widget.tr('find-no-matches');
    return '${search.current + 1}/${search.matches.length}';
  }

  // ----------------------------------------------------- find in all tabs

  /// Find in all tabs, while it is open.
  TabSearch? _tabSearch;

  /// On a phone the list fills the screen: going to a match hides it, and
  /// Find in all tabs shows it again.
  bool _tabSearchHidden = false;

  /// The panel's height on a desktop, dragged by its top edge.
  double _tabSearchHeight = 240;

  /// Finds again a little after the last change in a tab.
  Timer? _tabSearchTimer;
  static const _tabSearchDelay = Duration(milliseconds: 400);

  /// Find in all tabs, for tests.
  @visibleForTesting
  TabSearch? get tabSearch => _tabSearch;

  /// Ctrl+Shift+F: opens the panel, looking for the selected text if it
  /// is on one line, else for `text` (the find bar's), if there is one.
  /// With the list's own match selected, it goes back to the list as is.
  void _openTabSearch({String text = ''}) {
    final selected = _ws.hasBlock ? '' : _ws.selectedText ?? '';
    final wanted =
        selected.isNotEmpty && !selected.contains('\n') && !_onTabMatch
        ? selected
        : text;
    final search = _tabSearch ??= TabSearch();
    _tabSearchHidden = false;
    if (wanted.isNotEmpty) {
      _tabQuery.text = wanted;
      if (wanted != search.query) _findInTabs();
    }
    _tabQuery.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _tabQuery.text.length,
    );
    _message = null;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _tabQueryFocus.requestFocus();
    });
  }

  /// Whether the selection is the match last gone to.
  bool get _onTabMatch {
    final search = _tabSearch;
    if (search == null || search.selected < 0) return false;
    final match = search.matches[search.selected];
    return match.tab == _ws.tabId(_ws.activeTab) &&
        match.start == _ws.mark &&
        match.end == _ws.cursor;
  }

  /// The find bar's All tabs: its text, in the panel instead.
  void _findBarInTabs() {
    final text = _query.text;
    _closeFind();
    _ws.clearMark();
    _temporaryMark = false;
    _openTabSearch(text: text);
  }

  void _findInTabs() {
    _tabSearchTimer?.cancel();
    setState(() => _tabSearch?.find(_ws, _tabQuery.text));
  }

  void _closeTabSearch() {
    _tabSearchTimer?.cancel();
    setState(() => _tabSearch = null);
    _focusEditor();
  }

  /// A tab's text changed, or tabs came or went: the matches are out of
  /// date.
  void _tabsChanged() {
    if (_tabSearch?.query.isEmpty ?? true) return;
    _tabSearchTimer?.cancel();
    _tabSearchTimer = Timer(_tabSearchDelay, _refreshTabSearch);
  }

  void _refreshTabSearch() {
    _tabSearchTimer?.cancel();
    if (mounted) setState(() => _tabSearch?.refresh(_ws));
  }

  /// Which tabs there are and how long their texts are, to tell a switch
  /// of tabs from a change in them.
  String _tabTexts() => [
    for (var i = 0; i < _ws.tabCount; i++)
      '${_ws.tabId(i)}:${_ws.tabLengthChars(i)}',
  ].join(' ');

  /// Goes to match `index` of the list and selects it: in this view if it
  /// has the tab, else in one that does.
  void _openTabMatch(int index) {
    final search = _tabSearch;
    if (search == null) return;
    search.selected = index;
    if (_tabSearchTimer?.isActive ?? false) _refreshTabSearch();
    if (search.selected < 0) return;
    search.visited = true;
    final match = search.matches[search.selected];
    search.folded.remove(match.tab);
    final tab = _ws.tabIndexOf(match.tab);
    if (tab == null) return;
    if (_browser != null) _closeBrowser();
    if (!_myTabs.contains(tab)) {
      for (var g = 0; g < _ws.viewCount; g++) {
        if (_ws.groupTabs(g).contains(tab)) {
          _focusView(g);
          break;
        }
      }
    }
    _switchTab(tab);
    if (_preedit.isNotEmpty) _commitIme();
    _ws.clearBlock();
    _ws.setMark(match.start);
    _ws.cursor = match.end;
    _temporaryMark = true;
    if (touchPlatform) _tabSearchHidden = true;
    _moved();
    _focusEditor();
  }

  /// F4 and Shift+F4: the next or the previous match of the list, round.
  void _stepTabMatch(int delta) {
    final search = _tabSearch!;
    if (_tabSearchTimer?.isActive ?? false) _refreshTabSearch();
    if (search.matches.isEmpty) {
      _say(widget.tr('find-no-matches'));
      return;
    }
    _openTabMatch(search.visited ? search.step(delta) : search.selected);
  }

  Widget _tabSearchPanel() {
    final search = _tabSearch!;
    return TabSearchPanel(
      tr: widget.tr,
      search: search,
      query: _tabQuery,
      focus: _tabQueryFocus,
      tabCount: _ws.tabCount,
      nameOf: (tab) => switch (_ws.tabIndexOf(tab)) {
        final index? => _tabLabel(index),
        null => '',
      },
      folderOfTab: (tab) => switch (_ws.tabIndexOf(tab)) {
        // A document's address is no path to show.
        final index? when !_ws.tabIsDocument(index) => folderOf(
          _ws.tabPath(index),
        ),
        _ => '',
      },
      matchColor: _colors.currentMatch,
      onFind: _findInTabs,
      onSelect: (match) => setState(() {
        search.selected = match;
        search.visited = false;
      }),
      onOpen: _openTabMatch,
      onFold: (tab) => setState(() {
        if (!search.folded.remove(tab)) search.folded.add(tab);
      }),
      onClose: _closeTabSearch,
    );
  }

  /// The top edge of the panel, which drags to resize it.
  Widget _tabSearchEdge(double most, ColorScheme scheme) => MouseRegion(
    cursor: SystemMouseCursors.resizeRow,
    child: GestureDetector(
      key: const Key('tab-search-edge'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) => setState(() {
        final now = math.min(_tabSearchHeight, most);
        _tabSearchHeight = (now - d.delta.dy).clamp(
          math.min(_tabSearchLeast, most),
          most,
        );
      }),
      child: SizedBox(
        height: 8,
        child: Center(
          child: Container(height: 1, color: scheme.outlineVariant),
        ),
      ),
    ),
  );
  static const _tabSearchLeast = 120.0;

  /// Ctrl+G: asks for a line number and goes there.
  Future<void> _goToLine() async {
    final line = await showDialog<int>(
      context: context,
      builder: (context) => _NumberDialog(
        id: 'goto',
        title: widget.tr('goto-prompt'),
        range: widget.tr('goto-range', {'last': '${_ws.lineCount}'}),
        current: _ws.cursorLineCol.$1 + 1,
        last: _ws.lineCount,
      ),
    );
    if (!mounted) return;
    if (line != null) {
      _beforeMove(false);
      _ws.gotoLine(line - 1);
      _moved();
    }
    _focus.requestFocus();
  }

  // ------------------------------------------------------------ tabs

  /// Opens `path` in a tab (a missing one is created by the first save),
  /// or switches to it if it is open already.
  void _openFile(String path) {
    final existed = _ws.lib.pathKind(path) != PathKind.missing;
    try {
      _changeTabs(() => _ws.openOrNew(path));
    } on AuedFileException catch (e) {
      if (e.status == AuedStatus.needsPassword) {
        _openWithPassword(path);
        return;
      }
      // Stay in the browser so another file can be picked.
      _say(openErrorMessage(widget.tr, path, e, keyPath: _ws.keyPath));
      return;
    }
    _closeBrowser();
    if (existed) _remember(path);
    final name = shortName(path);
    _say(widget.tr(existed ? 'opened' : 'new-file', {'file': name}));
  }

  /// Asks for the password of `path` and opens it, asking again after a
  /// wrong one. Cancelled, the browser (if open) stays to pick another
  /// file.
  Future<void> _openWithPassword(String path) async {
    final tr = widget.tr;
    final file = shortName(path);
    var wrong = false;
    var tried = '';
    while (true) {
      final password = await askPassword(
        context,
        tr,
        file,
        wrong: wrong,
        previous: tried,
      );
      if (!mounted) return;
      if (password == null) {
        _say(tr('not-opened'));
        break;
      }
      try {
        _changeTabs(() => _ws.openWithPassword(path, password));
      } on AuedFileException catch (e) {
        if (e.status == AuedStatus.wrongPassword) {
          wrong = true;
          tried = password;
          continue;
        }
        _say(openErrorMessage(tr, path, e, keyPath: _ws.keyPath));
        break;
      }
      if (_browser != null) _closeBrowser();
      _remember(path);
      _say(tr('opened', {'file': file}));
      _focusEditor();
      return;
    }
    if (_browser != null) {
      _fieldFocus.requestFocus();
    } else {
      _focusEditor();
    }
  }

  void _remember(String? path) {
    if (path != null) widget.recent?.add(path);
  }

  /// File ▸ Open recent ▸ a file. One that is gone is taken out of the
  /// list, with a message.
  void _openRecentFile(String entry) {
    final recent = widget.recent;
    if (recent == null) return;
    final (:path, :name) = splitEntry(entry);
    if (name != null) {
      unawaited(_openRecentDocument(path, name));
      return;
    }
    if (_ws.lib.pathKind(path) != PathKind.file) {
      recent.remove(path);
      _say(widget.tr('recent-missing', {'file': shortName(path)}));
      _focusEditor();
    } else {
      if (_browser != null) _closeBrowser();
      _openFile(path);
    }
  }

  /// File ▸ Open recent ▸ a document the system handed out, read again.
  /// One gone, or no longer allowed, leaves the list, with a message.
  Future<void> _openRecentDocument(String address, String name) async {
    final storage = widget.storage;
    if (storage == null) return;
    var read = <PickedDocument>[];
    try {
      read = await storage.readDocuments([address]);
    } on MissingPluginException {
      // No Android here: as if gone.
    } on PlatformException {
      // The same.
    }
    if (!mounted) return;
    if (read.isEmpty) {
      widget.recent?.remove(address);
      _say(widget.tr('recent-missing', {'file': name}));
      _focusEditor();
      return;
    }
    if (_browser != null) _closeBrowser();
    await _openDocument(read.first);
    if (mounted) {
      setState(() {});
      _focusEditor();
    }
  }

  /// The list of the group's open files, from its strip's button or the
  /// menu.
  Future<void> _openFiles() async {
    await showOpenFiles(
      context,
      tr: widget.tr,
      tabs: () => [for (final i in _myTabs) _tabInfo(i)],
      active: () => _myTabs.indexOf(_ws.activeTab),
      onSelect: (at) => _switchTab(_myTabs[at]),
      onClose: (at) => _closeTab(_myTabs[at]),
      onMenu: (at, position) => _showTabMenu(_myTabs[at], position),
      matches: _ws.lib.matchesFilter,
    );
    if (mounted) _focusEditor();
  }

  /// Asks for a tab's number in the group, counted from 1, and switches
  /// to it.
  Future<void> _goToTab() async {
    final tabs = _myTabs;
    final count = tabs.length;
    final number = await showDialog<int>(
      context: context,
      builder: (context) => _NumberDialog(
        id: 'goto-tab',
        title: widget.tr('goto-tab-prompt'),
        range: widget.tr('goto-tab-range', {'last': '$count'}),
        current: tabs.indexOf(_ws.activeTab) + 1,
        last: count,
      ),
    );
    if (!mounted) return;
    if (number != null) _switchTab(tabs[number - 1]);
    _focusEditor();
  }

  /// Ctrl+1 to Ctrl+8: that tab of the group, if there are so many;
  /// Ctrl+9: the last.
  void _numberedTab(int digit) {
    final tabs = _myTabs;
    if (digit == 9) {
      _switchTab(tabs.last);
    } else if (digit <= tabs.length) {
      _switchTab(tabs[digit - 1]);
    }
  }

  void _switchTab(int index) {
    if (index == _ws.activeTab) return;
    _closeBrowser();
    _changeTabs(() => _ws.switchTab(index));
  }

  /// Ctrl+Tab and Ctrl+Shift+Tab: the group's next or previous tab,
  /// round.
  void _cycleTab(int delta) {
    final tabs = _myTabs;
    final count = tabs.length;
    if (count < 2) return;
    _switchTab(tabs[(tabs.indexOf(_ws.activeTab) + delta) % count]);
  }

  void _newTab() {
    _closeBrowser();
    _changeTabs(_ws.newTab);
  }

  /// A tab's menu, from a right-click on it or a long press in the list
  /// of open files: it acts on that tab, active or not.
  Future<void> _showTabMenu(int index, Offset at) async {
    final tr = widget.tr;
    // Its group's tabs, and where it is among them.
    var tabs = _myTabs;
    if (!tabs.contains(index)) tabs = [index];
    final count = tabs.length;
    final pos = tabs.indexOf(index);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final ids = [for (final i in tabs) _ws.tabId(i)];
    final action = await showMenu<void Function()>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        _menuItem(
          'tab-menu-rename',
          tr('tab-menu-rename'),
          '',
          () => _renameTab(index),
          enabled: !_ws.tabReadOnly(index) && !_ws.tabIsDocument(index),
        ),
        const PopupMenuDivider(),
        for (final (id, action) in _pathCommands(index))
          _menuItem(
            'tab-menu-$id',
            tr(id),
            '',
            action ?? () {},
            enabled: action != null,
          ),
        const PopupMenuDivider(),
        _menuItem(
          'tab-menu-close',
          tr('tab-menu-close'),
          'Ctrl+W',
          () => _closeTabs([ids[pos]]),
        ),
        _menuItem(
          'tab-menu-close-others',
          tr('tab-menu-close-others'),
          '',
          () => _closeTabs([...ids.take(pos), ...ids.skip(pos + 1)]),
          enabled: count > 1,
        ),
        _menuItem(
          'tab-menu-close-right',
          tr('tab-menu-close-right'),
          '',
          () => _closeTabs(ids.skip(pos + 1).toList()),
          enabled: pos < count - 1,
        ),
        _menuItem(
          'tab-menu-close-left',
          tr('tab-menu-close-left'),
          '',
          () => _closeTabs(ids.take(pos).toList()),
          enabled: pos > 0,
        ),
        const PopupMenuDivider(),
        _menuItem(
          'tab-menu-move-start',
          tr('tab-menu-move-start'),
          '',
          () => _moveTab(index, tabs.first),
          enabled: pos > 0,
        ),
        _menuItem(
          'tab-menu-move-end',
          tr('tab-menu-move-end'),
          '',
          () => _moveTab(index, tabs.last),
          enabled: pos < count - 1,
        ),
        _menuItem(
          'tab-menu-other-view',
          tr('tab-menu-other-view'),
          '',
          () => _openInOtherView(index),
        ),
        _menuItem(
          'tab-menu-move-to',
          tr('tab-menu-move-to'),
          '',
          () => _sendTab(index, at, move: true),
          enabled: _split || _canSplitRight || _canSplitDown,
        ),
        _menuItem(
          'tab-menu-clone-to',
          tr('tab-menu-clone-to'),
          '',
          () => _sendTab(index, at, move: false),
          enabled: _split || _canSplitRight || _canSplitDown,
        ),
        const PopupMenuDivider(),
        for (final (id, digit, action, enabled) in _tabNavigation())
          _menuItem(
            id,
            tr(id),
            digit == null ? '' : 'Ctrl+$digit',
            action,
            enabled: enabled,
          ),
      ],
    );
    if (!mounted) return;
    _focusEditor();
    action?.call();
  }

  /// Where view `to` is, seen from view `from`, as the key of its name:
  /// above or below in the same column, else to the left or right.
  String _viewSide(int from, int to) {
    final (column, row) = _ws.groupPlace(from) ?? (0, 0);
    final (toColumn, toRow) = _ws.groupPlace(to) ?? (0, 0);
    if (toColumn == column) {
      return toRow < row ? 'group-side-above' : 'group-side-below';
    }
    return toColumn < column ? 'group-side-left' : 'group-side-right';
  }

  /// View `to` in the menu of a tab of view `from`: where it is and the
  /// tab it shows, with its number if there are more on that side.
  String _viewChoice(int from, int to) {
    final side = _viewSide(from, to);
    var there = 0;
    for (var g = 0; g < _ws.viewCount; g++) {
      if (g != from && _viewSide(from, g) == side) there++;
    }
    return widget.tr(
      there > 1 ? 'group-choice-view-numbered' : 'group-choice-view',
      {
        'side': widget.tr(side),
        'number': '${to + 1}',
        'name': _tabLabel(_ws.viewTab(to) ?? 0),
      },
    );
  }

  /// A tab's Move to… and Clone to…: asks where, another view or a new
  /// one to the right or below, and moves the tab there (out of this
  /// view) or shows it there too, editing there.
  Future<void> _sendTab(int index, Offset at, {required bool move}) async {
    final tr = widget.tr;
    final from = _ws.focusedView;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<void Function()>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        // Which of the two this is: they look the same.
        PopupMenuItem(
          key: const Key('group-choice-heading'),
          enabled: false,
          child: Text(tr(move ? 'group-choice-move' : 'group-choice-clone')),
        ),
        for (var g = 0; g < _ws.viewCount; g++)
          if (g != from)
            _menuItem(
              'group-choice-$g',
              _viewChoice(from, g),
              '',
              () => move
                  ? _ws.moveToGroup(from, index, g)
                  : _ws.cloneToGroup(index, g),
            ),
        if (_canSplitRight)
          _menuItem(
            'group-choice-right',
            tr('group-choice-right'),
            '',
            () => move
                ? _ws.moveToNewGroup(from, index)
                : _ws.cloneToNewGroup(index),
          ),
        if (_canSplitDown)
          _menuItem(
            'group-choice-below',
            tr('group-choice-below'),
            '',
            () => move
                ? _ws.moveToNewGroup(from, index, below: true)
                : _ws.cloneToNewGroup(index, below: true),
          ),
      ],
    );
    if (!mounted) return;
    if (action != null) {
      _closeBrowser();
      _changeTabs(action);
    }
    _focusEditor();
  }

  /// A tab dragged out of group `from`'s strip and let go at `at` (a
  /// global position): over another group, it moves there.
  void _dropTab(int from, int index, Offset at) {
    for (var g = 0; g < _ws.viewCount; g++) {
      final box = _groupKeys[_ws.groupId(g)]?.currentContext
          ?.findRenderObject();
      if (g == from || box is! RenderBox || !box.attached) continue;
      if (!box.paintBounds.contains(box.globalToLocal(at))) continue;
      _closeBrowser();
      _changeTabs(() => _ws.moveToGroup(from, index, g));
      return;
    }
  }

  /// First tab, Last tab and Go to tab…, for a tab's menu and the
  /// Window menu: each one's name (also its text's key), the digit that
  /// goes there with Ctrl, its action and whether it can be used. They
  /// go to a tab, whichever the menu was opened on.
  List<(String, int?, VoidCallback, bool)> _tabNavigation() {
    final tabs = _myTabs;
    final count = tabs.length;
    final at = tabs.indexOf(_ws.activeTab);
    return [
      ('tab-menu-first', 1, () => _switchTab(tabs.first), at > 0),
      ('tab-menu-last', 9, () => _switchTab(tabs.last), at < count - 1),
      ('tab-menu-goto', null, _goToTab, count > 1),
    ];
  }

  /// Renames a tab, from a double-click on it or its menu: an untitled
  /// one takes the name; one with a file has the file renamed on disk.
  /// A locked tab isn't renamed.
  Future<void> _renameTab(int index) async {
    final tr = widget.tr;
    if (_ws.tabReadOnly(index)) {
      _say(tr('read-only-hint'));
      return;
    }
    final id = _ws.tabId(index);
    final current = _ws.tabPath(index) == null
        ? _ws.tabName(index) ?? ''
        : _tabLabel(index);
    final name = await askName(context, tr, current);
    if (!mounted) return;
    _focusEditor();
    // The tab may have moved or closed while the dialog was open.
    final now = _ws.tabIndexOf(id);
    if (name == null || now == null || name.trim() == current) return;
    try {
      _ws.renameTab(now, name);
      _say(tr('renamed', {'name': name.trim()}));
    } on AuedFileException catch (e) {
      _say(switch (e.status) {
        AuedStatus.alreadyExists => tr('rename-exists', {'name': name.trim()}),
        AuedStatus.invalidArgument => tr('rename-invalid'),
        _ => tr('rename-failed', {'error': e.message}),
      });
    }
  }

  /// Closes the tabs with these ids, in order, asking about each with
  /// unsaved changes; a No stops there, leaving the rest open.
  Future<void> _closeTabs(List<int> ids) async {
    for (final id in ids) {
      final index = _ws.tabIndexOf(id);
      if (index == null) continue;
      if (!await _closeTab(index)) return;
    }
  }

  /// Closes a tab in the group being edited, asking first if it has
  /// unsaved changes. A clone (the tab in another group too) only leaves
  /// this group, without asking. Returns whether it closed.
  Future<bool> _closeTab(int index) async {
    if (_ws.groupsHolding(index) <= 1 && _ws.tabIsDirty(index)) {
      final id = _ws.tabId(index);
      if (!await _settleUnsaved(index) || !mounted) return false;
      final now = _ws.tabIndexOf(id);
      if (now == null) return false;
      index = now;
    }
    if (index == _ws.activeTab) _closeBrowser();
    final group = _ws.focusedView;
    _changeTabs(() {
      if (_ws.groupTabs(group).contains(index)) {
        _ws.closeInGroup(group, index);
      } else {
        _ws.closeTab(index);
      }
    });
    _tabViews.removeWhere((id, _) => _ws.tabIndexOf(id) == null);
    final shown = _viewTabs();
    _tabZooms.removeWhere((pair, _) => !shown.contains(pair));
    // Closed: its kept changes go now, so it can't come back.
    _keepNow();
    return true;
  }

  void _moveTab(int from, int to) {
    _ws.moveTab(from, to);
    setState(() {});
  }

  /// Runs a change of tabs: what the active tab showed is kept, and the
  /// tab active afterwards shows what it showed before (a new tab starts
  /// at the top). Rethrows what `change` throws, with nothing changed.
  void _changeTabs(void Function() change) {
    if (_preedit.isNotEmpty) _commitIme();
    final before = _ws.tabId(_ws.activeTab);
    final group = _ws.groupId(_ws.focusedView);
    final texts = _tabSearch == null ? '' : _tabTexts();
    final mine = _ViewScroll(before, _topLine, _topOffset, _scrollX);
    _tabViews[before] = _TabView(
      _topLine,
      _topOffset,
      _temporaryMark,
      _search?.saved(_query.text, _replacement.text),
    );
    try {
      _keepZooms(change);
    } finally {
      final now = _ws.tabId(_ws.activeTab);
      final view = _tabViews.remove(now);
      // Editing in another group: the one left keeps its place, and the
      // editor takes up where this one was.
      final nowGroup = _ws.groupId(_ws.focusedView);
      _ViewScroll? there;
      if (nowGroup != group) {
        if (group != null) _scrolls[group] = mine;
        there = _scrolls.remove(nowGroup);
        if (there?.tabId != now) there = null;
      }
      _topLine = there?.topLine ?? view?.topLine ?? 0;
      _topOffset = there?.topOffset ?? view?.topOffset ?? 0;
      if (there != null) _scrollX = there.scrollX;
      _temporaryMark = view?.temporaryMark ?? false;
      _restoreSearch(view?.search);
      if (_tabSearch != null && _tabTexts() != texts) _tabsChanged();
      _revealCursor = there == null && view == null;
      _goalX = null;
      _message = null;
      _clearLayout();
      setState(() {});
      _focusEditor();
    }
  }

  /// Back to typing in the text, after this frame; not if a menu or a
  /// dialog opened meanwhile (such as Move to… from a tab's menu), which
  /// needs the keys: closing it brings the focus back.
  void _focusEditor() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || _browser != null) return;
    if (ModalRoute.of(context)?.isCurrent ?? true) _focus.requestFocus();
  });

  /// Closing the window: asks first if any tab has unsaved changes.
  Future<AppExitResponse> _onExitRequested() async =>
      await confirmQuit() ? AppExitResponse.exit : AppExitResponse.cancel;

  /// Whether the app may quit: yes if nothing is unsaved, else the
  /// answer to "quit anyway?".
  @visibleForTesting
  Future<bool> confirmQuit() async {
    // Kept changes come back next time: only the others are asked about.
    _keepNow();
    final dirty = [
      for (var i = 0; i < _ws.tabCount; i++)
        if (_ws.tabIsDirty(i) && !_isKept(i)) i,
    ];
    // The active tab first, then the others in order.
    final ids = [
      for (final i in [
        if (dirty.contains(_ws.activeTab)) _ws.activeTab,
        ...dirty.where((i) => i != _ws.activeTab),
      ])
        _ws.tabId(i),
    ];
    for (final id in ids) {
      final index = _ws.tabIndexOf(id);
      if (index == null || !_ws.tabIsDirty(index) || _isKept(index)) continue;
      if (!await _settleUnsaved(index) || !mounted) return false;
    }
    return true;
  }

  /// Before a tab with unsaved changes closes (alone or as the app
  /// quits): shows it and asks Cancel, Discard or Save. True if it may
  /// close: discarded, or saved (an untitled tab through Save as, the
  /// close going on once it is saved there).
  Future<bool> _settleUnsaved(int index) async {
    _reveal(index);
    final choice = await askSaveChanges(context, widget.tr, _tabLabel(index));
    if (!mounted) return false;
    switch (choice) {
      case SaveChoice.cancel:
        _focusEditor();
        return false;
      case SaveChoice.discard:
        return true;
      case SaveChoice.save:
        final id = _ws.tabId(_ws.activeTab);
        if (_ws.tabPath(_ws.activeTab) == null) {
          await _openSaveAs();
          if (!mounted) return false;
          // No browser: saved in the platform's dialog, or not at all
          // (cancelled, failed, or the browser could not open).
          if (_browser == null) {
            final now = _ws.tabIndexOf(id);
            return now != null &&
                _ws.tabPath(now) != null &&
                !_ws.tabIsDirty(now);
          }
          _finishSaveAs();
          final waiter = Completer<bool>();
          _saveAsWaiter = (id, waiter);
          return waiter.future;
        }
        await _save();
        final now = _ws.tabIndexOf(id);
        return mounted && now != null && !_ws.tabIsDirty(now);
    }
  }

  /// A close waiting on Save as: the tab's id, and whether it was saved
  /// once the browser closes.
  (int, Completer<bool>)? _saveAsWaiter;

  /// Tells a close waiting on Save as whether its tab was saved.
  void _finishSaveAs() {
    final waiter = _saveAsWaiter;
    if (waiter == null) return;
    _saveAsWaiter = null;
    final (id, done) = waiter;
    final index = _ws.tabIndexOf(id);
    done.complete(
      index != null && _ws.tabPath(index) != null && !_ws.tabIsDirty(index),
    );
  }

  /// Keys for tabs, find and go to line, wherever the focus is (the
  /// text, the find bar or the browser).
  KeyEventResult _onTabKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _preedit.isNotEmpty) {
      return KeyEventResult.ignored;
    }
    return _tabKey(KeyPress.from(event))
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// A key, from the keyboard or the key bar, as the keyboard's keys act
  /// on the editor: tabs, find, zoom and the like first, then the
  /// editor's own keys. True if it did something.
  bool runKey(KeyPress press) {
    if (_preedit.isNotEmpty) return false;
    return _tabKey(press) || _editKey(press);
  }

  /// The keys of [_onTabKey]; true if `press` was one.
  bool _tabKey(KeyPress press) {
    final shift = press.shift;
    // Shift+F10 is the right-click menu, in the text.
    if (press.key == LogicalKeyboardKey.f10 && !shift) {
      _showHelp();
      return true;
    }
    if (widget.window != null && press.key == LogicalKeyboardKey.f11) {
      _toggleFullscreen();
      return true;
    }
    if (press.key == LogicalKeyboardKey.f6 && _split) {
      _nextView(press.shift ? -1 : 1);
      return true;
    }
    if (press.key == LogicalKeyboardKey.f4 &&
        !press.ctrl &&
        !press.alt &&
        (_tabSearch?.query.isNotEmpty ?? false)) {
      _stepTabMatch(shift ? -1 : 1);
      return true;
    }
    if (!press.ctrl || press.alt) return false;
    switch (press.key) {
      case LogicalKeyboardKey.keyT:
        _newTab();
      case LogicalKeyboardKey.keyO:
        _openOpen();
      case LogicalKeyboardKey.keyW:
        _closeTab(_ws.activeTab);
      case LogicalKeyboardKey.tab:
        _cycleTab(shift ? -1 : 1);
      // Ctrl+1 to Ctrl+9, on the row of digits or the number pad.
      case final key when !shift && _tabDigit(key) != null:
        _numberedTab(_tabDigit(key)!);
      // Not over the file browser, which has the text's place.
      case LogicalKeyboardKey.keyF when shift && _browser == null:
        _openTabSearch();
      case LogicalKeyboardKey.keyF when _browser == null:
        _openFind(replace: false);
      case LogicalKeyboardKey.keyR when _browser == null:
        // A locked document can be searched but not changed.
        if (!_blocked()) _openFind(replace: true);
      case LogicalKeyboardKey.keyG when _browser == null:
        _goToLine();
      case LogicalKeyboardKey.keyH:
        _showHelp();
      case LogicalKeyboardKey.keyQ:
        _quit();
      case LogicalKeyboardKey.backslash when _browser == null:
        _ctrlBackslash();
      // The character typed first, where the platform tells it with Ctrl.
      case _ when press.character == '=' || press.character == '+':
        _zoomBy(1);
      case LogicalKeyboardKey.equal ||
          LogicalKeyboardKey.add ||
          LogicalKeyboardKey.numpadAdd:
        _zoomBy(1);
      case LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract:
        _zoomBy(-1);
      // Shift+0 is "=" on Spanish and other keyboards; on others it is
      // ")" and Ctrl+Shift+0 means nothing else.
      case LogicalKeyboardKey.digit0 when shift:
        _zoomBy(1);
      case LogicalKeyboardKey.digit0 || LogicalKeyboardKey.numpad0:
        _zoomBy(0);
      default:
        return false;
    }
    return true;
  }

  /// The keys 1 to 9 above the letters.
  static const _digitKeys = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  /// The same on the number pad.
  static const _numpadKeys = [
    LogicalKeyboardKey.numpad1,
    LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3,
    LogicalKeyboardKey.numpad4,
    LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6,
    LogicalKeyboardKey.numpad7,
    LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9,
  ];

  /// The digit 1 to 9 that `key` types, else null.
  static int? _tabDigit(LogicalKeyboardKey key) {
    final i = _digitKeys.indexOf(key);
    if (i >= 0) return i + 1;
    final j = _numpadKeys.indexOf(key);
    return j >= 0 ? j + 1 : null;
  }

  // ------------------------------------------------------------ keys

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    _trackpad.stop();
    // While composing, keys belong to the input method.
    if (_preedit.isNotEmpty) return KeyEventResult.ignored;
    return _editKey(KeyPress.from(event))
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// The editor's own keys: moving, selecting, editing, copying. True if
  /// `press` was one; other keys (characters) reach the document through
  /// the input method.
  bool _editKey(KeyPress press) {
    final ctrl = press.ctrl;
    final shift = press.shift;
    final alt = press.alt;
    final key = press.key;

    void move(Motion motion) => _move(motion, select: shift);
    void vertical(int rows) => _moveRows(rows, select: shift);

    // The Menu key and Shift+F10: the right-click menu, at the cursor.
    if (key == LogicalKeyboardKey.contextMenu ||
        key == LogicalKeyboardKey.f10 && shift && !ctrl && !alt) {
      _menuAtCursor();
      return true;
    }

    if (alt && shift && !ctrl) {
      final dir = switch (key) {
        LogicalKeyboardKey.arrowUp => BlockMove.up,
        LogicalKeyboardKey.arrowDown => BlockMove.down,
        LogicalKeyboardKey.arrowLeft => BlockMove.left,
        LogicalKeyboardKey.arrowRight => BlockMove.right,
        _ => null,
      };
      if (dir != null) {
        // A column selection, started at the cursor if there is none.
        _temporaryMark = false;
        _ws.moveBlockHead(dir);
        _moved();
        return true;
      }
    }

    if (alt && !ctrl) {
      switch (key) {
        case LogicalKeyboardKey.keyB:
          move(Motion.wordLeft);
        case LogicalKeyboardKey.keyF:
          move(Motion.wordRight);
        case LogicalKeyboardKey.keyM:
          move(Motion.lineMiddle);
        case LogicalKeyboardKey.keyP:
          _pathMenuAtCursor();
        case LogicalKeyboardKey.keyZ:
          _toggleWrap();
        case LogicalKeyboardKey.keyW:
          _copyWord();
        case LogicalKeyboardKey.keyL:
          _copyLine(0);
        case LogicalKeyboardKey.arrowUp:
          _copyLine(-1);
        case LogicalKeyboardKey.arrowDown:
          _copyLine(1);
        default:
          return false;
      }
      return true;
    }

    if (ctrl && !alt) {
      switch (key) {
        case LogicalKeyboardKey.arrowLeft:
          move(Motion.wordLeft);
        case LogicalKeyboardKey.arrowRight:
          move(Motion.wordRight);
        case LogicalKeyboardKey.home:
          move(Motion.documentStart);
        case LogicalKeyboardKey.end:
          move(Motion.documentEnd);
        case LogicalKeyboardKey.keyZ:
          _undo();
        case LogicalKeyboardKey.keyY:
          _redo();
        case LogicalKeyboardKey.keyX:
          _cut();
        case LogicalKeyboardKey.keyD:
          _duplicateLines();
        case LogicalKeyboardKey.keyE:
          _deleteLines();
        case LogicalKeyboardKey.keyA:
          _selectAll();
        case LogicalKeyboardKey.keyK:
          _toggleMark();
        case LogicalKeyboardKey.keyB:
          _toggleBlock();
        case LogicalKeyboardKey.keyC:
          _copySelection();
        case LogicalKeyboardKey.keyV:
          _paste();
        case LogicalKeyboardKey.keyL:
          _toggleReadOnly();
        case LogicalKeyboardKey.keyS when shift:
          _openSaveAs();
        case LogicalKeyboardKey.keyS:
          _save();
        default:
          return false;
      }
      return true;
    }

    switch (key) {
      case LogicalKeyboardKey.arrowLeft:
        move(Motion.left);
      case LogicalKeyboardKey.arrowRight:
        move(Motion.right);
      case LogicalKeyboardKey.arrowUp:
        vertical(-1);
      case LogicalKeyboardKey.arrowDown:
        vertical(1);
      case LogicalKeyboardKey.pageUp:
        _page(-1, select: shift);
      case LogicalKeyboardKey.pageDown:
        _page(1, select: shift);
      case LogicalKeyboardKey.home:
        move(Motion.lineStart);
      case LogicalKeyboardKey.end:
        move(Motion.lineEnd);
      case LogicalKeyboardKey.backspace:
        _deleteBackward();
      case LogicalKeyboardKey.delete:
        _deleteForward();
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        if (_blocked()) break;
        if (!_replaceSelection('\n')) _ws.insert('\n');
        _edited();
      case LogicalKeyboardKey.f8:
        _toggleMark();
      case LogicalKeyboardKey.escape:
        _ws.clearBlock();
        _beforeMove(false);
        _moved();
        if (_window?.fullscreen ?? false) _toggleFullscreen();
      // Tab inserts nothing, as in the console, and keeps the focus here.
      case LogicalKeyboardKey.tab:
        break;
      default:
        // Characters reach the document through the input method.
        return false;
    }
    return true;
  }

  // ------------------------------------------------------------ pointer

  /// Two presses on the same character this close together are a
  /// double click, as in the console.
  static const _doubleClick = Duration(milliseconds: 400);

  /// Within this distance a finger is tapping, not scrolling.
  static const _touchSlop = 8.0;

  // The pointer that is down: a mouse or pen selects from `_anchor`; a
  // finger scrolls once it moves past the slop, else it taps.
  int? _pointer;
  bool _touch = false;
  Offset _downAt = Offset.zero;
  bool _touchScrolling = false;
  int? _anchor;

  /// Whether the mouse is drawing a column selection (Alt+drag).
  var _blockDrag = false;
  int? _lastClickPos;
  Duration _lastClickTime = Duration.zero;

  /// Waits for a finger held still: a long press.
  Timer? _longPress;

  /// The finger down now made a long press, so its lift isn't a tap.
  bool _longPressed = false;

  /// Where the pointer down is now.
  Offset _lastAt = Offset.zero;

  /// The first finger of a pinch that ended, still down: it starts no
  /// new pinch.
  int? _pinchDone;

  void _onPointerDown(PointerDownEvent e) {
    _trackpad.stop();
    final first = _pointer;
    if (first != null) {
      // A second finger beside the first: a pinch.
      if (_touch &&
          e.kind == PointerDeviceKind.touch &&
          !_pinching &&
          _pinchDone != first) {
        _startPinch(e, _lastAt);
      }
      return;
    }
    if (_focus.hasFocus) {
      // Already focused, so the focus listener won't run: ask for the
      // on-screen keyboard again (it may have been hidden, or Android may
      // have ignored the request made at start). Unless it is to come
      // only when asked for.
      _openInput(show: _keyboardOnTap);
      if (_keyboardOnTap) _input?.show();
    } else {
      _focus.requestFocus();
    }
    _pointer = e.pointer;
    _pinchDone = null;
    _touch = e.kind == PointerDeviceKind.touch;
    _downAt = e.localPosition;
    _lastAt = e.localPosition;
    _touchScrolling = false;
    _longPressed = false;
    _longPress?.cancel();
    if (_touch) {
      final at = e.position;
      _longPress = Timer(kLongPressTimeout, () => _onLongPress(at));
      return;
    }
    if (e.buttons == kSecondaryMouseButton) {
      _onRightClick(_positionAt(e.localPosition), e.position);
      return;
    }
    if (e.buttons != kPrimaryButton) return;
    if (HardwareKeyboard.instance.isAltPressed) {
      // Alt+drag draws a column selection.
      final (line, col) = _lineColAt(e.localPosition);
      _beforeMove(false);
      _ws.startBlockAt(line, col);
      _blockDrag = true;
      _moved();
      return;
    }
    // A mouse or pen acts at once: the cursor moves, and a drag from here
    // selects.
    _click(_positionAt(e.localPosition), e.timeStamp);
  }

  /// A click (mouse down, or a finger lifted without scrolling) at `pos`:
  /// moves the cursor, or selects the word on a double click.
  void _click(int pos, Duration time) {
    final isDouble =
        pos == _lastClickPos && time - _lastClickTime < _doubleClick;
    _lastClickPos = pos;
    _lastClickTime = time;
    if (isDouble) {
      final range = _ws.wordRangeAt(pos);
      if (range != null) {
        _ws.setMark(range.$1);
        _ws.cursor = range.$2;
        _temporaryMark = true;
      }
      _anchor = null;
      _lastClickPos = null; // a third click starts over
      _moved();
      return;
    }
    _beforeMove(false);
    _ws.clearBlock();
    _ws.cursor = pos;
    _anchor = _touch ? null : pos;
    _moved();
  }

  /// A right-click: outside the selection it moves the cursor there
  /// first; then the menu.
  void _onRightClick(int pos, Offset at) {
    final mark = _ws.mark;
    final cursor = _ws.cursor;
    final inside =
        _ws.hasBlock ||
        _hasSelection &&
            pos >= math.min(mark!, cursor) &&
            pos <= math.max(mark, cursor);
    if (!inside) {
      _beforeMove(false);
      _ws.cursor = pos;
      _moved();
    }
    _showContextMenu(at, word: pos);
  }

  /// A finger held still: selects the word under it, then the menu.
  void _onLongPress(Offset at) {
    if (_pointer == null || _touchScrolling || !mounted) return;
    _longPressed = true;
    final pressed = _positionAt(_downAt);
    final range = _ws.wordRangeAt(pressed);
    if (range != null) {
      _ws.setMark(range.$1);
      _ws.cursor = range.$2;
      _temporaryMark = true;
      _moved();
    }
    _showContextMenu(at, word: pressed);
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (_pinching && (e.pointer == _pointer || e.pointer == _pinchPointer)) {
      _pinchMove(e);
      return;
    }
    if (e.pointer != _pointer) return;
    _lastAt = e.localPosition;
    if (_touch) {
      if (!_touchScrolling &&
          !_longPressed &&
          (e.localPosition - _downAt).distance > _touchSlop) {
        _touchScrolling = true;
        _longPress?.cancel();
      }
      if (_touchScrolling) {
        setState(() => _scrollBy(-e.delta.dy));
        _scrollSideways(-e.delta.dx);
      }
      return;
    }
    if (_blockDrag) {
      final (line, col) = _lineColAt(e.localPosition);
      _ws.setBlockHead(line, col);
      _moved();
      return;
    }
    final anchor = _anchor;
    if (anchor == null) return;
    final pos = _positionAt(e.localPosition);
    if (pos == _ws.cursor) return;
    if (_ws.mark == null) {
      _ws.setMark(anchor);
      _temporaryMark = true;
    }
    // Dragging past the top or bottom scrolls, as the cursor stays in view.
    _ws.cursor = pos;
    _moved();
  }

  void _onPointerUp(PointerUpEvent e) {
    if (_pinching && (e.pointer == _pointer || e.pointer == _pinchPointer)) {
      _endPinch();
      // The finger left down, if it is the first, is done too.
      _pinchDone = _pointer;
      if (e.pointer == _pointer) _pointer = null;
      return;
    }
    if (e.pointer != _pointer) return;
    _longPress?.cancel();
    if (_touch && !_touchScrolling && !_longPressed) {
      _click(_positionAt(e.localPosition), e.timeStamp);
    }
    _pointer = null;
    _anchor = null;
    _blockDrag = false;
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (_pinching && (e.pointer == _pointer || e.pointer == _pinchPointer)) {
      _endPinch();
      _pinchDone = _pointer;
      if (e.pointer == _pointer) _pointer = null;
      return;
    }
    if (e.pointer != _pointer) return;
    _longPress?.cancel();
    _pointer = null;
    _anchor = null;
    _blockDrag = false;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    _trackpad.stop();
    final keys = HardwareKeyboard.instance;
    // Ctrl+wheel zooms: up in, down out, a step a notch.
    if (keys.isControlPressed || keys.isMetaPressed) {
      final dy = event.scrollDelta.dy;
      if (dy != 0) _zoomBy(dy < 0 ? 1 : -1);
      return;
    }
    final delta = event.scrollDelta;
    // Shift+wheel, or a trackpad's sideways swipe, scrolls sideways.
    if (!_wrap && (delta.dx != 0 || keys.isShiftPressed)) {
      _scrollSideways(delta.dx != 0 ? delta.dx : delta.dy);
      return;
    }
    setState(() => _scrollBy(delta.dy));
  }

  /// Two fingers on a touchpad: they scroll, glide on after a quick
  /// swipe, and a pinch zooms, snapping to the nearest step at its end.
  late final _trackpad = TrackpadGesture(
    onScroll: (delta) {
      if (!mounted) return;
      setState(() => _scrollBy(delta.dy));
      _scrollSideways(delta.dx);
    },
    onZoomStart: () => _pinchZoom = _zoom,
    onZoom: (scale) {
      if (!mounted) return;
      _setZoom(
        (_pinchZoom * scale).round().clamp(zoomSteps.first, zoomSteps.last),
      );
    },
    onZoomEnd: () {
      if (!mounted) return;
      _setZoom(_nearestStep(_zoom));
      _sayZoom();
    },
  );

  // ------------------------------------------------------------ input method

  /// Connects to the input method, and with `show` asks for the
  /// on-screen keyboard.
  void _openInput({bool show = true}) {
    if (_input?.attached ?? false) return;
    // A phone's keyboard may suggest, correct and take voice; a desktop
    // input method is left as it was.
    final suggest = touchPlatform && _suggestions;
    _input = TextInput.attach(
      this,
      TextInputConfiguration(
        // Windows won't connect a client that doesn't name its window.
        viewId: View.of(context).viewId,
        inputType: TextInputType.multiline,
        inputAction: TextInputAction.newline,
        enableDeltaModel: true,
        autocorrect: suggest,
        enableSuggestions: suggest,
      ),
    );
    _imeSent = null;
    _syncInputMethod();
    if (show) _input!.show();
  }

  // The input method sees part of the document, as a text field would
  // show it: the cursor's line, at most [_imeAround] characters each side
  // of the cursor, with the cursor or a selection, and the text being
  // composed (the preedit, not in the document yet) at the cursor. What it
  // does to that text (typing, a word replaced by a suggestion or a
  // correction, a sentence from voice, the cursor moved) is done to the
  // document; what the editor does (keys, taps, undo) is sent to it after
  // the frame.

  /// The window's start in the document, and its text without the
  /// preedit, as last given to the input method.
  int _imeBase = 0;
  String _imeDoc = '';

  /// What was last sent, to send only changes.
  TextEditingValue? _imeSent;

  /// Whether the input method's composing region is text already in the
  /// document, which it marked to offer suggestions for (Gboard does, on
  /// a word the cursor goes into), and not text being typed.
  bool _composingInDoc = false;
  static const _imeAround = 1000;

  /// The window the input method should see now: its start, its text
  /// without the preedit, and the value with it.
  (int, String, TextEditingValue) _imeWindow() {
    final cursor = _ws.cursor;
    final line = _ws.cursorLineCol.$1;
    final lineStart = _ws.lineStart(line);
    final lineText = _text(line);
    final lineEnd = lineStart + lineText.runes.length;
    final start = math.max(lineStart, cursor - _imeAround);
    final end = math.min(lineEnd, cursor + _imeAround);
    final from = charToUtf16(lineText, start - lineStart);
    final doc = lineText.substring(
      from,
      charToUtf16(lineText, end - lineStart),
    );
    final at = charToUtf16(doc, cursor - start);
    final mark = _ws.mark;
    if (_preedit.isNotEmpty) {
      final composed = _preedit.length;
      return (
        start,
        doc,
        TextEditingValue(
          text: doc.substring(0, at) + _preedit + doc.substring(at),
          selection: TextSelection.collapsed(offset: at + composed),
          composing: TextRange(start: at, end: at + composed),
        ),
      );
    }
    // A selection that typing replaces, inside the window, is the input
    // method's selection; the F8 mark and a column selection aren't.
    final selected =
        _temporaryMark &&
        !_ws.hasBlock &&
        mark != null &&
        mark >= start &&
        mark <= end;
    return (
      start,
      doc,
      TextEditingValue(
        text: doc,
        selection: selected
            ? TextSelection(
                baseOffset: charToUtf16(doc, mark - start),
                extentOffset: at,
              )
            : TextSelection.collapsed(offset: at),
      ),
    );
  }

  /// Gives the input method the document as it is now, if that changed.
  @visibleForTesting
  void syncInputMethod() => _syncInputMethod();

  void _syncInputMethod() {
    var (base, doc, value) = _imeWindow();
    if (_composingInDoc) {
      // Its marked word stays marked while nothing else changed.
      if (_sameValue(value, _ime.copyWith(composing: TextRange.empty))) {
        value = value.copyWith(composing: _ime.composing);
      } else {
        _composingInDoc = false;
      }
    }
    _imeBase = base;
    _imeDoc = doc;
    _ime = value;
    final input = _input;
    if (input == null || !input.attached) return;
    final sent = _imeSent;
    if (sent != null && _sameValue(value, sent)) return;
    _imeSent = value;
    input.setEditingState(value);
  }

  @override
  TextEditingValue get currentTextEditingValue => _ime;

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> deltas) {
    if (_readOnly) {
      // Nothing typed reaches a locked document: the input method is
      // given the text as it is again. A letter with the key bar's Ctrl
      // or Alt is still a command, as Ctrl+L, which unlocks it.
      final typed = [
        for (final delta in deltas)
          switch (delta) {
            TextEditingDeltaInsertion(:final textInserted) => textInserted,
            TextEditingDeltaReplacement(:final replacementText) =>
              replacementText,
            _ => '',
          },
      ].join();
      final command = _barCommand && typed.isNotEmpty
          ? KeyPress.forCharacter(
              typed,
              ctrl: _barCtrl != Sticky.off,
              shift: _barShift != Sticky.off,
              alt: _barAlt != Sticky.off,
            )
          : null;
      _imeSent = null;
      if (command != null) {
        runKey(command);
        _barRelease();
      } else if (typed.isNotEmpty ||
          deltas.any((d) => d is! TextEditingDeltaNonTextUpdate)) {
        _blocked();
      }
      _syncInputMethod();
      return;
    }
    var value = _ime;
    for (final delta in deltas) {
      try {
        value = delta.apply(value);
      } on Object {
        // Out of step with the input method: Backspace past what it was
        // given deletes in the document; anything else starts again from
        // the document as it is.
        if (delta is TextEditingDeltaDeletion) {
          final count = delta.deletedRange.end - delta.deletedRange.start;
          if (!_replaceSelection('')) _ws.deleteBackward(count);
          _edited();
        }
        _imeSent = null;
        _syncInputMethod();
        return;
      }
    }
    _takeInput(value);
  }

  @override
  void updateEditingValue(TextEditingValue value) {
    // Only used without the delta model, which this client asks for.
    if (_readOnly) {
      _imeSent = null;
      _syncInputMethod();
      return;
    }
    _takeInput(value);
  }

  /// Does to the document what the input method did to its window: the
  /// text it changed (one change: typing, a deletion, a word replaced),
  /// the text it is composing, and where it put the cursor.
  void _takeInput(TextEditingValue value) {
    final composing = value.composing;
    final marked = composing.isValid && !composing.isCollapsed;
    // Text marked in place, or still the word marked before, is in the
    // document; text typed as composing is the preedit.
    final inDoc =
        marked &&
        _preedit.isEmpty &&
        (_composingInDoc || value.text == _ime.text);
    final hasComposing = marked && !inDoc;
    final doc = hasComposing
        ? value.text.replaceRange(composing.start, composing.end, '')
        : value.text;
    final preedit = hasComposing ? composing.textInside(value.text) : '';
    var edited = false;

    // The changed part: what is left after the common start and end.
    final old = _imeDoc;
    var a = 0;
    final shortest = math.min(old.length, doc.length);
    while (a < shortest && old.codeUnitAt(a) == doc.codeUnitAt(a)) {
      a++;
    }
    var oldEnd = old.length, newEnd = doc.length;
    while (oldEnd > a &&
        newEnd > a &&
        old.codeUnitAt(oldEnd - 1) == doc.codeUnitAt(newEnd - 1)) {
      oldEnd--;
      newEnd--;
    }
    // Not between the two halves of a character.
    while (a > 0 && (_lowSurrogate(old, a) || _lowSurrogate(doc, a))) {
      a--;
    }
    while (oldEnd < old.length &&
        newEnd < doc.length &&
        (_lowSurrogate(old, oldEnd) || _lowSurrogate(doc, newEnd))) {
      oldEnd++;
      newEnd++;
    }
    final changed = oldEnd > a || newEnd > a;
    if (changed) {
      final start = _imeBase + utf16ToChar(old, a);
      final end = _imeBase + utf16ToChar(old, oldEnd);
      final text = doc.substring(a, newEnd);
      final cursor = _ws.cursor;
      final selection = _ws.mark == null
          ? null
          : (math.min(_ws.mark!, cursor), math.max(_ws.mark!, cursor));
      if (start == end && start == cursor) {
        // Typed at the cursor: with the key bar's Ctrl or Alt on, a
        // letter is a command.
        final command = _barCommand
            ? KeyPress.forCharacter(
                text,
                ctrl: _barCtrl != Sticky.off,
                shift: _barShift != Sticky.off,
                alt: _barAlt != Sticky.off,
              )
            : null;
        if (command != null) {
          runKey(command);
          _barRelease();
          // The letter wasn't typed: the input method gets the document
          // back, and its cursor (past the letter) isn't taken.
          _imeSent = null;
          _syncInputMethod();
          return;
        } else if (!_replaceSelection(text)) {
          _ws.insert(text);
        }
      } else if (text.isEmpty && end == cursor) {
        // Backspace.
        if (!_replaceSelection('')) _ws.deleteBackward(end - start);
      } else if (_temporaryMark && selection == (start, end)) {
        // The selection replaced.
        _replaceSelection(text);
      } else {
        // A word replaced (a suggestion, a correction), or text changed
        // away from the cursor: one undo step.
        if (_temporaryMark) {
          _ws.clearMark();
          _temporaryMark = false;
        }
        _ws.replaceRange(start, end, text);
      }
      edited = true;
    }

    // Where the input method put the cursor (or a selection), unless it
    // is in the text being composed: the preedit is drawn at the cursor.
    final sel = value.selection;
    if (sel.isValid && !_ws.hasBlock) {
      int toDoc(int offset) => !hasComposing || offset <= composing.start
          ? offset
          : offset >= composing.end
          ? offset - (composing.end - composing.start)
          : composing.start;
      final count = doc.length;
      int pos(int offset) =>
          _imeBase + utf16ToChar(doc, toDoc(offset).clamp(0, count));
      final base = pos(sel.baseOffset), extent = pos(sel.extentOffset);
      if (base == extent) {
        if (extent != _ws.cursor || (_temporaryMark && _ws.mark != null)) {
          if (_temporaryMark) {
            _ws.clearMark();
            _temporaryMark = false;
          }
          _ws.cursor = extent;
          if (!edited) _moved();
        }
      } else if (base != _ws.mark || extent != _ws.cursor) {
        _ws.setMark(base);
        _ws.cursor = extent;
        _temporaryMark = true;
        if (!edited) _moved();
      }
    }

    _ime = value;
    _imeDoc = doc;
    _composingInDoc = inDoc;
    // It already has this.
    _imeSent = value;
    if (preedit != _preedit) {
      _preedit = preedit;
      _preeditPainter?.dispose();
      _preeditPainter = null;
      edited = true;
    }
    if (edited) _edited();
  }

  /// Whether two values say the same: text, selection and composing
  /// region (not which side of a line break the caret leans to).
  static bool _sameValue(TextEditingValue a, TextEditingValue b) =>
      a.text == b.text &&
      a.selection.baseOffset == b.selection.baseOffset &&
      a.selection.extentOffset == b.selection.extentOffset &&
      a.composing == b.composing;

  /// Whether `s[i]` is the second half of a character (none past the
  /// end).
  static bool _lowSurrogate(String s, int i) {
    if (i >= s.length) return false;
    final c = s.codeUnitAt(i);
    return c >= 0xDC00 && c <= 0xDFFF;
  }

  /// Ends composing: the preedit goes into the document as it is (before
  /// a key, a tap or a change of tab), and the input method is told.
  void _commitIme() {
    if (_preedit.isEmpty) return;
    final text = _preedit;
    _preedit = '';
    _preeditPainter?.dispose();
    _preeditPainter = null;
    if (!_readOnly && !_replaceSelection(text)) _ws.insert(text);
    _imeSent = null;
    _syncInputMethod();
    _edited();
  }

  @override
  void performAction(TextInputAction action) {
    if (action == TextInputAction.newline && _preedit.isEmpty) {
      if (_blocked()) return;
      if (!_replaceSelection('\n')) _ws.insert('\n');
      _edited();
    }
  }

  @override
  void connectionClosed() {
    _input = null;
    if (_preedit.isNotEmpty) {
      _preedit = '';
      _edited();
    }
  }

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  void removeTextPlaceholder() {}

  @override
  void showToolbar() {}

  @override
  void didChangeInputControl(
    TextInputControl? oldControl,
    TextInputControl? newControl,
  ) {}

  @override
  void performSelector(String selectorName) {}

  @override
  void insertContent(KeyboardInsertedContent content) {}

  /// Tells the input method where the caret is, so its candidate window
  /// opens next to it.
  void _placeInputMethod() {
    final input = _input;
    final box = _areaKey.currentContext?.findRenderObject() as RenderBox?;
    final caret = _caretRect;
    if (input == null || !input.attached || box == null || !box.hasSize) {
      return;
    }
    input.setEditableSizeAndTransform(box.size, box.getTransformTo(null));
    if (caret != null) {
      input.setCaretRect(caret);
      input.setComposingRect(caret);
    }
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    _keepLayout();
    final name = _tabLabel(_ws.activeTab);
    final browser = _browser;
    final scheme = Theme.of(context).colorScheme;
    _useColors(scheme);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: _body(name, browser, scheme),
    );
  }

  /// Android's back: closes the browser or the find bar, else quits,
  /// asking first if anything is unsaved.
  Future<void> _onBack() async {
    if (_browser != null) {
      _closeBrowser();
    } else if (_tabSearch != null && !_tabSearchHidden) {
      _closeTabSearch();
    } else if (_search != null) {
      _closeFind();
    } else {
      await _quit();
    }
  }

  /// Ends a desktop app; tests, which may not exit, replace it.
  @visibleForTesting
  static Future<void> Function() exitApp = quitApp;

  /// Ctrl+Q and the menu's Quit: asks first if anything is unsaved. A
  /// phone closes as with back; a desktop exits without asking again.
  Future<void> _quit() async {
    if (!canQuit || !await confirmQuit()) return;
    if (touchPlatform) {
      _releaseUnsaved();
      await SystemNavigator.pop();
    } else {
      await exitApp();
    }
  }

  Widget _body(String name, FileBrowser? browser, ColorScheme scheme) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onTabKey,
      child: LayoutBuilder(
        builder: (context, constraints) =>
            _column(name, browser, scheme, constraints.maxHeight),
      ),
    );
  }

  Widget _column(
    String name,
    FileBrowser? browser,
    ColorScheme scheme,
    double height,
  ) {
    final band = _keyboardBand(height);
    // Not over the file browser, as the find bar.
    final tabSearch =
        _tabSearch != null && !_tabSearchHidden && browser == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A phone has the menus behind ⋮ on the tab strip.
        if (!touchPlatform) AppMenuBar(groups: _menuGroups()),
        // Each group has its own tab strip.
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              _grid(browser),
              if (tabSearch && touchPlatform) _tabSearchPanel(),
            ],
          ),
        ),
        if (tabSearch && !touchPlatform) ...[
          _tabSearchEdge(height * 0.6, scheme),
          SizedBox(
            height: math.min(_tabSearchHeight, height * 0.6),
            child: _tabSearchPanel(),
          ),
        ],
        if (_search != null && browser == null)
          FindBar(
            tr: widget.tr,
            query: _query,
            replacement: _replacement,
            queryFocus: _queryFocus,
            replacementFocus: _replacementFocus,
            replace: _search!.replace,
            counter: _counter(),
            onQueryChanged: _queryChanged,
            onNext: () => _step(1),
            onPrevious: () => _step(-1),
            onReplace: _replaceOne,
            onReplaceAll: _replaceAll,
            onAllTabs: _findBarInTabs,
            onClose: _closeFind,
          ),
        Material(
          color: scheme.surfaceContainerHigh,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _message ?? _statusText(name),
                    key: const Key('status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
                // This tab's own zoom, when not the default's: a click
                // puts it back.
                if (!touchPlatform && _zoom != _defaultZoom)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 12),
                    child: Tooltip(
                      message: widget.tr('zoom-indicator-tip'),
                      child: InkWell(
                        key: const Key('zoom-indicator'),
                        onTap: () => _zoomBy(0),
                        child: Text(
                          '$_zoom%',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                  ),
                // Phones have Help in the ⋮ menu, and need the width.
                if (!touchPlatform)
                  Text(
                    widget.tr('status-help-hint'),
                    key: const Key('help-hint'),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: scheme.outline),
                  ),
              ],
            ),
          ),
        ),
        // Not over the file browser, which has its own keys.
        if (_keyBarShown && _browser == null)
          KeyBar(tr: widget.tr, rows: _keyBarRows(), onRelease: _barRelease),
        if (band > 0) _keyboardSpaceBand(band, scheme),
      ],
    );
  }

  /// The status line when no message is showing: the open panel's
  /// keys, or the file's name.
  String _statusText(String name) {
    final browser = _browser;
    if (browser != null) {
      return widget.tr(
        browser.mode == BrowserMode.save
            ? 'browser-hint-save'
            : 'browser-hint-open',
      );
    }
    final search = _search;
    if (search != null) {
      // The console's hint, without its brackets.
      return widget
          .tr(search.replace ? 'replace-hint' : 'find-hint')
          .replaceAll(RegExp(r'^\[|\]$'), '');
    }
    final encoding = _ws.tabEncoding(_ws.activeTab);
    final tag = [
      if (_readOnly) widget.tr('status-read-only-tag'),
      if (encoding != TextEncoding.utf8)
        widget.tr('status-encoding-tag', {'encoding': encoding.label}),
    ].map((t) => '$t ').join();
    if (_ws.hasBlock) {
      return '$tag$name${_ws.isDirty ? '*' : ''}  ${widget.tr('status-block')}';
    }
    if (_ws.mark != null && !_temporaryMark) {
      return '$tag$name${_ws.isDirty ? '*' : ''}  ${widget.tr('status-mark')}';
    }
    return '$tag$name${_ws.isDirty ? '*' : ''}';
  }

  /// Help ▸ About aued.
  Future<void> _showAbout() async {
    await showAbout(
      context,
      tr: widget.tr,
      version: _ws.lib.version(),
      onCopied: _say,
    );
    if (mounted) _focusEditor();
  }

  /// F10 / Ctrl+H: help, where the language can be changed too.
  Future<void> _showHelp() async {
    await showHelp(
      context,
      tr: widget.tr,
      lang: widget.lang,
      languageChoice: widget.languageChoice,
    );
    if (mounted) _focusEditor();
  }

  // ------------------------------------------------------------ window

  /// How the window was last seen, for the menu's checks.
  WindowState? _window;

  @override
  void didChangeMetrics() => _readWindow();

  Future<void> _readWindow() async {
    final window = widget.window;
    if (window == null) return;
    try {
      final state = await window.state();
      if (mounted) setState(() => _window = state);
    } on Object {
      // A runner without the channel: the entries do nothing.
    }
  }

  /// Runs `action` on the window, then reads it again and, unless
  /// `refocus` is false (the move pad keeps the keys), gives the text
  /// the keys back.
  Future<void> _onWindow(
    Future<void> Function(WindowControl w, WindowState s) action, {
    bool refocus = true,
  }) async {
    final window = widget.window;
    if (window == null) return;
    try {
      await action(window, await window.state());
    } on Object {
      return;
    }
    await _readWindow();
    if (mounted && refocus) _focusEditor();
  }

  void _toggleMaximized() => _onWindow(
    (w, s) => s.maximized || s.fullscreen ? w.restore() : w.maximize(),
  );

  void _toggleFullscreen() =>
      _onWindow((w, s) => w.setFullscreen(!s.fullscreen));

  /// Larger (`step` > 0) or smaller; from maximized or full screen, the
  /// window is first restored.
  void _resizeWindow(double step) =>
      _placeWindow((frame, work) => resized(frame, work, step));

  /// From maximized or full screen, the window is first restored to its
  /// own size, which `place` then moves.
  Future<void> _placeWindow(
    Box Function(Box frame, Box work) place, {
    bool refocus = true,
  }) => _onWindow((w, s) async {
    if (s.maximized || s.fullscreen) {
      await w.restore();
      s = await w.state();
    }
    await w.setBounds(place(s.frame, s.work));
  }, refocus: refocus);

  void _centerWindow() => _placeWindow(centered);

  Future<void> _showMovePad() async {
    await showMovePad(
      context,
      widget.tr,
      move: (dx, dy) =>
          _placeWindow((f, w) => moved(f, w, dx, dy), refocus: false),
      center: () => _placeWindow(centered, refocus: false),
    );
    if (mounted) _focusEditor();
  }

  void _fitWindow() => _onWindow((w, s) async {
    if (s.maximized || s.fullscreen) await w.restore();
    await w.setBounds(s.work);
  });

  /// The ⋮ menu, so the commands can be found without knowing the keys.
  /// The app's menus: File, Edit, Search, View, Window and Help. A
  /// desktop shows them as a bar, a phone behind its ⋮ button.
  List<MenuGroup> _menuGroups() {
    final tr = widget.tr;
    final editable = !_readOnly;
    final selected = _canCopy;
    final hasText = _ws.lengthChars > 0;
    final imageLine = _imageLineAt(_ws.cursor);
    const ctrl = SingleActivator.new;

    /// A text command: over the file browser, close it first.
    VoidCallback onText(VoidCallback action) => () {
      if (_browser != null) _closeBrowser();
      action();
    };

    MenuCommand item(
      String id,
      VoidCallback? action, {
      MenuSerializableShortcut? keys,
      String? label,
      bool? checked,
    }) =>
        MenuCommand(id, label ?? tr(id), action, keys: keys, checked: checked);

    final recent = widget.recent;
    final window = widget.window;
    return [
      MenuGroup(
        'menu-group-file',
        tr('menu-group-file'),
        onOpen: () {
          if (recent != null) setState(() => _recentFiles = recent.list());
        },
        [
          item(
            'menu-new-tab',
            _newTab,
            keys: ctrl(LogicalKeyboardKey.keyT, control: true),
          ),
          item(
            'menu-open',
            _openOpen,
            keys: ctrl(LogicalKeyboardKey.keyO, control: true),
          ),
          if (recent != null)
            MenuGroup('menu-open-recent', tr('menu-open-recent'), [
              if (_recentFiles.isEmpty)
                MenuCommand('recent-none', tr('recent-none'), null),
              for (final (i, file) in _recentFiles.indexed)
                MenuCommand('recent-$i', switch (splitEntry(file)) {
                  (name: final name?, path: _) => name,
                  (:final path, name: null) =>
                    '${shortName(path)} — ${folderOf(path)}',
                }, () => _openRecentFile(file)),
            ]),
          item('menu-open-files', _openFiles),
          const MenuLine(),
          item(
            'menu-save',
            onText(_save),
            keys: ctrl(LogicalKeyboardKey.keyS, control: true),
          ),
          item(
            'menu-save-as',
            _openSaveAs,
            keys: ctrl(LogicalKeyboardKey.keyS, control: true, shift: true),
          ),
          item('menu-save-encrypted', _openSaveEncrypted),
          item(
            'menu-save-utf8',
            _ws.tabEncoding(_ws.activeTab) == TextEncoding.utf8
                ? null
                : _saveAsUtf8,
          ),
          item('menu-export-html', _exportHtml),
          if (_ws.keyPath != null)
            MenuGroup('menu-key', tr('menu-key'), [
              item('menu-key-back-up', _backUpKey),
              item('menu-key-restore', _restoreKey),
              item('menu-key-where', _showKeyPlace),
            ]),
          MenuGroup('menu-path', tr('menu-path'), [
            for (final (id, action) in _pathCommands(_ws.activeTab))
              item(id, action),
          ]),
          if (_ws.keyPath != null)
            item('menu-settings-folder', _showSettingsFolder),
          const MenuLine(),
          item(
            'menu-close-tab',
            () => _closeTab(_ws.activeTab),
            keys: ctrl(LogicalKeyboardKey.keyW, control: true),
          ),
          if (canQuit)
            item(
              'menu-quit',
              _quit,
              keys: ctrl(LogicalKeyboardKey.keyQ, control: true),
            ),
        ],
      ),
      MenuGroup('menu-group-edit', tr('menu-group-edit'), [
        item(
          'context-undo',
          editable && _ws.canUndo ? _undo : null,
          keys: ctrl(LogicalKeyboardKey.keyZ, control: true),
        ),
        item(
          'context-redo',
          editable && _ws.canRedo ? _redo : null,
          keys: ctrl(LogicalKeyboardKey.keyY, control: true),
        ),
        const MenuLine(),
        item(
          'context-cut',
          editable && selected ? _cut : null,
          keys: ctrl(LogicalKeyboardKey.keyX, control: true),
        ),
        item(
          'context-copy',
          _copySelection,
          keys: ctrl(LogicalKeyboardKey.keyC, control: true),
        ),
        item(
          'context-paste',
          editable ? _paste : null,
          keys: ctrl(LogicalKeyboardKey.keyV, control: true),
        ),
        item('menu-insert-image', editable ? _insertImage : null),
        item(
          'context-copy-image',
          imageLine == null ? null : () => _copyImage(imageLine),
        ),
        item(
          'context-save-image',
          imageLine == null ? null : () => _saveImage(imageLine),
        ),
        const MenuLine(),
        item(
          'context-select-all',
          hasText ? _selectAll : null,
          keys: ctrl(LogicalKeyboardKey.keyA, control: true),
        ),
        item(
          'context-select-word',
          _ws.wordRangeAt(_ws.cursor) == null
              ? null
              : () => _selectWith(_ws.selectWord),
        ),
        item(
          'context-select-line',
          hasText ? () => _selectWith(_ws.selectLine) : null,
        ),
        item(
          'context-select-to-start',
          _ws.cursor > 0 ? () => _selectWith(_ws.selectToStart) : null,
          keys: ctrl(LogicalKeyboardKey.home, control: true, shift: true),
        ),
        item(
          'context-select-to-end',
          _ws.cursor < _ws.lengthChars
              ? () => _selectWith(_ws.selectToEnd)
              : null,
          keys: ctrl(LogicalKeyboardKey.end, control: true, shift: true),
        ),
        item(
          'panel-mark',
          _toggleMark,
          keys: const SingleActivator(LogicalKeyboardKey.f8),
          checked: _ws.mark != null && !_temporaryMark,
        ),
        item(
          'context-column-select',
          hasText ? _toggleBlock : null,
          keys: ctrl(LogicalKeyboardKey.keyB, control: true),
          checked: _ws.hasBlock,
        ),
        const MenuLine(),
        item(
          'panel-copy-word',
          _copyWord,
          keys: ctrl(LogicalKeyboardKey.keyW, alt: true),
        ),
        item(
          'panel-copy-line',
          () => _copyLine(0),
          keys: ctrl(LogicalKeyboardKey.keyL, alt: true),
        ),
        item(
          'panel-copy-previous-line',
          () => _copyLine(-1),
          keys: ctrl(LogicalKeyboardKey.arrowUp, alt: true),
        ),
        item(
          'panel-copy-next-line',
          () => _copyLine(1),
          keys: ctrl(LogicalKeyboardKey.arrowDown, alt: true),
        ),
        item('context-copy-line-number', _copyLineNumber),
        item('context-copy-line-at', hasText ? onText(_copyLineAt) : null),
        const MenuLine(),
        item(
          'context-duplicate-line',
          editable ? _duplicateLines : null,
          keys: ctrl(LogicalKeyboardKey.keyD, control: true),
        ),
        item(
          'context-delete-line',
          editable && hasText ? _deleteLines : null,
          keys: ctrl(LogicalKeyboardKey.keyE, control: true),
        ),
        const MenuLine(),
        item(
          'menu-read-only',
          _toggleReadOnly,
          keys: ctrl(LogicalKeyboardKey.keyL, control: true),
          checked: _readOnly,
        ),
      ]),
      MenuGroup('menu-group-search', tr('menu-group-search'), [
        item(
          'menu-find',
          onText(() => _openFind(replace: false)),
          keys: ctrl(LogicalKeyboardKey.keyF, control: true),
        ),
        item(
          'menu-find-tabs',
          onText(_openTabSearch),
          keys: ctrl(LogicalKeyboardKey.keyF, control: true, shift: true),
        ),
        item(
          'menu-replace',
          editable ? onText(() => _openFind(replace: true)) : null,
          keys: ctrl(LogicalKeyboardKey.keyR, control: true),
        ),
        item(
          'menu-goto',
          onText(_goToLine),
          keys: ctrl(LogicalKeyboardKey.keyG, control: true),
        ),
      ]),
      MenuGroup('menu-group-view', tr('menu-group-view'), [
        item(
          'menu-zoom-in',
          _zoom < zoomSteps.last ? () => _zoomBy(1) : null,
          // Ctrl++ is in reach on most keyboards; Ctrl+= works too.
          keys: ctrl(LogicalKeyboardKey.add, control: true),
        ),
        item(
          'menu-zoom-out',
          _zoom > zoomSteps.first ? () => _zoomBy(-1) : null,
          keys: ctrl(LogicalKeyboardKey.minus, control: true),
        ),
        item(
          'menu-zoom-reset',
          () => _zoomBy(0),
          label: tr('menu-zoom-reset', {'percent': '$_zoom'}),
          keys: ctrl(LogicalKeyboardKey.digit0, control: true),
        ),
        item(
          'menu-zoom-default',
          _zoom != _defaultZoom ? _useZoomForNewTabs : null,
        ),
        const MenuLine(),
        item(
          'menu-word-wrap',
          _toggleWrap,
          keys: ctrl(LogicalKeyboardKey.keyZ, alt: true),
          checked: _wrap,
        ),
        item(
          'menu-line-highlight',
          _toggleLineHighlight,
          checked: _lineHighlight,
        ),
        item('menu-line-numbers', _toggleLineNumbers, checked: _lineNumbers),
        item(
          'menu-selection-matches',
          _toggleSelectionHighlight,
          checked: _selectionHighlight,
        ),
        const MenuLine(),
        if (!touchPlatform)
          item(
            'menu-split-right',
            _canSplitRight ? () => _splitGroup(below: false) : null,
            keys: ctrl(LogicalKeyboardKey.backslash, control: true),
          ),
        item(
          'menu-split-down',
          _canSplitDown ? () => _splitGroup(below: true) : null,
        ),
        item('menu-unsplit', _split ? _unsplit : null),
        item(
          'menu-other-view',
          _split ? () => _nextView(1) : null,
          keys: const SingleActivator(LogicalKeyboardKey.f6),
        ),
        item('menu-reopen-files', _toggleReopenFiles, checked: _reopenFiles),
        if (widget.openUnsaved != null)
          item('menu-keep-unsaved', _toggleKeepUnsaved, checked: _keepUnsaved),
        const MenuLine(),
        if (widget.onThemeMode case final onThemeMode?)
          MenuGroup('menu-theme', tr('menu-theme'), [
            for (final MapEntry(key: mode, value: name)
                in themeSettings.entries)
              MenuCommand(
                'theme-$name',
                tr('theme-$name'),
                () => onThemeMode(mode),
                checked: mode == widget.themeMode,
              ),
          ]),
        // Each name in its own language, to be found from any other.
        if (widget.languageChoice case final choice?)
          MenuGroup('menu-language', tr('menu-language'), [
            for (final (code, name) in choice.languages)
              MenuCommand(
                'language-$code',
                name,
                () => _chooseLanguage(choice, code),
                checked: code == widget.lang,
              ),
          ]),
        item('menu-edit-panel', _toggleEditPanel, checked: _panelShown),
        item('menu-key-bar', _toggleKeyBar, checked: _keyBarShown),
        if (widget.fileDialogs != null)
          item(
            'menu-system-file-dialogs',
            _toggleSystemDialogs,
            checked: _systemDialogs,
          ),
        if (touchPlatform) ...[
          item(
            'menu-keyboard-on-tap',
            _toggleTapKeyboard,
            checked: _tapKeyboard,
          ),
          item(
            'menu-keyboard-suggestions',
            _toggleSuggestions,
            checked: _suggestions,
          ),
        ],
        // Phones make room for their own keyboard.
        if (!touchPlatform)
          MenuGroup('menu-keyboard-space', tr('menu-keyboard-space'), [
            for (final percent in _keyboardSpaces)
              MenuCommand(
                'keyboard-space-$percent',
                percent == 0
                    ? tr('keyboard-space-off')
                    : tr('keyboard-space-percent', {'percent': '$percent'}),
                () => _setKeyboardSpace(percent),
                checked: percent == _keyboardSpace,
              ),
          ]),
        if (window != null)
          item(
            'menu-full-screen',
            _toggleFullscreen,
            keys: const SingleActivator(LogicalKeyboardKey.f11),
            checked: _window?.fullscreen ?? false,
          ),
      ]),
      MenuGroup('menu-group-window', tr('menu-group-window'), [
        if (window != null) ...[
          item(
            'menu-maximized',
            _toggleMaximized,
            checked: _window?.maximized ?? false,
          ),
          item('menu-larger', () => _resizeWindow(0.1)),
          item('menu-smaller', () => _resizeWindow(-0.1)),
          item('menu-fit-screen', _fitWindow),
          item('menu-center-window', _centerWindow),
          item('menu-move-window', _showMovePad),
          const MenuLine(),
        ],
        for (final (id, digit, action, enabled) in _tabNavigation())
          MenuCommand(
            id.replaceFirst('tab-menu-', 'menu-tab-'),
            tr(id),
            enabled ? onText(action) : null,
            keys: digit == null
                ? null
                : ctrl(_digitKeys[digit - 1], control: true),
          ),
        const MenuLine(),
        for (final i in _myTabs)
          MenuCommand(
            'menu-tab-$i',
            _tabInfo(i).name + (_ws.tabIsDirty(i) ? ' •' : ''),
            () => _switchTab(i),
            checked: i == _ws.activeTab,
          ),
      ]),
      MenuGroup('menu-group-help', tr('menu-group-help'), [
        item(
          'menu-help',
          _showHelp,
          keys: const SingleActivator(LogicalKeyboardKey.f10),
        ),
        item('menu-about', _showAbout),
      ]),
    ];
  }

  /// What a tab is called: its file's name, else the name given to it,
  /// else "untitled".
  String _tabLabel(int i) {
    final name = _ws.tabDisplayName(i);
    return name.isEmpty ? widget.tr('status-untitled') : name;
  }

  TabInfo _tabInfo(int i) {
    // A document's address is no path to show.
    final path = _ws.tabIsDocument(i) ? null : _ws.tabPath(i);
    return TabInfo(
      id: _ws.tabId(i),
      name: _tabLabel(i),
      path: path,
      dirty: _ws.tabIsDirty(i),
      readOnly: _ws.tabReadOnly(i),
      encrypted: _ws.tabIsEncrypted(i),
    );
  }

  /// The top of the view as a line number with a fraction.
  double get _topPosition {
    final h = _painter(_topLine).height;
    return _topLine + (h > 0 ? _topOffset / h : 0);
  }

  /// The scroll bar's position and thumb size, from the lines on screen:
  /// by lines, not pixels, since measuring every line of a long document
  /// would be slow. Exact at the start and at the end.
  (double, double) _scrollFractions(List<_Visible> visible) {
    final count = _ws.lineCount;
    final last = visible.isEmpty ? null : visible.last;
    final fits =
        _topLine == 0 &&
        _topOffset == 0 &&
        last != null &&
        last.line == count - 1 &&
        last.y + last.painter.height <= _height;
    if (fits) return (0, 1);
    final maxTop = math.max(count - visible.length, 1);
    return (
      (_topPosition / maxTop).clamp(0.0, 1.0),
      (visible.length / count).clamp(0.0, 1.0),
    );
  }

  /// The scroll bar's drag: the view at `position` (0 to 1), the cursor
  /// staying where it is.
  void _scrollTo(double position, int visibleCount) {
    final count = _ws.lineCount;
    final top = position * math.max(count - visibleCount, 0);
    final line = top.floor().clamp(0, count - 1);
    setState(() {
      _topLine = line;
      _topOffset = (top - line) * _painter(line).height;
      _scrollBy(0);
    });
  }

  /// The line the scroll bar's `position` shows at the top, as "Line 12
  /// of 345".
  String _scrollLabel(double position, int visibleCount) {
    final count = _ws.lineCount;
    final line = (position * math.max(count - visibleCount, 0)).floor() + 1;
    final format = MaterialLocalizations.of(context).formatDecimal;
    return widget.tr('scroll-line', {
      'line': format(math.min(line, count)),
      'total': format(count),
    });
  }

  Widget _area() => LayoutBuilder(
    builder: (context, constraints) {
      _measureGutter();
      _updateSelectionMatches();
      final touch = touchPlatform;
      final barWidth = touch ? 0.0 : DocumentScrollBar.width;
      final width = math.max(
        constraints.maxWidth - _gutterWidth - 8 - barWidth,
        1.0,
      );
      if (width != _textWidth) {
        _textWidth = width;
        _clearLayout();
      }
      // With wrap off a mouse has a sideways bar below the text; on touch
      // it lies over the text.
      final sideBar = !_wrap && !touch ? DocumentScrollBar.width : 0.0;
      _height = constraints.maxHeight - sideBar;
      final count = _ws.lineCount;
      if (_topLine >= count) {
        _topLine = count - 1;
        _topOffset = 0;
      }
      final reveal = _revealCursor;
      if (_revealCursor) {
        _revealCursor = false;
        _ensureCursorVisible();
      }
      // Edits can leave the view scrolled past the end.
      _scrollBy(0);
      _trimLayout();
      final visible = _visible();
      _fitSideways(visible, reveal: reveal);
      final (line, col) = _ws.cursorLineCol;
      _caretRect = null;
      for (final v in visible) {
        if (v.line == line) {
          final caret = _caretIn(line, col);
          _caretRect = Rect.fromLTWH(
            _gutterWidth + caret.dx - _scrollX,
            v.y + caret.dy,
            2,
            v.painter.preferredLineHeight,
          );
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _placeInputMethod();
        if (_preedit.isEmpty) _syncInputMethod();
      });
      final mark = _ws.mark;
      final cursor = _ws.cursor;
      final (position, extent) = _scrollFractions(visible);
      final shown = visible.length;
      final text = Focus(
        focusNode: _focus,
        autofocus: widget.autofocus,
        onKeyEvent: _onKey,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: _onPointerSignal,
          onPointerPanZoomStart: _trackpad.start,
          onPointerPanZoomUpdate: _trackpad.update,
          onPointerPanZoomEnd: _trackpad.end,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          child: CustomPaint(
            key: _areaKey,
            size: Size.infinite,
            painter: _EditorPainter(
              lines: visible,
              gutterWidth: _gutterWidth,
              scrollX: _scrollX,
              selection: mark == null
                  ? null
                  : (math.min(mark, cursor), math.max(mark, cursor)),
              block: _ws.hasBlock
                  ? {for (final v in visible) v.line: ?_ws.blockRange(v.line)}
                  : const {},
              caret: _focus.hasFocus ? _caretRect : null,
              colors: _colors,
              textStyle: _numberStyle,
              numbers: _lineNumbers,
              numberGap: _numberGap,
              matches: _pendingSearch == null
                  ? _search?.matches ?? const []
                  : const [],
              current: _search?.current ?? -1,
              others: _selectionMatches,
              currentLine: line,
              highlight: _lineHighlightColor,
            ),
          ),
        ),
      );
      // The sideways bar: how wide the widest line in view is, and where
      // the view is along it.
      final wide = math.max(
        _widestShown(visible) + _sideMargin,
        _scrollX + _textWidth,
      );
      final room = wide - _textWidth;
      return Stack(
        children: [
          Positioned.fill(right: barWidth, bottom: sideBar, child: text),
          if (!_wrap)
            Positioned(
              left: _gutterWidth,
              right: barWidth,
              bottom: 0,
              child: DocumentScrollBar(
                key: const Key('scroll-bar-x'),
                axis: Axis.horizontal,
                position: room > 0 ? _scrollX / room : 0,
                extent: room > 0 ? _textWidth / wide : 1,
                touch: touch,
                onJump: (p) => setState(() => _scrollX = p * room),
                onPage: (d) => _scrollSideways(d * _textWidth * 0.9),
              ),
            ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            child: DocumentScrollBar(
              key: const Key('scroll-bar'),
              position: position,
              extent: extent,
              touch: touch,
              onJump: (p) => _scrollTo(p, shown),
              onPage: (d) => setState(
                () => _scrollBy(d * (_height - _rowHeight(_topLine))),
              ),
              label: (p) => _scrollLabel(p, shown),
              marks: _searchMarks(_height),
              currentMark: _currentMark(),
              cursorMark: (line + 0.5) / _ws.lineCount,
            ),
          ),
          if (_panelShown) _panelLayer(constraints.biggest, barWidth),
        ],
      );
    },
  );
}

class _EditorPainter extends CustomPainter {
  _EditorPainter({
    required this.lines,
    required this.gutterWidth,
    required this.selection,
    required this.caret,
    required this.colors,
    required this.textStyle,
    this.numbers = true,
    this.numberGap = 12,
    this.scrollX = 0,
    this.currentLine = -1,
    this.highlight,
    this.matches = const [],
    this.current = -1,
    this.block = const {},
    this.others = const [],
  });

  /// The other places with the selected text, in document order.
  final List<(int, int)> others;

  /// The column selection's char range on each line it covers, by line;
  /// one with no width shows as a bar where typing goes.
  final Map<int, (int, int)> block;

  /// Search matches to highlight, in document order, and which one is
  /// the current match.
  final List<(int, int)> matches;
  final int current;

  final _Colors colors;

  /// The line numbers' style, whether they are drawn, and the space
  /// between them and the text.
  final TextStyle textStyle;
  final bool numbers;
  final double numberGap;
  final List<_Visible> lines;
  final double gutterWidth;

  /// How far the text is scrolled sideways (word wrap off).
  final double scrollX;

  /// The cursor's line: its number stands out, and with `highlight` its
  /// rows get that background.
  final int currentLine;
  final Color? highlight;
  final (int, int)? selection;
  final Rect? caret;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final selected = Paint()..color = colors.selection;
    final match = Paint()..color = colors.match;
    final currentMatch = Paint()..color = colors.currentMatch;
    // The text, scrolled sideways, stays right of the line numbers; the
    // caret at the first column is just left of it.
    final text = Rect.fromLTRB(gutterWidth - 2, 0, size.width, size.height);
    for (final v in lines) {
      final origin = Offset(gutterWidth - scrollX, v.y);
      final length = v.text.runes.length;

      /// Fills the part of document range [a, b) on this line.
      void fill(int a, int b, Paint paint) {
        final start = math.max(a, v.start) - v.start;
        final end = math.min(b, v.start + length) - v.start;
        if (start >= end) return;
        final boxes = v.painter.getBoxesForSelection(
          TextSelection(
            baseOffset: charToUtf16(v.text, start),
            extentOffset: charToUtf16(v.text, end),
          ),
        );
        for (final box in boxes) {
          canvas.drawRect(box.toRect().shift(origin), paint);
        }
      }

      final isCurrent = v.line == currentLine;
      final band = highlight;
      if (isCurrent && band != null) {
        // Every row of the line, the text's whole width, under the rest.
        canvas.drawRect(
          Rect.fromLTWH(
            gutterWidth,
            v.y,
            size.width - gutterWidth,
            v.painter.height,
          ),
          Paint()..color = band,
        );
      }
      canvas.save();
      canvas.clipRect(text);
      // The first match that ends after the line starts, then on while
      // they start before it ends.
      var lo = 0, hi = matches.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (matches[mid].$2 <= v.start) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      for (var i = lo; i < matches.length; i++) {
        final (a, b) = matches[i];
        if (a > v.start + length) break;
        fill(a, b, i == current ? currentMatch : match);
      }
      if (others.isNotEmpty) {
        final paint = Paint()..color = colors.selectionMatch;
        var lo = 0, hi = others.length;
        while (lo < hi) {
          final mid = (lo + hi) >> 1;
          if (others[mid].$2 <= v.start) {
            lo = mid + 1;
          } else {
            hi = mid;
          }
        }
        for (var i = lo; i < others.length; i++) {
          final (a, b) = others[i];
          if (a > v.start + length) break;
          fill(a, b, paint);
        }
      }
      final sel = selection;
      if (sel != null) fill(sel.$1, sel.$2, selected);
      final piece = block[v.line];
      if (piece != null) {
        if (piece.$1 < piece.$2) {
          fill(piece.$1, piece.$2, selected);
        } else if (piece.$1 >= v.start && piece.$1 <= v.start + length) {
          final at = v.painter.getOffsetForCaret(
            TextPosition(offset: charToUtf16(v.text, piece.$1 - v.start)),
            Rect.zero,
          );
          canvas.drawRect(
            Rect.fromLTWH(
              origin.dx + at.dx - 1,
              origin.dy + at.dy,
              2,
              v.painter.preferredLineHeight,
            ),
            Paint()..color = colors.selection.withValues(alpha: 0.8),
          );
        }
      }
      v.painter.paint(canvas, origin);
      final image = v.image;
      if (image != null) {
        // Tinted while its whole line is selected.
        final whole =
            sel != null &&
            length > 0 &&
            sel.$1 <= v.start &&
            sel.$2 >= v.start + length;
        paintLineImage(
          canvas,
          v.painter,
          origin,
          image,
          tint: whole ? colors.selection.withValues(alpha: 0.4) : null,
        );
      }
      canvas.restore();
      if (!numbers) continue;
      final number = TextPainter(
        text: TextSpan(
          text: '${v.line + 1}',
          style: isCurrent
              ? textStyle.copyWith(
                  color: colors.currentNumber,
                  fontWeight: FontWeight.bold,
                )
              : textStyle.copyWith(color: colors.gutter),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      // On the line's first row, centered if smaller than the text.
      final rise = (v.painter.preferredLineHeight - number.height) / 2;
      number.paint(
        canvas,
        Offset(gutterWidth - numberGap - number.width, v.y + math.max(rise, 0)),
      );
      number.dispose();
    }
    final c = caret;
    if (c != null) {
      canvas.save();
      canvas.clipRect(text);
      canvas.drawRect(c, Paint()..color = colors.caret);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_EditorPainter old) => true;
}

/// The editor's colors, from the theme.
class _Colors {
  const _Colors({
    required this.gutter,
    required this.selection,
    required this.caret,
    required this.match,
    required this.currentMatch,
    this.lineHighlight = const Color(0x123D7EFF),
    this.lineHighlightFaint = const Color(0x093D7EFF),
    this.currentNumber = const Color(0xFF1E1E1E),
    this.selectionMatch = const Color(0x2A7E57C2),
  });

  /// The other places with the selected text.
  final Color selectionMatch;

  /// The cursor's line, with the editor focused or not; and its number.
  final Color lineHighlight;
  final Color lineHighlightFaint;
  final Color currentNumber;

  final Color match;
  final Color currentMatch;
  final Color gutter;
  final Color selection;
  final Color caret;
}

/// What a tab showed while another one is on screen.
class _TabView {
  const _TabView(this.topLine, this.topOffset, this.temporaryMark, this.search);

  final int topLine;
  final double topOffset;
  final bool temporaryMark;

  /// The tab's open find bar, if it had one.
  final _SavedSearch? search;
}

/// The find bar's state while it is open.
class _Search {
  _Search({required this.replace});

  bool replace;
  List<(int, int)> matches = const [];

  /// The index of the current match, or -1 if there is none.
  int current = -1;

  /// Finds `query` again after it or the text changed, keeping the
  /// current match's index where possible.
  void refresh(Workspace ws, String query) {
    matches = query.isEmpty ? const [] : ws.findAll(query);
    if (matches.isEmpty) {
      current = -1;
    } else if (current < 0 || current >= matches.length) {
      current = 0;
    }
  }

  /// The first match at or after `pos`, round to the first.
  int firstFrom(int pos) {
    final i = matches.indexWhere((m) => m.$1 >= pos);
    return i < 0 ? 0 : i;
  }

  _SavedSearch saved(String query, String replacement) =>
      _SavedSearch(query, replacement, replace, current);
}

/// A tab's find bar while another tab is on screen.
class _SavedSearch {
  const _SavedSearch(this.query, this.replacement, this.replace, this.current);

  final String query;
  final String replacement;
  final bool replace;
  final int current;
}

/// Asks for a line number, starting with the current one selected.
/// Returns it, clamped to the document, or null if cancelled.
/// Asks for a number from 1 to `last`, starting at `current`: a line
/// (Ctrl+G) or a tab (Go to tab…). Its widgets' keys start with `id`.
class _NumberDialog extends StatefulWidget {
  const _NumberDialog({
    required this.id,
    required this.title,
    required this.range,
    required this.current,
    required this.last,
  });

  final String id;
  final String title;

  /// Below the field: which numbers there are.
  final String range;
  final int current;
  final int last;

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final _controller = TextEditingController(text: '${widget.current}')
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: '${widget.current}'.length,
    );
  var _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Enter arrives as a key, or from the input method as "submit":
  /// whichever comes first closes the dialog, once.
  void _submit() {
    final n = int.tryParse(_controller.text);
    if (n == null || _done) return;
    _done = true;
    Navigator.of(context).pop(n.clamp(1, widget.last));
  }

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _submit,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _submit,
      },
      child: AlertDialog(
        key: Key('${widget.id}-dialog'),
        title: Text(widget.title),
        content: TextField(
          key: Key('${widget.id}-field'),
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(helperText: widget.range),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(labels.cancelButtonLabel),
          ),
          FilledButton(
            key: Key('${widget.id}-ok'),
            onPressed: _submit,
            child: Text(labels.okButtonLabel),
          ),
        ],
      ),
    );
  }
}

/// What the browser is open for, when it is for the key or an image.
enum _BrowseTask { backUp, restore, image, output }

/// A file made from the active tab (Export as HTML…, Save image as…):
/// the name offered, its bytes when written, and the keys of the dialog's
/// title and of the messages that say how it went (`doing` and `done`
/// take `file`, `failed` takes `error`).
class _Output {
  const _Output({
    required this.name,
    required this.dialogTitle,
    required this.bytes,
    required this.doing,
    required this.done,
    required this.notDone,
    required this.failed,
  });

  final String name;
  final String dialogTitle;
  final Future<Uint8List?> Function() bytes;
  final String doing;
  final String done;
  final String notDone;
  final String failed;
}
