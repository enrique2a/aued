// A phone keyboard (or any input method) at work, as Flutter's delta
// model reports it: each change is made to the text the editor gave the
// input method, around the cursor.

import 'package:aued/src/editor_view.dart';
import 'package:flutter/services.dart';

/// What the input method sees now, after the editor's latest changes.
TextEditingValue imeValue(EditorViewState s) {
  s.syncInputMethod();
  return s.currentTextEditingValue;
}

/// The range typing replaces: the text being composed, else the
/// selection.
TextRange _target(TextEditingValue v) {
  final c = v.composing;
  if (c.isValid && !c.isCollapsed) return c;
  return TextRange(start: v.selection.start, end: v.selection.end);
}

TextEditingDelta _change(
  TextEditingValue v,
  TextRange range,
  String text, {
  required TextSelection selection,
  TextRange composing = TextRange.empty,
}) => range.isCollapsed
    ? TextEditingDeltaInsertion(
        oldText: v.text,
        textInserted: text,
        insertionOffset: range.start,
        selection: selection,
        composing: composing,
      )
    : TextEditingDeltaReplacement(
        oldText: v.text,
        replacementText: text,
        replacedRange: range,
        selection: selection,
        composing: composing,
      );

/// Finished text: typed, a chosen candidate, a sentence from voice.
void imeCommit(EditorViewState s, String text) {
  final v = imeValue(s);
  final range = _target(v);
  s.updateEditingValueWithDeltas([
    _change(
      v,
      range,
      text,
      selection: TextSelection.collapsed(offset: range.start + text.length),
    ),
  ]);
}

/// Text being composed (as pinyin is), shown but not in the document.
void imeCompose(EditorViewState s, String text) {
  final v = imeValue(s);
  final range = _target(v);
  final end = range.start + text.length;
  s.updateEditingValueWithDeltas([
    _change(
      v,
      range,
      text,
      selection: TextSelection.collapsed(offset: end),
      composing: TextRange(start: range.start, end: end),
    ),
  ]);
}

/// The keyboard's Backspace: the selection, else `count` UTF-16 units
/// before the cursor.
void imeBackspace(EditorViewState s, [int count = 1]) {
  final v = imeValue(s);
  final sel = v.selection;
  final range = sel.isCollapsed
      ? TextRange(start: sel.start - count, end: sel.start)
      : TextRange(start: sel.start, end: sel.end);
  s.updateEditingValueWithDeltas([
    TextEditingDeltaDeletion(
      oldText: v.text,
      deletedRange: range,
      selection: TextSelection.collapsed(offset: range.start),
      composing: TextRange.empty,
    ),
  ]);
}

/// The keyboard replaces [start, end) of its text (a suggestion, an
/// autocorrection), leaving the cursor at `cursor`.
void imeReplace(
  EditorViewState s,
  int start,
  int end,
  String text, {
  required int cursor,
}) {
  final v = imeValue(s);
  s.updateEditingValueWithDeltas([
    _change(
      v,
      TextRange(start: start, end: end),
      text,
      selection: TextSelection.collapsed(offset: cursor),
    ),
  ]);
}

/// The keyboard moves the cursor (Gboard's swipe on the space bar).
void imeMove(EditorViewState s, int offset) {
  final v = imeValue(s);
  s.updateEditingValueWithDeltas([
    TextEditingDeltaNonTextUpdate(
      oldText: v.text,
      selection: TextSelection.collapsed(offset: offset),
      composing: TextRange.empty,
    ),
  ]);
}

/// The keyboard marks text already there as the word it offers
/// suggestions for (Gboard does, when the cursor goes into a word).
void imeMark(EditorViewState s, int start, int end) {
  final v = imeValue(s);
  s.updateEditingValueWithDeltas([
    TextEditingDeltaNonTextUpdate(
      oldText: v.text,
      selection: v.selection,
      composing: TextRange(start: start, end: end),
    ),
  ]);
}
