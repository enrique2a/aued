// Calls the real Rust library through the bindings. Build it first:
// `cargo build -p aued-ffi` in the repository root.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aued/src/aued_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// The debug build of the library, relative to app/ (where tests run).
AuedLib loadLib() => AuedLib.load(path: '../target/debug/${libraryFileName()}');

void main() {
  late AuedLib lib;
  late Workspace ws;
  late Directory dir;

  setUpAll(() => lib = loadLib());
  setUp(() {
    ws = lib.newWorkspace();
    dir = Directory.systemTemp.createTempSync('aued_dart_test_');
  });
  tearDown(() {
    ws.dispose();
    dir.deleteSync(recursive: true);
  });

  test('loading a missing library gives a clear error', () {
    expect(
      () => AuedLib.load(path: '/no/such/libaued_ffi.so'),
      throwsA(isA<AuedLibraryException>()),
    );
  });

  test('only Windows tells a remote session', () {
    if (!Platform.isWindows) expect(lib.remoteSession(), isFalse);
  });

  test('a document opens from bytes and saves in two steps', () {
    const address = 'content://docs/document/1';
    final index = ws.openDocument(
      address,
      'notas.txt',
      Uint8List.fromList(utf8.encode('hola')),
    );
    expect(ws.text, 'hola');
    expect(ws.tabIsDocument(index), isTrue);
    expect(ws.tabDisplayName(index), 'notas.txt');
    expect(ws.tabPath(index), address);
    expect(
      ws.openDocument(address, 'notas.txt', Uint8List(0)),
      index,
      reason: 'already open',
    );

    ws.cursor = 4;
    ws.insert('!');
    var save = ws.prepareSave();
    expect(utf8.decode(save.bytes), 'hola!');
    expect(save.keyMade, isFalse);
    expect(ws.isDirty, isTrue, reason: 'until written');
    expect(ws.finishSave(save.token), isTrue);
    expect(ws.isDirty, isFalse);

    // Save as, encrypted with a password, then opened again with it.
    ws.newTab();
    ws.insert('secreto');
    expect(
      () => ws.prepareSave(),
      throwsA(isA<AuedFileException>()),
      reason: 'untitled: where to?',
    );
    save = ws.prepareSave(
      address: 'content://docs/document/2',
      name: 's.age',
      how: DocumentSave.password,
      password: 'x7#Kq9!mPz2w',
    );
    expect(utf8.decode(save.bytes.sublist(0, 6)), 'age-en');
    ws.dropSave(save.token);
    expect(ws.tabIsDocument(ws.activeTab), isFalse, reason: 'not written');
    save = ws.prepareSave(
      address: 'content://docs/document/2',
      name: 's.age',
      how: DocumentSave.password,
      password: 'x7#Kq9!mPz2w',
    );
    expect(ws.finishSave(save.token), isTrue);
    expect(ws.tabDisplayName(ws.activeTab), 's.age');

    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    expect(
      () => other.openDocument('content://x', 's.age', save.bytes),
      throwsA(
        isA<AuedFileException>().having(
          (e) => e.status,
          'status',
          AuedStatus.needsPassword,
        ),
      ),
    );
    other.openDocument(
      'content://x',
      's.age',
      save.bytes,
      password: 'x7#Kq9!mPz2w',
    );
    expect(other.text, 'secreto');
  });

  test('unsaved changes are kept and come back in a new run', () {
    final settings = '${dir.path}/aued/settings';
    final gone = File('${dir.path}/gone.txt')..writeAsStringSync('x');
    var store = lib.openUnsaved(settings);
    ws.insert('una nota');
    ws.open(gone.path);
    ws.insert('más ');
    expect(store.allKept(ws), isFalse);
    store.keep(ws);
    expect(store.allKept(ws), isTrue);
    expect(store.isKept(ws, 0), isTrue);
    store.dispose();
    gone.deleteSync();

    store = lib.openUnsaved(settings);
    addTearDown(store.dispose);
    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    final report = store.restore(other);
    expect(report.tabs, 2);
    expect(report.notFound, [gone.path]);
    expect(report.changed, isEmpty);
    expect(other.tabCount, 2);
    other.switchTab(1);
    expect(other.text, 'más x');
    expect(store.restore(other).tabs, 0, reason: 'once');
    store.clear();
  });

  test('another session is asked to close, and its tabs come here', () {
    final settings = '${dir.path}/aued/settings';
    expect(lib.unsavedOthers(settings), isEmpty);
    final there = lib.openUnsaved(settings);
    ws.insert('allá');
    there.keep(ws);
    expect(lib.unsavedOthers(settings), [1]);
    lib.askToQuit(settings, 1);
    expect(there.quitRequested, isTrue);
    expect(lib.quitState(settings, 1), QuitState.running);
    there.answerQuit(closing: false);
    expect(lib.quitState(settings, 1), QuitState.refused);
    lib.askToQuit(settings, 1);
    there.answerQuit(closing: true);
    there.dispose();
    expect(lib.quitState(settings, 1), QuitState.closed);

    final here = lib.openUnsaved(settings);
    addTearDown(here.dispose);
    expect(here.adopt(), 0);
    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    expect(here.restore(other).tabs, 1);
    expect(other.text, 'allá');
  });

  test('unsaved documents come back from the bytes given', () {
    final settings = '${dir.path}/aued/settings';
    var store = lib.openUnsaved(settings);
    ws.openDocument('content://d/1', 'a.txt', utf8.encode('uno'));
    ws.insert('¡');
    ws.newTab();
    ws.openDocument('content://d/2', 'b.txt', utf8.encode('dos'));
    ws.insert('x');
    store.keep(ws);
    store.dispose();

    store = lib.openUnsaved(settings);
    addTearDown(store.dispose);
    expect(store.documents(), ['content://d/1', 'content://d/2']);
    store.addDocument('content://d/1', utf8.encode('uno'));
    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    final report = store.restore(other);
    expect(report.tabs, 2);
    expect(report.notFound, ['b.txt']);
    expect(other.tabIsDocument(0), isTrue);
    expect(other.tabDisplayName(0), 'a.txt');
    other.switchTab(0);
    expect(other.text, '¡uno');
    expect(other.tabIsDocument(1), isFalse);
  });

  test('the key backs up with a password and comes back elsewhere', () {
    ws.useKey('${dir.path}/old/settings');
    expect(ws.hasKey, isFalse);
    final backup = '${dir.path}/backup.age';
    expect(
      () => ws.backUpKey(backup, 'caballo verde'),
      throwsA(
        isA<AuedFileException>().having(
          (e) => e.status,
          'status',
          AuedStatus.noKey,
        ),
      ),
    );
    ws.insert('secreto');
    final file = '${dir.path}/old/a.age';
    expect(ws.saveAsWithKey(file), isTrue);
    ws.backUpKey(backup, 'caballo verde');

    final other = lib.newWorkspace();
    addTearDown(other.dispose);
    other.useKey('${dir.path}/new/settings');
    AuedStatus failure(void Function() f) {
      try {
        f();
      } on AuedFileException catch (e) {
        return e.status;
      }
      fail('no exception');
    }

    expect(failure(() => other.restoreKey(backup)), AuedStatus.needsPassword);
    expect(
      failure(() => other.restoreKey(backup, password: 'nope')),
      AuedStatus.wrongPassword,
    );
    expect(other.restoreKey(backup, password: 'caballo verde'), (
      result: KeyRestored.installed,
      kept: null,
    ));
    other.open(file);
    expect(other.text, 'secreto');

    // Into the first: a different key, refused, then replaced.
    final fresh = lib.newWorkspace();
    addTearDown(fresh.dispose);
    fresh.useKey('${dir.path}/third/settings');
    fresh.saveAsWithKey('${dir.path}/third/b.age');
    final third = '${dir.path}/third/key.txt';
    expect(failure(() => ws.restoreKey(third)), AuedStatus.alreadyExists);
    final done = ws.restoreKey(third, replace: true);
    expect(done.result, KeyRestored.replaced);
    expect(done.kept, endsWith('key-old.txt'));
  });

  test('password strength: the level, and why when weak', () {
    PasswordRating rate(String p) => lib.passwordStrength(p);
    expect(rate('x7#Kq9!mPz2w'), (
      strength: PasswordStrength.strong,
      weakness: null,
    ));
    expect(rate('kmphvdzgbj').strength, PasswordStrength.fair);
    expect(rate('Zq8#pL2').weakness, PasswordWeakness.short);
    expect(rate('contraseña').weakness, PasswordWeakness.common);
    expect(rate('aaaaaaaaaaaa').weakness, PasswordWeakness.predictable);
    expect(rate('3810572946').weakness, PasswordWeakness.simple);
    expect(rate('').weakness, PasswordWeakness.short);
  });

  test('text in and out keeps every character', () {
    ws.insert('hola ñandú\n你好 🙂 end');
    expect(ws.lineCount, 2);
    expect(ws.lineText(0), 'hola ñandú');
    expect(ws.lineText(1), '你好 🙂 end');
    expect(ws.lineText(9), '');
    expect(ws.lengthChars, 19, reason: 'chars, not UTF-16 units');
    expect(ws.text, 'hola ñandú\n你好 🙂 end');
    expect(ws.lineStart(1), 11);
    expect(ws.cursorLineCol, (1, 8));
  });

  test('editing, undo and motions', () {
    ws.insert('uno dos');
    ws.move(Motion.wordLeft);
    expect(ws.cursor, 4);
    ws.move(Motion.lineStart);
    ws.insert('¡');
    expect(ws.text, '¡uno dos');
    expect(ws.undo(), isTrue);
    expect(ws.text, 'uno dos');
    expect(ws.redo(), isTrue);
    ws.move(Motion.documentEnd);
    ws.deleteBackward(4);
    expect(ws.text, '¡uno');
    ws.cursor = 0;
    ws.deleteForward();
    expect(ws.text, 'uno');
    expect(ws.isDirty, isTrue);
  });

  test('duplicate and delete lines', () {
    expect(ws.deleteLines(), isFalse, reason: 'an empty document');
    ws.insert('uno\ndos');
    ws.cursor = 1;
    ws.duplicateLines();
    expect(ws.text, 'uno\nuno\ndos');
    expect(ws.cursor, 5, reason: 'on the copy');
    expect(ws.deleteLines(), isTrue);
    expect(ws.text, 'uno\ndos');
    expect(ws.undo(), isTrue);
    expect(ws.text, 'uno\nuno\ndos');
  });

  test('mark, copy and word ranges', () {
    ws.insert('uno dos\ntres');
    expect(ws.mark, isNull);
    expect(ws.selectedText, isNull);
    ws.setMark(4);
    ws.cursor = 7;
    expect(ws.mark, 4);
    expect(ws.selectedText, 'dos');
    expect(ws.copyLine(1), 'tres', reason: 'without its line break');
    expect(ws.copyLine(-1), isNull);
    ws.cursor = 5;
    expect(ws.copyWord(), 'dos', reason: 'cursor inside the word');
    expect(ws.wordRangeAt(9), (8, 12));
    ws.clearMark();
    expect(ws.mark, isNull);
  });

  test('find and replace ignore case and accents', () {
    ws.insert('Café cafe CAFÉ');
    expect(ws.findAll('cafe'), [(0, 4), (5, 9), (10, 14)]);
    expect(ws.findAll(''), isEmpty);
    expect(ws.replaceRange(0, 4, 'té'), isTrue);
    expect(ws.replaceAll('cafe', 'x'), 2);
    expect(ws.text, 'té x x');
    ws.undo();
    expect(ws.text, 'té cafe CAFÉ');
  });

  test('tabs: open, already open, move, close', () {
    final a = File('${dir.path}/a.txt')..writeAsStringSync('AAA');
    final b = File('${dir.path}/b.txt')..writeAsStringSync('BBB');
    ws.insert('x'); // so opening adds tabs after the first
    expect(ws.open(a.path), 1);
    expect(ws.open(b.path), 2);
    expect(ws.open('${dir.path}/./a.txt'), 1);
    expect(ws.tabCount, 3);
    expect(ws.text, 'AAA');
    expect(ws.tabPath(0), isNull);
    expect(ws.tabPath(2), b.path);

    ws.insert('!');
    expect(ws.tabIsDirty(1), isTrue);
    expect(ws.switchTab(2), isTrue);
    expect(ws.tabIsDirty(2), isFalse);
    expect(ws.moveTab(2, 0), isTrue);
    expect(ws.activeTab, 0);
    expect(ws.newTab(), 1, reason: 'right after the active tab');
    ws.closeTab(1);
    expect(ws.tabCount, 3);
  });

  test('two views: one tab twice, then two tabs', () {
    ws.insert('uno\ndos\ntres');
    ws.cursor = 4; // "dos"
    expect(ws.viewCount, 1);
    expect(ws.split(), isTrue);
    expect(ws.split(), isFalse);
    expect((ws.viewCount, ws.focusedView), (2, 1));
    expect((ws.viewTab(0), ws.viewTab(1), ws.viewTab(2)), (0, 0, null));

    ws.cursor = 0;
    ws.insert('> ');
    expect(ws.viewCaret(0), (6, null), reason: 'still on "dos"');
    expect(ws.viewCaret(2), isNull);
    expect(ws.focusView(0), isTrue);
    expect(ws.cursor, 6);

    final index = ws.newTab();
    ws.insert('x\nyz');
    expect(ws.showInOtherView(0), isTrue);
    expect((ws.focusedView, ws.viewTab(0)), (1, index));
    expect(ws.tabLineCount(index), 2);
    expect(ws.tabLineText(index, 1), 'yz');
    expect(ws.tabLineStart(index, 1), 2);
    expect(ws.tabLengthChars(index), 4);
    expect(ws.tabLineOf(index, 3), 1);

    ws.focusView(0);
    ws.startBlockAt(0, 0);
    ws.setBlockHead(1, 1);
    ws.focusView(1);
    expect(ws.viewBlockRange(0, 1), (2, 3));
    expect(ws.viewBlockRange(1, 0), isNull);

    ws.unsplit();
    expect((ws.viewCount, ws.focusedView), (1, 0));
  });

  test('groups: split, clone, move and close', () {
    expect((ws.maxGroupColumns, ws.maxGroupRows), (5, 3));
    ws.insert('a'); // tab 0
    expect(ws.splitGroup(), isTrue);
    expect(ws.splitGroup(below: true), isTrue);
    expect(ws.groupColumns, [1, 2]);
    expect(ws.groupPlace(2), (1, 1));
    expect(ws.groupPlace(3), isNull);
    expect((ws.groupId(2), ws.groupId(3)), (2, null));
    expect(ws.groupsHolding(0), 3);

    final b = ws.newTab(); // in group 2
    expect(ws.groupTabs(2), [0, b]);
    expect(ws.groupTabs(0), [0]);
    expect(ws.cloneToGroup(b, 0), isTrue);
    expect(ws.focusedView, 0);
    expect(ws.groupsHolding(b), 2);
    expect(ws.moveToGroup(2, b, 1), isTrue);
    expect(ws.groupTabs(2), [0]);
    expect(ws.moveToGroup(2, b, 1), isFalse, reason: 'not in group 2');

    expect(ws.closeInGroup(0, b), isFalse, reason: 'a clone leaves');
    expect(ws.tabCount, 2);
    expect(ws.closeInGroup(1, b), isTrue, reason: 'the last copy closes');
    expect(ws.tabCount, 1);

    expect(ws.moveToNewGroup(2, 0, below: true), isTrue);
    expect(ws.viewCount, 3, reason: 'group 2 lost its only tab');
    expect(ws.cloneToNewGroup(0), isTrue);
    expect(ws.groupColumns, [1, 2, 1], reason: 'right of the focused one');
  });

  test('open or new, and tab ids', () {
    final path = '${dir.path}/nuevo 你好.txt';
    final first = ws.tabId(0);
    expect(ws.openOrNew(path), 0, reason: 'the empty tab is replaced');
    expect(ws.tabPath(0), path);
    expect(File(path).existsSync(), isFalse);
    expect(ws.tabIndexOf(first), isNull);
    final id = ws.tabId(0);
    ws.newTab();
    ws.moveTab(1, 0);
    expect(ws.tabIndexOf(id), 1);
    expect(
      () => ws.open('${dir.path}/otro.txt'),
      throwsA(isA<AuedFileException>()),
    );
  });

  test('file errors carry a status and a message', () {
    final latin1 = File('${dir.path}/latin1.txt')
      ..writeAsBytesSync([0x63, 0x61, 0x66, 0xe9]);
    Matcher fails(AuedStatus status) => throwsA(
      isA<AuedFileException>()
          .having((e) => e.status, 'status', status)
          .having((e) => e.message, 'message', isNotEmpty),
    );
    expect(
      () => ws.open('${dir.path}/missing.txt'),
      fails(AuedStatus.notFound),
    );
    expect(() => ws.open(latin1.path), fails(AuedStatus.notUtf8));
    expect(() => ws.open(dir.path), fails(AuedStatus.isFolder));
    expect(() => ws.save(), fails(AuedStatus.invalidArgument));
    expect(ws.tabCount, 1);
  });

  test('save as, then save', () {
    final path = '${dir.path}/nuevo.txt';
    ws.insert('uno');
    ws.saveAs(path);
    expect(ws.isDirty, isFalse);
    expect(ws.tabPath(0), path);
    ws.insert(' dos');
    ws.save();
    expect(File(path).readAsStringSync(), 'uno dos');
  });

  test('translations with variables, in each language', () {
    expect(lib.translate('es', 'saved'), 'Guardado');
    expect(lib.translate('zh-CN', 'saved'), '已保存');
    expect(
      lib.translate('es', 'opened', {'file': 'mi archivo.txt'}),
      'Abierto mi archivo.txt',
    );
    expect(
      lib.translate('en', 'open-failed', {'file': 'x.txt', 'error': 'denied'}),
      "Can't open x.txt: denied",
    );
    expect(['en', 'es', 'zh-CN'], contains(lib.startupLanguage('es_MX')));
  });

  test('char and UTF-16 offsets convert both ways', () {
    const text = 'a🙂b你';
    expect(charToUtf16(text, 0), 0);
    expect(charToUtf16(text, 2), 3, reason: '🙂 is two UTF-16 units');
    expect(charToUtf16(text, 4), 5);
    expect(charToUtf16(text, 99), 5);
    expect(utf16ToChar(text, 3), 2);
    expect(utf16ToChar(text, 5), 4);
    expect(utf16ToChar(text, 2), 2, reason: 'inside 🙂 rounds up');
  });
}
