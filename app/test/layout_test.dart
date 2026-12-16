// The views kept between runs: written from a workspace, read back
// (refusing what doesn't hold together), and rebuilt with their files.

import 'dart:io';

import 'package:aued/src/aued_ffi.dart';
import 'package:aued/src/layout.dart';
import 'package:flutter_test/flutter_test.dart';

import 'aued_ffi_test.dart' show loadLib;

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory(
      Directory.systemTemp
          .createTempSync('aued_layout_')
          .resolveSymbolicLinksSync(),
    );
    for (final name in ['a', 'b', 'c', 'd']) {
      File('${dir.path}/$name.txt').writeAsStringSync(name.toUpperCase());
    }
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  String file(String name) => '${dir.path}/$name.txt';

  SavedLayout? decode(String text) =>
      SavedLayout.decode(text, maxColumns: 5, maxRows: 3);

  /// The file names group `view` holds, and after "|" the one it shows.
  String group(Workspace ws, int view) {
    String? name(int i) => ws.tabPath(i)?.split('/').last;
    final tabs = [for (final i in ws.groupTabs(view)) name(i)].join(' ');
    return '$tabs | ${name(ws.viewTab(view)!)}';
  }

  test('a layout is written and read back', () {
    ws.open(file('a'));
    ws.splitGroup();
    ws.open(file('b'));
    ws.splitGroup(below: true);
    ws.newTab(); // untitled: not kept
    final text = SavedLayout.of(
      ws,
      [0.4, 0.6],
      [
        [1.0],
        [0.5, 0.5],
      ],
    ).encode();
    final back = decode(text)!;
    expect(back.columns, [1, 2]);
    expect(back.widths, [0.4, 0.6]);
    expect(back.heights, [
      [1.0],
      [0.5, 0.5],
    ]);
    expect(back.focused, 2);
    expect(back.views[0].files, [file('a')]);
    expect(back.views[1].files, [file('a'), file('b')]);
    expect(back.views[1].shown, file('b'));
    expect(back.views[2].files, [file('b')]);
    expect(back.views[2].shown, isNull, reason: 'it shows the untitled tab');
  });

  test('what doesn\'t hold together is refused', () {
    const good =
        '{"columns":[1],"widths":[1],"heights":[[1]],"focused":0,'
        '"views":[{"files":[],"shown":null}]}';
    expect(decode(good), isNotNull);
    for (final bad in [
      '',
      'not json',
      '[]',
      good.replaceFirst('"focused":0', '"focused":1'),
      good.replaceFirst('"columns":[1]', '"columns":[4]'),
      good.replaceFirst('"widths":[1]', '"widths":[0]'),
      good.replaceFirst('"heights":[[1]]', '"heights":[[0.5,0.5]]'),
      '{"columns":[1,1,1,1,1,1],"widths":[1,1,1,1,1,1],'
          '"heights":[[1],[1],[1],[1],[1],[1]],"focused":0,"views":[]}',
    ]) {
      expect(decode(bad), isNull, reason: bad);
    }
  });

  test('a layout comes back with its files, missing ones counted', () {
    final layout = SavedLayout(
      columns: [1, 2],
      widths: [0.5, 0.5],
      heights: [
        [1.0],
        [0.5, 0.5],
      ],
      focused: 1,
      views: [
        SavedView([file('a'), file('b')], file('b')),
        SavedView([file('c'), '${dir.path}/gone.txt'], file('c')),
        SavedView([file('a')], file('a')),
      ],
    );
    expect(restoreLayout(ws, layout, reopen: true), 1);
    expect(ws.groupColumns, [1, 2]);
    expect(ws.tabCount, 3, reason: 'the empty tab gave way');
    expect(group(ws, 0), 'a.txt b.txt | b.txt');
    expect(group(ws, 1), 'c.txt | c.txt');
    expect(group(ws, 2), 'a.txt | a.txt');
    expect(ws.focusedView, 1);
    expect(ws.groupsHolding(ws.tabIndexOf(ws.tabId(0))!), 2);
  });

  test('files given at start join the view being edited, shown', () {
    ws.open(file('d'));
    final layout = SavedLayout(
      columns: [2],
      widths: [1.0],
      heights: [
        [0.5, 0.5],
      ],
      focused: 0,
      views: [
        SavedView([file('a')], file('a')),
        SavedView([file('b')], file('b')),
      ],
    );
    expect(restoreLayout(ws, layout, reopen: true), 0);
    expect(group(ws, 0), 'd.txt a.txt | d.txt');
    expect(group(ws, 1), 'b.txt | b.txt', reason: 'd.txt left it');
    expect(ws.focusedView, 0);
  });

  test('without reopening, the views come back on the start\'s tab', () {
    ws.open(file('d'));
    final layout = SavedLayout(
      columns: [1, 1],
      widths: [0.3, 0.7],
      heights: [
        [1.0],
        [1.0],
      ],
      focused: 1,
      views: [
        SavedView([file('a')], file('a')),
        SavedView([file('b')], file('b')),
      ],
    );
    expect(restoreLayout(ws, layout, reopen: false), 0);
    expect(ws.groupColumns, [1, 1]);
    expect(ws.tabCount, 1);
    expect(group(ws, 0), 'd.txt | d.txt');
    expect(group(ws, 1), 'd.txt | d.txt');
    expect(ws.focusedView, 1);
  });
}
