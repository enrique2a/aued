// The window's views as they are kept between runs: the columns and the
// views in each, their sizes, the view being edited, and each view's
// files and the one it shows.

import 'dart:convert';
import 'dart:io';

import 'aued_ffi.dart';
import 'recent.dart' show documentEntry, splitEntry;
import 'storage.dart' show PickedDocument;

/// One view as saved: its files, in tab order, and the one it shows. A
/// document the system handed out is its [documentEntry].
class SavedView {
  const SavedView(this.files, this.shown);

  final List<String> files;
  final String? shown;
}

/// The views as saved: how many each column has, each column's share of
/// the width, each view's share of its column's height, the view being
/// edited, and each view's files.
class SavedLayout {
  const SavedLayout({
    required this.columns,
    required this.widths,
    required this.heights,
    required this.focused,
    required this.views,
  });

  final List<int> columns;
  final List<double> widths;
  final List<List<double>> heights;
  final int focused;
  final List<SavedView> views;

  /// The views of `ws` now, with these shares. A file is kept if it
  /// exists and needs no password to open: an untitled tab, or one whose
  /// file isn't made yet, has nothing to come back from.
  factory SavedLayout.of(
    Workspace ws,
    List<double> widths,
    List<List<double>> heights,
  ) {
    String? kept(int index) {
      final path = ws.tabPath(index);
      if (path == null || ws.tabHasPassword(index)) return null;
      if (ws.tabIsDocument(index)) {
        return documentEntry(path, ws.tabDisplayName(index));
      }
      return File(path).existsSync() ? path : null;
    }

    return SavedLayout(
      columns: ws.groupColumns,
      widths: widths,
      heights: heights,
      focused: ws.focusedView,
      views: [
        for (var g = 0; g < ws.viewCount; g++)
          SavedView([
            for (final i in ws.groupTabs(g)) ?kept(i),
          ], kept(ws.viewTab(g) ?? 0)),
      ],
    );
  }

  /// The addresses of the documents in the views, to read before
  /// [restoreLayout].
  List<String> documentAddresses() => [
    for (final view in views)
      for (final file in view.files)
        if (splitEntry(file).name != null) splitEntry(file).path,
  ];

  String encode() => jsonEncode({
    'columns': columns,
    'widths': widths,
    'heights': heights,
    'focused': focused,
    'views': [
      for (final v in views) {'files': v.files, 'shown': v.shown},
    ],
  });

  /// The layout saved as `text`, or null if there is none or it doesn't
  /// hold together (as a hand-edited settings file might not).
  static SavedLayout? decode(
    String? text, {
    required int maxColumns,
    required int maxRows,
  }) {
    if (text == null || text.isEmpty) return null;
    try {
      final map = jsonDecode(text) as Map<String, dynamic>;
      final columns = [for (final n in map['columns'] as List) n as int];
      final widths = [for (final w in map['widths'] as List) _share(w)];
      final heights = [
        for (final column in map['heights'] as List)
          [for (final h in column as List) _share(h)],
      ];
      final views = [
        for (final v in map['views'] as List)
          SavedView([
            for (final f in (v as Map<String, dynamic>)['files'] as List)
              f as String,
          ], v['shown'] as String?),
      ];
      final count = columns.fold(0, (a, b) => a + b);
      final focused = map['focused'] as int;
      final fits =
          columns.isNotEmpty &&
          columns.length <= maxColumns &&
          columns.every((n) => n >= 1 && n <= maxRows) &&
          widths.length == columns.length &&
          heights.length == columns.length &&
          [
            for (var c = 0; c < columns.length; c++)
              heights[c].length == columns[c],
          ].every((ok) => ok) &&
          views.length == count &&
          focused >= 0 &&
          focused < count;
      if (!fits) return null;
      return SavedLayout(
        columns: columns,
        widths: widths,
        heights: heights,
        focused: focused,
        views: views,
      );
    } on Object {
      return null;
    }
  }

  static double _share(Object? value) {
    final share = (value as num).toDouble();
    if (share <= 0 || share > 1) throw const FormatException('share');
    return share;
  }
}

/// Rebuilds the views of `layout` in `ws`, which has one view holding
/// the tabs opened at start (files given on the command line, or one
/// empty tab). With `reopen`, each view's files open in it, showing the
/// one it showed; else each view shows the tab active at start. The
/// files given at start go to the view being edited, the active one
/// shown. A document opens from `documents`, read before by address; one
/// missing there counts as not opened. Returns how many files could not
/// be opened.
int restoreLayout(
  Workspace ws,
  SavedLayout layout, {
  required bool reopen,
  Map<String, PickedDocument> documents = const {},
}) {
  if (ws.viewCount != 1) return 0;
  final startup = [for (var i = 0; i < ws.tabCount; i++) ws.tabId(i)];
  final active = ws.tabId(ws.activeTab);
  // An empty untitled tab is only a placeholder; anything else was asked
  // for.
  final given = [
    for (var i = 0; i < ws.tabCount; i++)
      if (ws.tabPath(i) != null || ws.tabIsDirty(i) || ws.tabLengthChars(i) > 0)
        ws.tabId(i),
  ];

  // The columns left to right, then each one's views top to bottom; each
  // new view shows the active tab, and is edited.
  for (var c = 1; c < layout.columns.length; c++) {
    ws.splitGroup();
  }
  var top = 0;
  for (final rows in layout.columns) {
    ws.focusView(top);
    for (var r = 1; r < rows; r++) {
      ws.splitGroup(below: true);
    }
    top += rows;
  }
  final count = ws.viewCount;

  var failed = 0;
  if (reopen) {
    for (var g = 0; g < count && g < layout.views.length; g++) {
      final saved = layout.views[g];
      ws.focusView(g);
      for (final entry in saved.files) {
        final (:path, :name) = splitEntry(entry);
        try {
          if (name == null) {
            ws.open(path);
          } else {
            final doc = documents[path];
            if (doc == null) {
              failed++;
            } else {
              ws.openDocument(path, doc.name, doc.bytes);
            }
          }
        } on AuedFileException {
          failed++;
        }
      }
      final shown = switch (saved.shown) {
        final entry? => splitEntry(entry).path,
        null => null,
      };
      for (final i in ws.groupTabs(g)) {
        if (shown != null && ws.tabPath(i) == shown) {
          ws.switchTab(i);
          break;
        }
      }
    }
  }

  // What was given at start goes to the view being edited; the start's
  // tabs, which every new view took, leave the others (each keeping one
  // tab at least).
  final focused = layout.focused.clamp(0, count - 1);
  for (final id in given) {
    final index = ws.tabIndexOf(id);
    if (index != null && !ws.groupTabs(focused).contains(index)) {
      ws.cloneToGroup(index, focused);
    }
  }
  for (var g = 0; g < count; g++) {
    for (final id in startup) {
      if (g == focused && given.contains(id)) continue;
      final index = ws.tabIndexOf(id);
      final tabs = ws.groupTabs(g);
      if (index != null && tabs.contains(index) && tabs.length > 1) {
        ws.closeInGroup(g, index);
      }
    }
  }
  ws.focusView(focused);
  if (given.isNotEmpty) {
    final show = ws.tabIndexOf(given.contains(active) ? active : given.first);
    if (show != null) ws.switchTab(show);
  }
  return failed;
}
