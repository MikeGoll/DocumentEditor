/// A comment anchored to a range of the currently open document.
///
/// Comments are authored against plain character offsets into the editor's
/// document. [start] is inclusive and [end] is exclusive, mirroring
/// [TextSelection]. Offsets are shifted automatically while the document is
/// edited so a comment keeps pointing at the text it was written about.
class DocumentComment {
  const DocumentComment({
    required this.id,
    required this.start,
    required this.end,
    required this.text,
    required this.author,
    required this.createdAt,
  });

  /// Author used for comments typed in the editor.
  static const String localAuthor = 'You';

  factory DocumentComment.create({
    required int start,
    required int end,
    required String text,
    String? id,
    String author = localAuthor,
    DateTime? createdAt,
  }) {
    final low = start < end ? start : end;
    final high = start < end ? end : start;
    return DocumentComment(
      id: id ?? newId(),
      start: low,
      end: high,
      text: text,
      author: author,
      createdAt: createdAt ?? DateTime.now(),
    );
  }

  final String id;

  /// First character of the commented range (inclusive).
  final int start;

  /// Last character of the commented range (exclusive).
  final int end;

  /// The comment body.
  final String text;

  /// Display name of whoever wrote the comment.
  final String author;

  /// When the comment was created.
  final DateTime createdAt;

  /// Number of characters the comment is anchored to.
  int get length => (end - start).clamp(0, 1 << 30);

  bool get isCollapsed => end <= start;

  /// The commented text, or `null` when [text] is blank.
  String? excerptOf(String documentText) {
    if (documentText.isEmpty) return null;
    final low = start.clamp(0, documentText.length);
    final high = end.clamp(low, documentText.length);
    if (high <= low) return null;
    final excerpt = documentText.substring(low, high).trim();
    return excerpt.isEmpty ? null : excerpt;
  }

  DocumentComment copyWith({int? start, int? end}) {
    if (start == null && end == null) return this;
    return DocumentComment(
      id: id,
      start: start ?? this.start,
      end: end ?? this.end,
      text: text,
      author: author,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'start': start,
    'end': end,
    'text': text,
    'author': author,
    'createdAt': createdAt.toIso8601String(),
  };

  /// Parses a comment produced by [toJson].
  ///
  /// Throws [FormatException] when a required field is missing or of the
  /// wrong type so callers can skip unreadable entries.
  factory DocumentComment.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final text = json['text'];
    final author = json['author'];
    final createdAt = json['createdAt'];
    if (id is! String || text is! String) {
      throw const FormatException('comment is missing an id or text');
    }
    final start = json['start'];
    final end = json['end'];
    if (start is! int || end is! int) {
      throw const FormatException('comment is missing a selection range');
    }
    if (start < 0 || end < 0) {
      throw FormatException('comment range is negative: $start..$end');
    }
    return DocumentComment(
      id: id,
      start: start,
      end: end,
      text: text,
      author: author is String && author.isNotEmpty ? author : localAuthor,
      createdAt: createdAt is String
          ? (DateTime.tryParse(createdAt) ?? DateTime.fromMillisecondsSinceEpoch(0))
          : DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  static int _counter = 0;

  /// Identifiers must stay unique within a document even when several
  /// comments are added in the same clock tick.
  static String newId() {
    _counter += 1;
    return 'comment-${DateTime.now().microsecondsSinceEpoch}-$_counter';
  }
}