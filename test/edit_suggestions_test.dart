import 'dart:io';

import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/documents/edit_suggestions.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late DocumentState document;
  late EditSuggestionController suggestions;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('edit_suggestions_test');
    document = DocumentState();
    suggestions = EditSuggestionController(document);
  });

  tearDown(() async {
    suggestions.dispose();
    document.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<void> open(String content) async {
    final file = File('${tempDir.path}/doc.txt')
      ..writeAsStringSync(content);
    await document.openFile(file.path);
  }

  /// Whether any suggestion marker attribute is left in the document.
  bool hasMarkers() {
    return document.quill.document.toDelta().toList().any((op) {
      final attributes = op.attributes;
      return attributes != null &&
          (attributes.containsKey(kAiDeleteKey) ||
              attributes.containsKey(kAiInsertKey));
    });
  }

  group('proposeEdits', () {
    test('marks the original and inserts the proposal inline', () async {
      await open('Hello world\n');

      final proposed =
          suggestions.proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);

      expect(proposed, 1);
      expect(suggestions.hasSuggestions, isTrue);
      // Both variants are present until the user decides.
      expect(document.quill.document.toPlainText(), 'Hello worldthere\n');

      final suggestion = suggestions.suggestions.single;
      expect(suggestion.isAppend, isFalse);
      expect(suggestion.oldTextOf(document.quill.document.toPlainText()),
          'world');
      expect(suggestion.newTextOf(document.quill.document.toPlainText()),
          'there');
      // The original carries the strikethrough marker, the proposal the
      // insert marker.
      final ops = document.quill.document.toDelta().toList();
      final deleted =
          ops.where((op) => op.attributes?[kAiDeleteKey] != null).toList();
      final inserted =
          ops.where((op) => op.attributes?[kAiInsertKey] != null).toList();
      expect(deleted.map((op) => op.data).join(), 'world');
      expect(inserted.map((op) => op.data).join(), 'there');
    });

    test('appends without an original', () async {
      await open('Hi\n');

      suggestions
          .proposeEdits(const [TextEdit(oldText: '', newText: '\nMore')]);

      expect(document.quill.document.toPlainText(), 'Hi\nMore\n');
      final suggestion = suggestions.suggestions.single;
      expect(suggestion.isAppend, isTrue);
      expect(suggestion.newTextOf(document.quill.document.toPlainText()),
          '\nMore');
    });

    test('groups a multi-line replacement into one suggestion', () async {
      await open('alpha\nbeta\n');

      suggestions.proposeEdits(const [
        TextEdit(oldText: 'alpha\nbeta', newText: 'gamma'),
      ]);

      expect(suggestions.suggestions, hasLength(1));
      final suggestion = suggestions.suggestions.single;
      expect(suggestion.oldTextOf(document.quill.document.toPlainText()),
          'alpha\nbeta');
      expect(suggestion.newTextOf(document.quill.document.toPlainText()),
          'gamma');
    });

    test('skips edits that change nothing', () async {
      await open('Same\n');

      final proposed = suggestions
          .proposeEdits(const [TextEdit(oldText: 'Same', newText: 'Same')]);

      expect(proposed, 0);
      expect(suggestions.hasSuggestions, isFalse);
      expect(document.quill.document.toPlainText(), 'Same\n');
    });

    test('rejects missing, ambiguous and overlapping edits atomically',
        () async {
      await open('one one two\n');

      expect(
        () => suggestions.proposeEdits(
            const [TextEdit(oldText: 'missing', newText: 'x')]),
        throwsA(isA<DocumentEditException>()),
      );
      expect(
        () => suggestions.proposeEdits(
            const [TextEdit(oldText: 'one', newText: 'x')]),
        throwsA(isA<DocumentEditException>()),
      );
      expect(
        () => suggestions.proposeEdits(const [
          TextEdit(oldText: 'one one', newText: 'a'),
          TextEdit(oldText: 'one two', newText: 'b'),
        ]),
        throwsA(isA<DocumentEditException>()),
      );
      expect(suggestions.hasSuggestions, isFalse);
      expect(document.quill.document.toPlainText(), 'one one two\n');
    });

    test('throws when no document is open', () {
      expect(
        () => suggestions
            .proposeEdits(const [TextEdit(oldText: 'a', newText: 'b')]),
        throwsA(isA<DocumentEditException>()),
      );
    });
  });

  group('accept', () {
    test('removes the original and keeps the proposal', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);

      suggestions.accept(suggestions.suggestions.single.id);

      expect(document.quill.document.toPlainText(), 'Hello there\n');
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasMarkers(), isFalse);
    });

    test('accepting an append keeps the text', () async {
      await open('Hi\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: '', newText: '\nMore')]);

      suggestions.accept(suggestions.suggestions.single.id);

      expect(document.quill.document.toPlainText(), 'Hi\nMore\n');
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasMarkers(), isFalse);
    });

    test('accept is undoable', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);
      final id = suggestions.suggestions.single.id;

      suggestions.accept(id);
      document.quill.undo();

      // The suggestion is back, exactly as before.
      expect(document.quill.document.toPlainText(), 'Hello worldthere\n');
      expect(suggestions.suggestions.single.id, id);
    });

    test('ignores unknown ids', () async {
      await open('Hello\n');
      suggestions.accept('nope');
      expect(document.quill.document.toPlainText(), 'Hello\n');
    });
  });

  group('acceptAll', () {
    test('accepts every suggestion in one step', () async {
      await open('Hello world and friends\n');
      suggestions.proposeEdits(const [
        TextEdit(oldText: 'world', newText: 'there'),
        TextEdit(oldText: 'friends', newText: 'family'),
      ]);
      expect(suggestions.suggestions, hasLength(2));

      suggestions.acceptAll();

      expect(document.quill.document.toPlainText(),
          'Hello there and family\n');
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasMarkers(), isFalse);
    });

    test('accepts a mix of replacements and appends', () async {
      await open('alpha beta\n');
      suggestions.proposeEdits(const [
        TextEdit(oldText: 'alpha', newText: 'gamma'),
        TextEdit(oldText: '', newText: '\nExtra line'),
      ]);
      expect(suggestions.suggestions, hasLength(2));

      suggestions.acceptAll();

      expect(document.quill.document.toPlainText(),
          'gamma beta\nExtra line\n');
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasMarkers(), isFalse);
    });

    test('acceptAll is a single undo step', () async {
      await open('alpha beta\n');
      suggestions.proposeEdits(const [
        TextEdit(oldText: 'alpha', newText: 'gamma'),
        TextEdit(oldText: 'beta', newText: 'delta'),
      ]);

      // While pending, both variants are present.
      expect(document.quill.document.toPlainText(),
          'alphagamma betadelta\n');

      suggestions.acceptAll();
      expect(document.quill.document.toPlainText(),
          'gamma delta\n');

      document.quill.undo();

      // Both proposals are back in one undo step, exactly as before.
      expect(document.quill.document.toPlainText(),
          'alphagamma betadelta\n');
      expect(suggestions.suggestions, hasLength(2));
    });

    test('is a no-op when nothing is pending', () async {
      await open('Hello\n');
      suggestions.acceptAll();
      expect(document.quill.document.toPlainText(), 'Hello\n');
    });
  });

  group('reject', () {
    test('removes the proposal and restores the original', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);

      suggestions.reject(suggestions.suggestions.single.id);

      expect(document.quill.document.toPlainText(), 'Hello world\n');
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasMarkers(), isFalse);
    });

    test('rejecting an append removes the text', () async {
      await open('Hi\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: '', newText: '\nMore')]);

      suggestions.reject(suggestions.suggestions.single.id);

      expect(document.quill.document.toPlainText(), 'Hi\n');
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasMarkers(), isFalse);
    });

    test('reject keeps the original formatting', () async {
      await open('Hello world\n');
      // Make "world" bold, then propose a replacement.
      document.quill.formatText(6, 5, Attribute.bold);
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);

      suggestions.reject(suggestions.suggestions.single.id);

      expect(document.quill.document.toPlainText(), 'Hello world\n');
      final delta = document.quill.document.toDelta().toJson();
      // The restored "world" is bold again and carries no markers.
      final worldOp = delta
          .whereType<Map<String, dynamic>>()
          .firstWhere((op) => op['insert'] == 'world');
      expect((worldOp['attributes'] as Map?)?['bold'], true);
      expect(worldOp['attributes'], isNot(contains(kAiDeleteKey)));
    });

    test('ignore unknown ids', () async {
      await open('Hello\n');
      suggestions.reject('nope');
      expect(document.quill.document.toPlainText(), 'Hello\n');
    });
  });

  group('lifecycle', () {
    test('suggestions survive unrelated user edits', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);
      final id = suggestions.suggestions.single.id;

      // The user types elsewhere in the document.
      document.quill.replaceText(
          0, 0, 'Note: ', const TextSelection.collapsed(offset: 6));
      await Future<void>.delayed(Duration.zero);

      expect(suggestions.suggestions.single.id, id);
      expect(document.quill.document.toPlainText(),
          'Note: Hello worldthere\n');

      // Accepting still lands on the right range.
      suggestions.accept(id);
      expect(document.quill.document.toPlainText(), 'Note: Hello there\n');
    });

    test('suggestions are dropped when the document is switched', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);
      expect(suggestions.hasSuggestions, isTrue);

      final other = File('${tempDir.path}/other.txt')..writeAsStringSync('Bye\n');
      await document.openFile(other.path);

      expect(suggestions.hasSuggestions, isFalse);
      expect(document.quill.document.toPlainText(), 'Bye\n');
    });

    test('undoing the proposal removes the suggestion', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);
      expect(suggestions.hasSuggestions, isTrue);

      document.quill.undo();
      await Future<void>.delayed(Duration.zero);

      expect(suggestions.hasSuggestions, isFalse);
      expect(document.quill.document.toPlainText(), 'Hello world\n');
      expect(hasMarkers(), isFalse);
    });
  });

  group('Delta sanity', () {
    test('marked deltas serialize without losing markers', () async {
      await open('Hello world\n');
      suggestions
          .proposeEdits(const [TextEdit(oldText: 'world', newText: 'there')]);

      // Round-tripping through JSON (as the editor's document does) keeps
      // the marker attributes.
      final json = document.quill.document.toDelta().toJson();
      final restored =
          Document.fromDelta(Delta.fromJson(json.cast<Map<String, dynamic>>()));
      expect(restored.toPlainText(), 'Hello worldthere\n');
      expect(
        restored.toDelta().toList().any(
            (op) => op.attributes?.containsKey(kAiInsertKey) ?? false),
        isTrue,
      );
    });
  });
}