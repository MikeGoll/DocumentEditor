import 'package:flutter_quill/flutter_quill.dart';

import 'table.dart';

/// The unicode object-replacement character Quill uses as the plain-text
/// stand-in for an embedded object. Edits must never contain it: it has no
/// meaning outside the document's own plain text.
const String kObjectReplacement = '\uFFFC';

/// A plain-text view of a Quill document that is safe to show to (and edit
/// against) the agent, plus the mapping from its offsets back to the
/// document's own plain-text offsets.
///
/// The document's plain text ([Document.toPlainText]) renders every block
/// embed — such as a table — as a single `￼` (U+FFFC) placeholder. That
/// placeholder is meaningless to an agent, and an edit anchored on it would
/// destroy the embedded table when accepted (the embed character is deleted
/// and the placeholder becomes literal text). This view expands table embeds
/// into flattened, pipe-separated rows — the same flattening the plain-text
/// export uses — so the agent can read tables, while [docEnd] maps every
/// offset of the view back into the document coordinate system where edits
/// are actually applied.
class DocumentText {
  const DocumentText(
    this.text,
    this.docEnd,
    this.embedOffsets,
    this.tableBlocks,
  );

  /// The document as text, with tables flattened to pipe-separated rows.
  final String text;

  /// `docEnd[i]` is the document plain-text offset just after the first
  /// `i` characters of [text]; `docEnd.length == text.length + 1`.
  ///
  /// Every character of a flattened table maps into the document's single
  /// embed character, so the table is only considered consumed at the end
  /// of its last row.
  final List<int> docEnd;

  /// Document offsets of the embed characters (`￼` in the document's plain
  /// text), ascending. An edit range that overlaps one of them would delete
  /// or overwrite an embed and must be rejected.
  final List<int> embedOffsets;

  /// Ranges `[start, end)` of the flattened table blocks in [text],
  /// ascending. An edit range overlapping one of them must be rejected:
  /// inside a table the characters all map into a single document embed
  /// character, so [docOffset] cannot express the overlap on its own.
  final List<({int start, int end})> tableBlocks;

  /// Maps an offset in [text] to the document plain-text offset.
  int docOffset(int viewOffset) => docEnd[viewOffset.clamp(0, text.length)];

  /// Whether the document range `[start, end)` overlaps an embed character.
  bool coversEmbed(int start, int end) =>
      embedOffsets.any((embed) => start < embed + 1 && end > embed);

  /// Whether the range `[start, end)` in [text] overlaps a flattened table.
  bool coversTable(int start, int end) =>
      tableBlocks.any((block) => start < block.end && end > block.start);
}

/// Builds the [DocumentText] view of [document].
DocumentText buildDocumentText(Document document) {
  final sb = StringBuffer();
  final docEnd = <int>[0];
  final embedOffsets = <int>[];
  final tableBlocks = <({int start, int end})>[];
  // Document plain-text offset consumed so far.
  var pos = 0;

  void appendText(String s) {
    for (var i = 0; i < s.length; i++) {
      sb.write(s[i]);
      docEnd.add(pos + i + 1);
    }
    pos += s.length;
  }

  for (final op in document.toDelta().toList()) {
    final data = op.data;
    if (data is String) {
      appendText(data);
    } else if (data is Map) {
      final table = TableEmbed.tryParseOp(data);
      if (table != null) {
        // Expand the table into flattened rows; all of them map into the
        // single document character the embed occupies.
        embedOffsets.add(pos);
        final flattened = table.rows
            .map((row) => row
                .map((cell) =>
                    cell.toPlainText().replaceAll('\n', ' ').trim())
                .join(' | '))
            .join('\n');
        final blockStart = sb.length;
        for (var i = 0; i < flattened.length; i++) {
          sb.write(flattened[i]);
          docEnd.add(i == flattened.length - 1 ? pos + 1 : pos);
        }
        if (flattened.isNotEmpty) {
          tableBlocks.add((start: blockStart, end: sb.length));
        }
        pos += 1;
      } else {
        // Other embeds keep the placeholder the document itself uses.
        embedOffsets.add(pos);
        appendText(kObjectReplacement);
      }
    }
  }

  return DocumentText(
    sb.toString(),
    List.unmodifiable(docEnd),
    List.unmodifiable(embedOffsets),
    List.unmodifiable(tableBlocks),
  );
}