import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

import 'document_format.dart';
import 'document_state.dart';
import 'document_text.dart';
import 'markdown_tables.dart';
import 'table.dart';

/// Marks a span of inserted text as an AI suggestion to be *deleted*
/// (the struck-through original of a replacement).
const String kAiDeleteKey = 'ai_delete';

/// Marks a span of inserted text as an AI suggestion (proposed new text).
const String kAiInsertKey = 'ai_insert';

/// Carries the id of the proposal a marked span belongs to.
///
/// Quill merges adjacent delta operations with equal attributes; without a
/// per-proposal id, two suggestions landing next to each other would fuse
/// into one operation (and one suggestion). The scanner treats a differing
/// id as a group boundary.
const String kAiIdKey = 'ai_id';

/// Classification of a delta operation while scanning for suggestions.
enum _Marker { none, delete, insert }

/// One pending AI edit suggestion found in the document.
///
/// A replacement suggestion owns two adjacent spans: the original text,
/// kept in the document and marked with [kAiDeleteKey] (rendered with a
/// strikethrough), and the proposed text, inserted right after it and
/// marked with [kAiInsertKey]. An append suggestion (the agent proposed
/// text with no original) has an empty original span.
///
/// Suggestions are discovered by scanning the document for marker
/// attributes, so their ranges always reflect the current document state;
/// [id] is derived from the suggestion's content and position in the scan,
/// staying stable while the rest of the document is edited.
class AiEditSuggestion {
  const AiEditSuggestion({
    required this.id,
    required this.oldStart,
    required this.oldEnd,
    required this.newStart,
    required this.newEnd,
    required this.oldFormatting,
    required this.newFormatting,
  });

  /// Stable identifier for accept/deny calls.
  final String id;

  /// Range of the struck-through original text (empty for appends).
  final int oldStart;
  final int oldEnd;

  /// Range of the proposed text.
  final int newStart;
  final int newEnd;

  /// Inline formatting of the original text (without marker attributes),
  /// restored when the suggestion is denied.
  final Map<String, dynamic>? oldFormatting;

  /// Inline formatting of the proposed text (without marker attributes),
  /// kept when the suggestion is accepted.
  final Map<String, dynamic>? newFormatting;

  /// The struck-through original text.
  String oldTextOf(String documentText) =>
      documentText.substring(oldStart.clamp(0, documentText.length),
          oldEnd.clamp(0, documentText.length));

  /// The proposed text.
  String newTextOf(String documentText) =>
      documentText.substring(newStart.clamp(0, documentText.length),
          newEnd.clamp(0, documentText.length));

  /// Whether this suggestion only proposes new text (no original).
  bool get isAppend => oldEnd <= oldStart;

  @override
  bool operator ==(Object other) =>
      other is AiEditSuggestion &&
      other.id == id &&
      other.oldStart == oldStart &&
      other.oldEnd == oldEnd &&
      other.newStart == newStart &&
      other.newEnd == newEnd;

  @override
  int get hashCode =>
      Object.hash(id, oldStart, oldEnd, newStart, newEnd);
}

/// Manages the AI edit suggestions of the currently open document.
///
/// The agent proposes edits with [proposeEdits]; each proposal is written
/// into the live document as marked spans: the original text kept and
/// marked with [kAiDeleteKey], the proposed text inserted after it and
/// marked with [kAiInsertKey]. The editor renders the markers (strikethrough
/// / highlight) via its custom style builder and offers Accept and Deny
/// controls ([accept] / [reject]) next to each suggestion, plus a bulk
/// [acceptAll] for sweeping proposals.
///
/// Suggestions live only in the editor: they are not saved to disk, they
/// do not survive closing the document, and every accept/deny is its own
/// undo step.
class EditSuggestionController extends ChangeNotifier {
  EditSuggestionController(this._document) {
    _rescan();
    _document.quill.addListener(_handleEditorChanged);
    _document.addListener(_handleDocumentChanged);
  }

  final DocumentState _document;

  List<AiEditSuggestion> _suggestions = const [];
  String _lastText = '';
  String? _lastPath;

  /// Distinguishes proposals so adjacent marked spans never fuse.
  int _proposalCounter = 0;

  /// The pending suggestions of the current document, in document order.
  List<AiEditSuggestion> get suggestions => List.unmodifiable(_suggestions);

  /// Whether the document has at least one pending suggestion.
  bool get hasSuggestions => _suggestions.isNotEmpty;

  /// Proposes [edits] as inline suggestions and returns how many were
  /// proposed.
  ///
  /// Uses the same content anchoring and validation as
  /// [DocumentState.applyTextEdits]: every non-empty [TextEdit.oldText]
  /// must match exactly one place in the current document, and edits must
  /// not overlap. If any edit fails to locate, nothing is proposed and a
  /// [DocumentEditException] is thrown.
  int proposeEdits(List<TextEdit> edits) {
    if (!_document.hasDocument) {
      throw const DocumentEditException('No document is open.');
    }
    final document = _document.quill.document;
    // Edits are matched against the agent view of the document (tables
    // flattened to pipe-separated rows instead of ￼ placeholders) and
    // applied at the mapped document offsets.
    final docText = buildDocumentText(document);
    final text = docText.text;
    final ops = document.toDelta().toList();

    // Locate every edit in the document as it is now (same rules and
    // error messages as DocumentState.applyTextEdits).
    final ranges =
        <({int order, int start, int end, String insert})>[];
    for (final (order, edit) in edits.indexed) {
      if (edit.oldText.contains(kObjectReplacement) ||
          edit.newText.contains(kObjectReplacement)) {
        throw const DocumentEditException(
          'An edit includes the "$kObjectReplacement" placeholder, which '
          'marks an embedded object such as a table. Embedded objects cannot '
          'be edited as text; read the document again and edit the text '
          'around the embedded object instead.',
        );
      }
      if (edit.oldText.isEmpty) {
        if (edit.newText.isEmpty) continue;
        // Append before the document's mandatory trailing newline.
        final at = text.length - 1;
        ranges.add(
            (order: order, start: docText.docOffset(at), end: docText.docOffset(at), insert: edit.newText));
        continue;
      }
      final start = text.indexOf(edit.oldText);
      if (start < 0) {
        throw DocumentEditException(
          'Text not found: "${_preview(edit.oldText)}". The document may have '
          'changed since you last read it.',
        );
      }
      if (text.indexOf(edit.oldText, start + 1) >= 0) {
        throw DocumentEditException(
          'Text appears more than once: "${_preview(edit.oldText)}". Include '
          'more surrounding text so it matches exactly one place.',
        );
      }
      final end = start + edit.oldText.length;
      var insert = edit.newText;
      // Quill documents must keep their final newline.
      if (end == text.length && !insert.endsWith('\n')) insert = '$insert\n';
      if (edit.oldText == insert) continue;
      // Map the matched range into document coordinates and reject ranges
      // that would delete or overwrite an embedded object (such as a table).
      final docStart = docText.docOffset(start);
      final docEnd = docText.docOffset(end);
      if (docText.coversTable(start, end) ||
          docText.coversEmbed(docStart, docEnd)) {
        throw DocumentEditException(
          'The edit covers an embedded object (such as a table), which '
          'cannot be edited as text: "${_preview(edit.oldText)}". Choose '
          'text that stops before or after the embedded object.',
        );
      }
      ranges.add(
          (order: order, start: docStart, end: docEnd, insert: insert));
    }
    ranges.sort((a, b) =>
        a.start != b.start ? a.start.compareTo(b.start) : a.order.compareTo(b.order));
    for (var i = 1; i < ranges.length; i++) {
      if (ranges[i].start < ranges[i - 1].end) {
        throw const DocumentEditException(
          'Two edits overlap the same text. Combine them into one edit.',
        );
      }
    }

    final delta = Delta();
    var cursor = 0;
    var proposed = 0;
    for (final range in ranges) {
      proposed++;
      _proposalCounter++;
      final markers = {kAiIdKey: 'p$_proposalCounter'};
      if (range.start > cursor) delta.retain(range.start - cursor);
      final attributes = range.end > range.start
          ? DocumentState.inlineAttributesAt(ops, range.start)
          : (range.start > 0
              ? DocumentState.inlineAttributesAt(ops, range.start - 1)
              : null);
      if (range.end > range.start) {
        // Keep the original in place, marked for strikethrough.
        delta.delete(range.end - range.start);
        _insertMarked(delta, text.substring(range.start, range.end),
            {...?attributes, kAiDeleteKey: true, ...markers});
      }
      // The proposal follows immediately, marked as inserted text.
      _insertMarked(
          delta, range.insert, {...?attributes, kAiInsertKey: true, ...markers});
      cursor = range.end;
    }
    if (proposed == 0) return 0;

    _compose(delta);
    return proposed;
  }

  /// Accepts the suggestion with [id]: the struck-through original is
  /// removed and the proposed text stays, without any suggestion marker.
  /// Does nothing when no suggestion has that identifier.
  void accept(String id) {
    final suggestion = _byId(id);
    if (suggestion == null) return;
    final text = _document.quill.document.toPlainText();
    final newText = text.substring(suggestion.newStart, suggestion.newEnd);

    final delta = Delta();
    if (!suggestion.isAppend) {
      delta.retain(suggestion.oldStart);
      delta.delete(suggestion.oldEnd - suggestion.oldStart);
      if (suggestion.newStart > suggestion.oldEnd) {
        delta.retain(suggestion.newStart - suggestion.oldEnd);
      }
    } else {
      delta.retain(suggestion.newStart);
    }
    delta.delete(suggestion.newEnd - suggestion.newStart);
    _insertAccepted(delta, newText, suggestion.newFormatting);
    _compose(delta);
  }

  /// Accepts every pending suggestion in one isolated undo step: all
  /// struck-through originals are removed and all proposals stay, without
  /// any suggestion marker. Does nothing when there are no suggestions.
  void acceptAll() {
    if (_suggestions.isEmpty) return;
    final text = _document.quill.document.toPlainText();
    final delta = Delta();
    var position = 0;
    // Suggestions are scanned in document order and their marked spans
    // never overlap, so a single walk accepts them all.
    for (final suggestion in _suggestions) {
      delta.retain(suggestion.oldStart - position);
      if (!suggestion.isAppend) {
        delta.delete(suggestion.oldEnd - suggestion.oldStart);
        if (suggestion.newStart > suggestion.oldEnd) {
          delta.retain(suggestion.newStart - suggestion.oldEnd);
        }
      }
      final newText = text.substring(suggestion.newStart, suggestion.newEnd);
      delta.delete(suggestion.newEnd - suggestion.newStart);
      _insertAccepted(delta, newText, suggestion.newFormatting);
      position = suggestion.newEnd;
    }
    if (position < text.length) delta.retain(text.length - position);
    _compose(delta);
  }

  /// Denies the suggestion with [id]: the proposed text is removed and the
  /// original text stays, without the strikethrough. Does nothing when no
  /// suggestion has that identifier.
  void reject(String id) {
    final suggestion = _byId(id);
    if (suggestion == null) return;
    final text = _document.quill.document.toPlainText();
    final oldText = text.substring(suggestion.oldStart, suggestion.oldEnd);

    final delta = Delta();
    if (!suggestion.isAppend) {
      delta.retain(suggestion.oldStart);
      delta.delete(suggestion.oldEnd - suggestion.oldStart);
      // Restore the original with its formatting, unmarked.
      _insertMarked(delta, oldText, suggestion.oldFormatting);
      if (suggestion.newStart > suggestion.oldEnd) {
        delta.retain(suggestion.newStart - suggestion.oldEnd);
      }
    } else {
      delta.retain(suggestion.newStart);
    }
    delta.delete(suggestion.newEnd - suggestion.newStart);
    _compose(delta);
  }

  @override
  void dispose() {
    _document.quill.removeListener(_handleEditorChanged);
    _document.removeListener(_handleDocumentChanged);
    super.dispose();
  }

  void _handleEditorChanged() {
    final text = _document.quill.document.toPlainText();
    if (text == _lastText) return;
    _lastText = text;
    _rescan(notify: true);
  }

  void _handleDocumentChanged() {
    final path = _document.filePath;
    if (path == _lastPath) return;
    _lastPath = path;
    // A new document has no suggestion markers; drop stale state.
    _lastText = _document.quill.document.toPlainText();
    _rescan(notify: true);
  }

  AiEditSuggestion? _byId(String id) {
    for (final suggestion in _suggestions) {
      if (suggestion.id == id) return suggestion;
    }
    return null;
  }

  /// Composes [delta] as one isolated undo step and rescans.
  void _compose(Delta delta) {
    // Isolate the change in its own undo entry: quill merges changes that
    // arrive within a short interval of each other.
    final quill = _document.quill;
    final history = quill.document.history;
    history.lastRecorded = 0;
    // The change is programmatic, not user input: keep the editor from
    // grabbing focus and scrolling the caret (which usually sits at the
    // top of the document) into view, so the reading position is preserved
    // while suggestions are proposed, accepted or denied.
    quill.ignoreFocusOnTextChange = true;
    try {
      quill.compose(delta, quill.selection, ChangeSource.remote);
    } finally {
      quill.ignoreFocusOnTextChange = false;
    }
    history.lastRecorded = 0;
    _rescan(notify: true);
  }

  /// Rebuilds the suggestion list from the document's marker attributes.
  void _rescan({bool notify = false}) {
    final scanned = _scan(_document.quill.document.toDelta().toList());
    final changed = !const ListEquality<AiEditSuggestion>().equals(
        scanned, _suggestions);
    _suggestions = scanned;
    if (notify && changed) notifyListeners();
  }

  _Marker _markerOf(Operation op) {
    final attributes = op.attributes;
    if (attributes == null) return _Marker.none;
    if (attributes[kAiDeleteKey] != null) return _Marker.delete;
    if (attributes[kAiInsertKey] != null) return _Marker.insert;
    return _Marker.none;
  }

  /// The proposal id of a marked operation, or null when unmarked.
  Object? _proposalIdOf(Operation op) {
    final attributes = op.attributes;
    if (attributes == null) return null;
    if (attributes[kAiDeleteKey] != null || attributes[kAiInsertKey] != null) {
      return attributes[kAiIdKey];
    }
    return null;
  }

  /// Whether [op] is a plain, unstyled newline (the separator Quill puts
  /// between the pieces of a multi-line insert).
  bool _isSeparatorNewline(Operation op) {
    final data = op.data;
    return data == '\n' &&
        (op.length ?? 0) == 1 &&
        (op.attributes == null || op.attributes!.isEmpty);
  }

  /// Groups marked operations into suggestions.
  ///
  /// A group is a maximal run of marked operations; plain newline
  /// separators between marked pieces (multi-line suggestions) are
  /// absorbed so a replacement spanning lines stays one suggestion.
  List<AiEditSuggestion> _scan(List<Operation> ops) {
    final suggestions = <AiEditSuggestion>[];
    var position = 0;
    var i = 0;
    while (i < ops.length) {
      if (_markerOf(ops[i]) == _Marker.none) {
        position += ops[i].length ?? 0;
        i++;
        continue;
      }

      // Collect one suggestion group starting at [i].
      final oldText = StringBuffer();
      final newText = StringBuffer();
      Map<String, dynamic>? oldFormatting;
      Map<String, dynamic>? newFormatting;
      int? oldStart, oldEnd, newStart, newEnd;
      final proposalId = _proposalIdOf(ops[i]);
      while (i < ops.length) {
        final op = ops[i];
        final marker = _markerOf(op);
        final length = op.length ?? 0;
        if (marker == _Marker.none || _proposalIdOf(op) != proposalId) {
          // Unmarked text — or a span from a different proposal landing
          // right next to this one — ends the group.
          break;
        }
        if (marker == _Marker.delete) {
          oldStart ??= position;
          oldEnd = position + length;
          oldText.write(op.data);
          oldFormatting ??= _formattingOf(op, kAiDeleteKey);
          position += length;
          i++;
        } else if (marker == _Marker.insert) {
          newStart ??= position;
          newEnd = position + length;
          newText.write(op.data);
          newFormatting ??= _formattingOf(op, kAiInsertKey);
          position += length;
          i++;
        } else if (_isSeparatorNewline(op) &&
            i + 1 < ops.length &&
            _markerOf(ops[i + 1]) != _Marker.none &&
            _proposalIdOf(ops[i + 1]) == proposalId) {
          // Newline inside a (multi-line) suggestion: absorb it.
          if (newStart == null) {
            oldStart ??= position;
            oldEnd = position + 1;
            oldText.write('\n');
          } else {
            newEnd = position + 1;
            newText.write('\n');
          }
          position += 1;
          i++;
        } else {
          break;
        }
      }

      final resolvedOldStart = oldStart ?? newStart!;
      final resolvedOldEnd = oldEnd ?? resolvedOldStart;
      final resolvedNewStart = newStart ?? position;
      final resolvedNewEnd = newEnd ?? resolvedNewStart;
      final old = oldText.toString();
      final replacement = newText.toString();
      suggestions.add(AiEditSuggestion(
        id: 'ai-edit-${suggestions.length}-'
            '${_fnv1a(old)}-${_fnv1a(replacement)}',
        oldStart: resolvedOldStart,
        oldEnd: resolvedOldEnd,
        newStart: resolvedNewStart,
        newEnd: resolvedNewEnd,
        oldFormatting: oldFormatting,
        newFormatting: newFormatting,
      ));
    }
    return suggestions;
  }

  /// The inline formatting of a marked operation, without the marker and
  /// proposal-id attributes (those must not outlive the suggestion).
  static Map<String, dynamic>? _formattingOf(Operation op, String markerKey) {
    final attributes = op.attributes;
    if (attributes == null) return null;
    final formatting = Map<String, dynamic>.of(attributes)
      ..remove(markerKey)
      ..remove(kAiIdKey);
    return formatting.isEmpty ? null : formatting;
  }

  /// Inserts accepted suggestion text into [delta].
  ///
  /// In Markdown documents, GitHub-flavored Markdown tables inside the
  /// accepted text are converted to real table block embeds, so an agent
  /// that proposes a table has it rendered as a table once accepted.
  void _insertAccepted(
      Delta delta, String text, Map<String, dynamic>? formatting) {
    if (text.isEmpty) return;
    if (_document.format != DocumentFormat.markdown) {
      _insertMarked(delta, text, formatting);
      return;
    }
    // Track the last inserted character so a table always starts (and ends)
    // on its own line; a block embed sharing a line with text would not
    // render as a block.
    var lastChar = '';
    for (final segment in splitGfmTables(text)) {
      switch (segment) {
        case TextSegment(text: final segText):
          _insertMarked(delta, segText, formatting);
          if (segText.isNotEmpty) lastChar = segText[segText.length - 1];
        case TableSegment(table: final segTable):
          if (lastChar.isNotEmpty && lastChar != '\n') {
            delta.insert('\n',
                formatting == null || formatting.isEmpty
                    ? null
                    : Map<String, dynamic>.of(formatting));
          }
          delta.insert(BlockEmbed.custom(TableEmbed(segTable)).toJson());
          delta.insert('\n');
          lastChar = '\n';
      }
    }
  }

  /// Inserts [text] as one operation, carrying [attributes] (when non-null)
  /// over every character, newlines included.
  ///
  /// Quill keeps inline attributes on the newlines inside a multi-line
  /// insert, so the whole replacement — including paragraph breaks — stays
  /// inside the marked range and can be accepted or denied as a unit.
  static void _insertMarked(
      Delta delta, String text, Map<String, dynamic>? attributes) {
    if (text.isEmpty) return;
    if (attributes == null || attributes.isEmpty) {
      delta.insert(text);
    } else {
      delta.insert(text, Map<String, dynamic>.of(attributes));
    }
  }

  static String _preview(String text) {
    final oneLine = text.replaceAll('\n', '\\n');
    return oneLine.length <= 80 ? oneLine : '${oneLine.substring(0, 77)}...';
  }

  /// 32-bit FNV-1a hash of [text] as 8 hex digits; stable across runs, so
  /// suggestion ids stay comparable (e.g. in tests) between sessions.
  static String _fnv1a(String text) {
    var hash = 0x811c9dc5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}