import 'package:material_ui/material_ui.dart';

import 'aued_ffi.dart';
import 'editor_view.dart';
import 'file_dialogs.dart';
import 'window.dart';
import 'preferences.dart';
import 'recent.dart';
import 'instance.dart';
import 'storage.dart';

/// Looks up a translated text: `tr('opened', {'file': name})`.
typedef Translate = String Function(String key, [Map<String, String> args]);

/// The text shown when opening `path` failed with `e`; `keyPath` is the
/// key file in use, for the encryption's messages.
String openErrorMessage(
  Translate tr,
  String path,
  AuedFileException e, {
  String? keyPath,
}) {
  final name = path
      .split(RegExp(r'[/\\]'))
      .lastWhere((part) => part.isNotEmpty, orElse: () => path);
  return switch (e.status) {
    AuedStatus.notUtf8 => tr('open-not-utf8', {'file': name}),
    AuedStatus.isFolder => tr('is-folder', {'name': name}),
    _ => tr('open-failed', {
      'file': name,
      'error': fileErrorText(tr, e, keyPath: keyPath),
    }),
  };
}

/// Why a file couldn't be opened or saved: the encryption's reasons
/// translated, others as the system words them.
String fileErrorText(Translate tr, AuedFileException e, {String? keyPath}) =>
    switch (e.status) {
      AuedStatus.noKey when keyPath != null => tr('crypt-no-key', {
        'path': keyPath,
      }),
      AuedStatus.noKey => tr('crypt-no-key-place'),
      AuedStatus.wrongKey => tr('crypt-wrong-key'),
      AuedStatus.damaged => tr('crypt-damaged'),
      AuedStatus.noEncryption => tr('crypt-unsupported'),
      AuedStatus.badKey => tr('crypt-bad-key', {'path': keyPath ?? ''}),
      AuedStatus.decryptedNotUtf8 => tr('crypt-not-utf8'),
      AuedStatus.needsPassword => tr('crypt-needs-password'),
      AuedStatus.wrongPassword => tr('crypt-wrong-password'),
      _ => e.message,
    };

/// Opens the files named on the command line, each in a tab; a file that
/// doesn't exist yet gets a tab and is created by the first save. The
/// first one that opened is shown. `-r` or `--read-only` (anywhere) locks
/// them, or the empty tab if no file is named, as in the console. Returns
/// the message for the first file that failed, if any. Files encrypted
/// with a password go to `needPassword`, to ask for once the editor
/// shows; without it they fail like the others.
String? openFiles(
  Workspace ws,
  Translate tr,
  List<String> args, {
  List<String>? needPassword,
}) {
  final readOnly = args.any((a) => a == '-r' || a == '--read-only');
  final paths = args.where((a) => a != '-r' && a != '--read-only');
  String? message;
  int? first;
  for (final path in paths) {
    try {
      final index = ws.openOrNew(path);
      first ??= ws.tabId(index);
      if (readOnly) ws.setTabReadOnly(index, true);
    } on AuedFileException catch (e) {
      if (e.status == AuedStatus.needsPassword && needPassword != null) {
        needPassword.add(path);
        continue;
      }
      message ??= openErrorMessage(tr, path, e, keyPath: ws.keyPath);
    }
  }
  if (first != null) {
    ws.switchTab(ws.tabIndexOf(first)!);
  } else if (readOnly) {
    ws.setTabReadOnly(ws.activeTab, true);
  }
  return message;
}

/// The editor's text style. Colors come from the theme.
class EditorStyle {
  /// Monospace, so columns line up; Chinese comes from the system's
  /// fallback fonts (Noto CJK on Linux and Android).
  static const TextStyle body = TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: [
      'Noto Sans Mono CJK SC',
      'Noto Sans CJK SC',
      'Noto Sans Mono',
    ],
    fontSize: 15,
    height: 1.4,
  );

  /// The seed for the light and dark color schemes.
  static const seed = Color(0xFF3D6FD6);
}

/// The Flutter locale for one of aued's language codes, so Material's own
/// texts (tooltips, dialog labels) match aued's.
Locale localeFor(String lang) => switch (lang) {
  'es' => const Locale('es'),
  'zh-CN' => const Locale('zh', 'CN'),
  _ => const Locale('en'),
};

/// The app's theme: Material 3 from one seed color, light or dark.
ThemeData editorTheme(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: EditorStyle.seed,
    brightness: brightness,
  ),
);

/// What the help screen needs to let the user change the language.
class LanguageChoice {
  const LanguageChoice({
    required this.languages,
    required this.translate,
    required this.choose,
  });

  /// (code, name), each name in its own language.
  final List<(String, String)> languages;

  /// The text for `key` in language `lang`.
  final String Function(String lang, String key, Map<String, String> args)
  translate;

  /// Switches the app to `lang` and saves it; returns a message if it
  /// couldn't be saved.
  final String? Function(String lang) choose;
}

/// The app as `main` runs it: holds the language, so choosing another
/// one in the help screen rebuilds everything in it, keeping the tabs.
class AuedApp extends StatefulWidget {
  const AuedApp({
    super.key,
    required this.lib,
    required this.workspace,
    required this.lang,
    this.message,
    this.askPasswords = const [],
    this.window,
    this.storage,
    this.instance,
    this.fileDialogs,
  });

  /// The platform's Open and Save dialogs (desktops).
  final FileDialogs? fileDialogs;

  /// Files from the command line that need their password.
  final List<String> askPasswords;

  /// The desktop window, to size from the menu; its size is saved.
  final WindowControl? window;

  /// On Android, access to the shared storage.
  final Storage? storage;

  /// On desktops, the command lines later launches hand over.
  final Instance? instance;

  final AuedLib lib;
  final Workspace workspace;

  /// The language to start with.
  final String lang;
  final String? message;

  @override
  State<AuedApp> createState() => _AuedAppState();
}

class _AuedAppState extends State<AuedApp> {
  late String _lang = widget.lang;
  late final _languages = widget.lib.languages();
  WindowKeeper? _keeper;
  RecentFiles? _recent;
  Preferences? _preferences;
  late final _remoteSession = widget.lib.remoteSession();

  @override
  void initState() {
    super.initState();
    final window = widget.window;
    final path = widget.lib.settingsPath();
    if (path != null) {
      _preferences = Preferences(
        (key) => widget.lib.setting(path, key),
        (key, value) => widget.lib.setSetting(path, key, value),
      );
      final recent = _recent = RecentFiles(widget.lib, path);
      // The files from the command line, the first one newest.
      final ws = widget.workspace;
      for (var i = ws.tabCount - 1; i >= 0; i--) {
        final file = ws.tabPath(i);
        if (file != null && widget.lib.pathKind(file) == PathKind.file) {
          recent.add(file);
        }
      }
    }
    if (window != null && path != null) {
      _keeper = WindowKeeper(
        window,
        (key, value) => widget.lib.setSetting(path, key, value),
      );
    }
  }

  @override
  void dispose() {
    _keeper?.dispose();
    super.dispose();
  }

  String _tr(String key, [Map<String, String> args = const {}]) =>
      widget.lib.translate(_lang, key, args);

  String? _choose(String lang) {
    setState(() => _lang = lang);
    final path = widget.lib.settingsPath();
    final String error;
    if (path == null) {
      error = _tr('settings-no-folder');
    } else {
      try {
        widget.lib.saveLanguage(lang, path);
        return null;
      } on AuedFileException catch (e) {
        error = e.message;
      }
    }
    return _tr('language-save-failed', {'error': error});
  }

  /// Opens the unsaved changes kept beside the settings; null where
  /// there is no settings folder.
  late final UnsavedStore Function()? _openUnsaved = switch (widget.lib
      .settingsPath()) {
    final path? => () => widget.lib.openUnsaved(path),
    null => null,
  };

  late final OtherSessions? _otherSessions = switch (widget.lib
      .settingsPath()) {
    final path? => OtherSessions(widget.lib, path),
    null => null,
  };

  @override
  Widget build(BuildContext context) => EditorApp(
    workspace: widget.workspace,
    tr: _tr,
    lang: _lang,
    message: widget.message,
    askPasswords: widget.askPasswords,
    window: widget.window,
    storage: widget.storage,
    instance: widget.instance,
    fileDialogs: widget.fileDialogs,
    openUnsaved: _openUnsaved,
    otherSessions: _otherSessions,
    recent: _recent,
    preferences: _preferences,
    remoteSession: _remoteSession,
    languageChoice: LanguageChoice(
      languages: _languages,
      translate: widget.lib.translate,
      choose: _choose,
    ),
  );
}

/// The settings value for each theme choice.
const themeSettings = {
  ThemeMode.system: 'system',
  ThemeMode.light: 'light',
  ThemeMode.dark: 'dark',
};

/// The app: a Material shell around the editor, light or dark as chosen
/// in View ▸ Theme (saved as `theme`), or as the system is.
class EditorApp extends StatefulWidget {
  const EditorApp({
    super.key,
    required this.workspace,
    required this.tr,
    this.lang = 'en',
    this.message,
    this.askPasswords = const [],
    this.autofocus = true,
    this.themeMode = ThemeMode.system,
    this.languageChoice,
    this.window,
    this.storage,
    this.instance,
    this.recent,
    this.preferences,
    this.remoteSession = false,
    this.fileDialogs,
    this.openUnsaved,
    this.otherSessions,
  });

  /// The platform's Open and Save dialogs (desktops); null for none.
  final FileDialogs? fileDialogs;

  /// Opens the unsaved changes kept between runs; null keeps none.
  final UnsavedStore Function()? openUnsaved;

  /// auds running in other sessions; null to never ask about them.
  final OtherSessions? otherSessions;

  /// The app's settings; null keeps them for this run only.
  final Preferences? preferences;

  /// Running over remote desktop: the edit panel starts on.
  final bool remoteSession;

  /// The recently used files, for the menu's Open recent.
  final RecentFiles? recent;

  /// The desktop window, for the menu's Window entries.
  final WindowControl? window;

  /// On Android, access to the shared storage.
  final Storage? storage;

  /// On desktops, the command lines later launches hand over.
  final Instance? instance;

  /// Lets the help screen change the language; without it, help only
  /// shows the keys.
  final LanguageChoice? languageChoice;

  final Workspace workspace;
  final Translate tr;

  /// aued's language code, for Material's own texts.
  final String lang;

  /// A message for the status line, such as an error from opening a file.
  final String? message;

  /// Files from the command line that need their password.
  final List<String> askPasswords;
  final bool autofocus;

  /// The theme without a saved choice.
  final ThemeMode themeMode;

  @override
  State<EditorApp> createState() => _EditorAppState();
}

class _EditorAppState extends State<EditorApp> {
  late ThemeMode _themeMode = _savedTheme() ?? widget.themeMode;

  ThemeMode? _savedTheme() {
    final saved = widget.preferences?['theme'];
    for (final MapEntry(:key, :value) in themeSettings.entries) {
      if (value == saved) return key;
    }
    return null;
  }

  @override
  void didUpdateWidget(EditorApp old) {
    super.didUpdateWidget(old);
    // A new starting theme from outside replaces the one in use.
    if (widget.themeMode != old.themeMode) _themeMode = widget.themeMode;
  }

  void _setTheme(ThemeMode mode) {
    setState(() => _themeMode = mode);
    widget.preferences?['theme'] = themeSettings[mode]!;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'aued',
    debugShowCheckedModeBanner: false,
    theme: editorTheme(Brightness.light),
    darkTheme: editorTheme(Brightness.dark),
    themeMode: _themeMode,
    locale: localeFor(widget.lang),
    supportedLocales: const [Locale('en'), Locale('es'), Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(
      body: SafeArea(
        child: EditorView(
          workspace: widget.workspace,
          tr: widget.tr,
          lang: widget.lang,
          message: widget.message,
          askPasswords: widget.askPasswords,
          autofocus: widget.autofocus,
          languageChoice: widget.languageChoice,
          window: widget.window,
          storage: widget.storage,
          instance: widget.instance,
          fileDialogs: widget.fileDialogs,
          openUnsaved: widget.openUnsaved,
          otherSessions: widget.otherSessions,
          recent: widget.recent,
          preferences: widget.preferences,
          remoteSession: widget.remoteSession,
          themeMode: _themeMode,
          onThemeMode: _setTheme,
        ),
      ),
    ),
  );
}

/// Shown when the Rust library can't be used. Not translated: the
/// translations live in that library.
class LibraryErrorApp extends StatelessWidget {
  const LibraryErrorApp({super.key, required this.error});

  final String error;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'aued',
    debugShowCheckedModeBanner: false,
    theme: editorTheme(Brightness.light),
    darkTheme: editorTheme(Brightness.dark),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'aued: $error',
              style: EditorStyle.body.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
