import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../documents/document_state.dart';
import 'comment_anchor.dart';
import 'comment_store.dart';
import 'document_comment.dart';

/// Manages the comments of the currently open document.
///
/// Owns loading and saving through a [CommentStore] (a JSON sidecar next to
/// the document) and keeps comment anchors in sync with document edits on a
/// best-effort basis: when text before an anchor changes, the anchor is
/// shifted by the length difference; when text inside an anchored range is
/// removed, the range collapses to the edit point instead of being lost.
///
/// Attach one controller to a [DocumentState]; it follows document switches
/// automatically (comments of the new file are loaded, the previous in-memory
/// set is replaced).
///
/// If the folder next to the document is not writable — the macOS sandbox
/// denies creating new files next to a user-selected document — comments
/// fall back to an app-data directory (`~/Documents/DocumentEditor/comments`
/// by default) so nothing is silently lost.
class CommentController extends ChangeNotifier {
  CommentController({
    required DocumentState document,
    CommentStore? store,
    String? fallbackDirectory,
  })  : _document = document,
        _store = store ?? CommentStore(),
        _fallbackDirectory = fallbackDirectory ?? _defaultFallbackDirectory() {
    _lastText = document.quill.document.toPlainText();
    document.addListener(_handleDocumentChanged);
    document.quill.addListener(_handleEditorChanged);
    if (document.hasDocument) {
      _loadedPath = document.filePath;
      unawaited(_load());
    }
  }

  final DocumentState _document;
  final CommentStore _store;
  final String _fallbackDirectory;

  List<DocumentComment> _comments = const [];
  String _lastText = '';
  String? _loadedPath;

  /// Bumped on every local change (add/delete/shift) so an in-flight load
  /// started before the change cannot overwrite it when it resolves.
  int _revision = 0;

  /// The comments of the current document, oldest first.
  List<DocumentComment> get comments => List.unmodifiable(_comments);

  /// Whether the current document has at least one comment.
  bool get hasComments => _comments.isNotEmpty;

  /// The current text of the document these comments are anchored to.
  ///
  /// Comments store character offsets into this text; resolving them against
  /// it (see [CommentAnchor.resolve]) yields the text a comment covers.
  String get documentText => _document.quill.document.toPlainText();

  /// The comment with [id], or null when no comment has that identifier.
  DocumentComment? commentById(String id) {
    for (final comment in _comments) {
      if (comment.id == id) return comment;
    }
    return null;
  }

  /// Adds a comment anchored to the range `[start, end)` and persists it.
  ///
  /// Throws [StateError] when no document is open and [ArgumentError] when
  /// [text] is blank.
  Future<void> addComment({
    required int start,
    required int end,
    required String text,
  }) async {
    final path = _requirePath();
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(text, 'text', 'a comment needs some text');
    }
    _comments = [
      ..._comments,
      DocumentComment.create(start: start, end: end, text: trimmed),
    ];
    _revision++;
    notifyListeners();
    await _persist(path);
  }

  /// Removes the comment with [id] and persists the change.
  ///
  /// Throws [StateError] when no document is open.
  Future<void> deleteComment(String id) async {
    final path = _requirePath();
    _comments = _comments.where((c) => c.id != id).toList();
    _revision++;
    notifyListeners();
    await _persist(path);
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _document.removeListener(_handleDocumentChanged);
    _document.quill.removeListener(_handleEditorChanged);
    super.dispose();
  }

  String _requirePath() {
    final path = _document.filePath;
    if (path == null) throw StateError('No document is open.');
    return path;
  }

  void _handleDocumentChanged() {
    final path = _document.filePath;
    if (path == _loadedPath) return;
    _loadedPath = path;
    unawaited(_load());
  }

  Future<void> _load() async {
    final path = _loadedPath;
    final revision = _revision;
    final comments = path == null ? const <DocumentComment>[] : await _loadComments(path);
    // Ignore the result if the controller was disposed or the document
    // changed or a comment was added, edited or deleted while the read
    // was in flight.
    if (_disposed || path != _loadedPath || revision != _revision) return;
    _comments = comments;
    notifyListeners();
  }

  Future<List<DocumentComment>> _loadComments(String documentPath) async {
    if (await _store.exists(documentPath)) {
      return _store.load(documentPath);
    }
    // No sidecar next to the document: an earlier save may have fallen back
    // to the app-data directory.
    final fallback = _fallbackFileFor(documentPath);
    if (await fallback.exists()) {
      return _store.loadFile(fallback);
    }
    return const [];
  }

  void _handleEditorChanged() {
    final text = _document.quill.document.toPlainText();
    if (text == _lastText) return;
    // Only shift anchors while the editor still shows the loaded document.
    // During openFile the new content arrives before the file path is
    // updated; shifting then would corrupt the previous document's anchors.
    final editingLoadedDocument =
        _loadedPath != null && _loadedPath == _document.filePath;
    if (_comments.isNotEmpty && editingLoadedDocument) {
      final shifted = shiftAnchors(_comments, _lastText, text);
      if (!identical(shifted, _comments)) {
        _comments = shifted;
        _revision++;
        unawaited(_persist(_loadedPath!));
      }
    }
    _lastText = text;
    notifyListeners();
  }

  Future<void> _persist(String path) async {
    try {
      await _store.save(path, _comments);
      // The sidecar is the source of truth again; drop any stale fallback.
      final fallback = _fallbackFileFor(path);
      if (await fallback.exists()) {
        try {
          await fallback.delete();
        } on FileSystemException {
          // A stale fallback file is harmless; ignore.
        }
      }
    } on FileSystemException catch (e) {
      if (_disposed) return;
      // The sidecar is not writable (e.g. macOS sandbox denies creating new
      // files next to a user-selected document): keep the comments safe in
      // the app-data directory instead of losing them.
      try {
        await _store.saveFile(_fallbackFileFor(path), _comments);
      } on FileSystemException {
        _document.reportError(
          'Could not save comments for "$path" (${e.message}).',
        );
      }
    }
  }

  /// Sidecar-in-the-app-data-directory used when the document's own folder
  /// is not writable. The flat name embeds a hash of the absolute document
  /// path so documents with the same name in different folders do not
  /// collide.
  File _fallbackFileFor(String documentPath) {
    final absolute = p.absolute(documentPath);
    final name =
        '${p.basename(absolute)}_${_fnv1aHex(absolute)}${CommentStore.suffix}';
    return File(p.join(_fallbackDirectory, name));
  }

  static String _defaultFallbackDirectory() {
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    return p.join(home, 'Documents', 'DocumentEditor', 'comments');
  }

  /// 32-bit FNV-1a hash, rendered as 8 hex digits. Stable across runs
  /// (unlike [String.hashCode], which Dart randomizes per launch).
  static String _fnv1aHex(String text) {
    var hash = 0x811c9dc5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// Returns [comments] with their anchors shifted from [oldText] to
  /// [newText] on a best-effort basis.
  ///
  /// The two texts are compared by common prefix: content before the prefix
  /// is unchanged, so anchors there stay put. Anchors at or after the edit
  /// point are shifted by the length difference and clamped into the new
  /// text; an anchor swallowed by a deletion collapses to the edit point.
  /// Returns the same list instance when no anchor moved.
  static List<DocumentComment> shiftAnchors(
    List<DocumentComment> comments,
    String oldText,
    String newText,
  ) {
    if (comments.isEmpty) return comments;
    final shared = min(oldText.length, newText.length);
    var prefix = 0;
    while (prefix < shared &&
        oldText.codeUnitAt(prefix) == newText.codeUnitAt(prefix)) {
      prefix++;
    }
    if (prefix == shared && oldText.length == newText.length) {
      return comments; // Nothing changed.
    }
    final delta = newText.length - oldText.length;
    var changed = false;
    final shifted = <DocumentComment>[];
    for (final comment in comments) {
      var start = comment.start;
      var end = comment.end;
      if (start >= prefix) {
        start = (start + delta).clamp(0, newText.length);
        end = (end + delta).clamp(start, newText.length);
      } else {
        // The anchor starts before the edit; the edited content may have
        // shrunk or grown the anchored range, so only clamp it.
        end = end.clamp(start, newText.length);
      }
      if (start != comment.start || end != comment.end) {
        changed = true;
        shifted.add(comment.copyWith(start: start, end: end));
      } else {
        shifted.add(comment);
      }
    }
    return changed ? shifted : comments;
  }
}