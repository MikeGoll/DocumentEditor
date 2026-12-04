import 'document_comment.dart';

/// A comment resolved against the current text of a document.
///
/// A [DocumentComment] stores only character offsets. Those offsets say
/// nothing about *where* the comment sits once the document is read as plain
/// text, so a reader that only sees [DocumentComment.text] knows what was
/// written but not what it was written about. Resolving a comment against the
/// document text turns the offsets into the context a reader needs:
///
/// * [coveredText] — the range the comment is anchored to, i.e. the text the
///   user highlighted in the editor,
/// * [before] and [after] — a window of the text around that range,
/// * [start], [end] and [line] — where the anchor sits, so a reader can page
///   to it (for example with `read_document` and an offset).
///
/// Resolution is best-effort: the document may have changed since the comment
/// was written, so offsets outside the text are clamped into it and
/// [matchesDocument] reports whether the stored range survived untouched.
class CommentAnchor {
  const CommentAnchor._({
    required this.comment,
    required this.start,
    required this.end,
    required this.coveredText,
    required this.coveredTruncated,
    required this.coveredLength,
    required this.before,
    required this.beforeTruncated,
    required this.after,
    required this.afterTruncated,
    required this.line,
    required this.endLine,
    required this.matchesDocument,
  });

  /// Resolves [comment] against [documentText].
  ///
  /// [coveredChars] and [contextChars] bound how much of the anchored range
  /// and of the text around it is kept, so one comment cannot crowd out the
  /// rest of what a reader is shown.
  factory CommentAnchor.resolve(
    DocumentComment comment,
    String documentText, {
    int coveredChars = 400,
    int contextChars = 200,
  }) {
    final limit = documentText.length;
    final start = _clamp(comment.start, limit);
    final end = _clamp(comment.end, limit);
    // A reversed range points nowhere; treat it as the empty range at its
    // start rather than throwing on `substring`.
    final low = start < end ? start : end;
    final high = start < end ? end : start;

    String? covered = _inline(documentText.substring(low, high));
    var coveredTruncated = false;
    if (covered != null && covered.length > coveredChars) {
      covered = _shorten(covered, coveredChars, ellipsisAtStart: false);
      coveredTruncated = true;
    }

    String? before = _inline(documentText.substring(0, low));
    var beforeTruncated = false;
    if (before != null && before.length > contextChars) {
      // Keep the part closest to the anchor: the reader needs the run-up.
      before = _shorten(before, contextChars, ellipsisAtStart: true);
      beforeTruncated = true;
    }

    String? after = _inline(documentText.substring(high));
    var afterTruncated = false;
    if (after != null && after.length > contextChars) {
      after = _shorten(after, contextChars, ellipsisAtStart: false);
      afterTruncated = true;
    }

    var line = 1;
    var endLine = 1;
    for (var i = 0; i < high; i++) {
      if (documentText.codeUnitAt(i) != 0x0A) continue;
      endLine++;
      if (i < low) line++;
    }

    return CommentAnchor._(
      comment: comment,
      start: low,
      end: high,
      coveredText: covered,
      coveredTruncated: coveredTruncated,
      coveredLength: high - low,
      before: before,
      beforeTruncated: beforeTruncated,
      after: after,
      afterTruncated: afterTruncated,
      line: line,
      endLine: endLine,
      matchesDocument: comment.start == low && comment.end == high,
    );
  }

  /// The comment this anchor describes.
  final DocumentComment comment;

  /// First character of the anchored range in the document (inclusive).
  final int start;

  /// Last character of the anchored range in the document (exclusive).
  final int end;

  /// The text the comment is anchored to, with runs of whitespace (including
  /// line breaks) collapsed to single spaces, or `null` when the range is
  /// empty or holds nothing but whitespace.
  final String? coveredText;

  /// Whether [coveredText] was shortened because the anchored range is
  /// longer than the limit. [coveredLength] still reports the real size.
  final bool coveredTruncated;

  /// Characters the comment is anchored to in the document, before any
  /// shortening.
  final int coveredLength;

  /// Text immediately before the anchor, or `null` when there is none.
  final String? before;

  /// Whether [before] was shortened to fit the context limit.
  final bool beforeTruncated;

  /// Text immediately after the anchor, or `null` when there is none.
  final String? after;

  /// Whether [after] was shortened to fit the context limit.
  final bool afterTruncated;

  /// 1-based line the anchor starts on.
  final int line;

  /// 1-based line the anchor ends on; equals [line] for a one-line range.
  final int endLine;

  /// Whether the stored range still lies inside the document. `false` means
  /// the offsets were clamped, so the quoted text may not be what the comment
  /// was written about any more.
  final bool matchesDocument;

  /// Whether the comment covers any visible text.
  bool get hasCoveredText => coveredText != null;

  /// Characters of the document [coveredText] actually reproduces: the quote
  /// without the ellipsis that marks a shortened range.
  int get quotedLength {
    final covered = coveredText;
    if (covered == null) return 0;
    var length = covered.length;
    if (covered.startsWith('\u2026')) length--;
    if (covered.endsWith('\u2026')) length--;
    return length;
  }

  /// The range as a reader would name it: `4–10`, or `4` when collapsed.
  String get positionLabel =>
      end > start ? '$start–$end' : '$start';

  static int _clamp(int offset, int limit) {
    if (offset < 0) return 0;
    if (offset > limit) return limit;
    return offset;
  }

  /// Collapses runs of whitespace — line breaks included — into single
  /// spaces, or returns `null` when nothing readable is left.
  ///
  /// Quoting a multi-line range on one line keeps every comment on a single
  /// prompt line; [line] and [endLine] carry the position information.
  static String? _inline(String text) {
    final collapsed = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return collapsed.isEmpty ? null : collapsed;
  }

  /// Shortens [text] to at most [maxChars] characters, cutting at a space so
  /// words stay whole and marking the cut with an ellipsis.
  ///
  /// [ellipsisAtStart] keeps the *end* of [text] (used for the text before an
  /// anchor, where the last words are the ones next to the comment);
  /// otherwise the *beginning* is kept.
  static String _shorten(
    String text,
    int maxChars, {
    required bool ellipsisAtStart,
  }) {
    if (maxChars <= 0) return '';
    if (text.length <= maxChars) return text;
    if (ellipsisAtStart) {
      // Keep the tail, starting after the first space inside the window.
      final space = text.indexOf(' ', text.length - maxChars);
      final cut = space >= 0 ? space + 1 : text.length - maxChars;
      return '…${text.substring(cut)}';
    }
    // Keep the head, stopping at the last space inside the window.
    final space = text.lastIndexOf(' ', maxChars);
    final cut = space > 0 ? space : maxChars;
    return '${text.substring(0, cut).trimRight()}…';
  }
}