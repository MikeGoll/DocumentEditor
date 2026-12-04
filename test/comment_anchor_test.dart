import 'package:document_editor/src/comments/comment_anchor.dart';
import 'package:document_editor/src/comments/document_comment.dart';
import 'package:flutter_test/flutter_test.dart';

DocumentComment comment({
  String id = 'c1',
  required int start,
  required int end,
  String text = 'Note',
  String author = 'You',
}) =>
    DocumentComment.create(
      id: id,
      start: start,
      end: end,
      text: text,
      author: author,
    );

void main() {
  group('CommentAnchor.resolve', () {
    // Characters:  0123456789...
    const text = 'The quick brown fox\njumps over the lazy dog.\n';

    test('quotes the covered range and its surroundings', () {
      // "lazy" sits at characters 35..39, on the second line.
      final anchor = CommentAnchor.resolve(comment(start: 35, end: 39), text);

      expect(anchor.coveredText, 'lazy');
      expect(anchor.coveredLength, 4);
      expect(anchor.hasCoveredText, isTrue);
      expect(anchor.before, 'The quick brown fox jumps over the');
      expect(anchor.after, 'dog.');
      expect(anchor.line, 2);
      expect(anchor.endLine, 2);
      expect(anchor.matchesDocument, isTrue);
      expect(anchor.positionLabel, '35\u201339');
    });

    test('collapses line breaks inside a multi-line range', () {
      final anchor = CommentAnchor.resolve(comment(start: 10, end: 34), text);

      // The range spans the line break, which becomes a single space.
      expect(anchor.coveredText, 'brown fox jumps over the');
      expect(anchor.line, 1);
      expect(anchor.endLine, 2);
      expect(anchor.positionLabel, '10\u201334');
    });

    test('reports no covered text for a collapsed anchor', () {
      final anchor = CommentAnchor.resolve(comment(start: 3, end: 3), text);

      expect(anchor.coveredText, isNull);
      expect(anchor.hasCoveredText, isFalse);
      expect(anchor.coveredLength, 0);
      expect(anchor.before, 'The');
      expect(anchor.after, 'quick brown fox jumps over the lazy dog.');
      expect(anchor.positionLabel, '3');
    });

    test('reports no covered text for a whitespace-only range', () {
      final anchor = CommentAnchor.resolve(comment(start: 3, end: 4), text);

      expect(anchor.coveredText, isNull);
      expect(anchor.coveredLength, 1);
    });

    test('keeps the whole range when it fits the limits', () {
      final anchor = CommentAnchor.resolve(
        comment(start: 0, end: text.length),
        text,
        coveredChars: 1000,
        contextChars: 1000,
      );

      expect(anchor.coveredText, 'The quick brown fox jumps over the lazy dog.');
      expect(anchor.coveredTruncated, isFalse);
      expect(anchor.before, isNull);
      expect(anchor.after, isNull);
      expect(anchor.beforeTruncated, isFalse);
      expect(anchor.afterTruncated, isFalse);
    });

    test('shortens a long range at a word boundary and reports its size', () {
      final anchor = CommentAnchor.resolve(
        comment(start: 0, end: 19),
        text,
        coveredChars: 12,
      );

      expect(anchor.coveredText, 'The quick\u2026');
      expect(anchor.coveredTruncated, isTrue);
      expect(anchor.coveredLength, 19);
    });

    test('shortens the context but keeps the words next to the anchor', () {
      final anchor = CommentAnchor.resolve(
        comment(start: 35, end: 39),
        text,
        contextChars: 10,
      );

      expect(anchor.before, '\u2026over the');
      expect(anchor.beforeTruncated, isTrue);
      expect(anchor.after, 'dog.');
      expect(anchor.afterTruncated, isFalse);
    });

    test('clamps an anchor that lies outside the document', () {
      final anchor = CommentAnchor.resolve(comment(start: 20, end: 99), text);

      expect(anchor.start, 20);
      expect(anchor.end, text.length);
      expect(anchor.matchesDocument, isFalse);
      expect(anchor.coveredText, 'jumps over the lazy dog.');
    });

    test('treats a reversed range as the empty range at its start', () {
      // A sidecar can hold a reversed range: [DocumentComment.create] swaps
      // the offsets, but a hand-edited file need not.
      final reversed = DocumentComment(
        id: 'reversed',
        start: 10,
        end: 4,
        text: 'Note',
        author: 'You',
        createdAt: DateTime.utc(2024),
      );

      final anchor = CommentAnchor.resolve(reversed, text);

      expect(anchor.start, 4);
      expect(anchor.end, 10);
      expect(anchor.coveredText, 'quick');
      expect(anchor.matchesDocument, isFalse);
    });

    test('counts the quoted characters without the ellipsis', () {
      final full = CommentAnchor.resolve(comment(start: 0, end: 19), text);
      final short = CommentAnchor.resolve(
        comment(start: 0, end: 19),
        text,
        coveredChars: 12,
      );

      expect(full.quotedLength, 19);
      expect(short.quotedLength, 9);
    });

    test('handles an empty document', () {
      final anchor = CommentAnchor.resolve(comment(start: 0, end: 5), '');

      expect(anchor.coveredText, isNull);
      expect(anchor.before, isNull);
      expect(anchor.after, isNull);
      expect(anchor.line, 1);
      expect(anchor.endLine, 1);
      expect(anchor.matchesDocument, isFalse);
    });

    test('keeps the comment it describes', () {
      final original = comment(start: 35, end: 39, text: 'Rewrite this');

      expect(CommentAnchor.resolve(original, text).comment, same(original));
    });
  });
}