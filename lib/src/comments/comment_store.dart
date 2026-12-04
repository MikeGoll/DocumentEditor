import 'dart:convert';

import 'dart:io';

import 'document_comment.dart';

/// Persists a document's comments in a JSON sidecar next to the document.
///
/// `notes.txt` gets `notes.txt.comments.json` in the same folder, so comments
/// travel with the document and no extra database is required. Reading never
/// throws: a missing or corrupt sidecar simply means "no comments yet".
///
/// Writes are serialized through an internal queue and go through a unique
/// temporary file, so overlapping saves (e.g. a comment added while an
/// earlier save is still in flight) cannot collide on the temp name or
/// interleave with a rename.
class CommentStore {
  /// Suffix appended to a document path to build its sidecar path.
  static const String suffix = '.comments.json';

  /// Pending write chain; each [save] appends behind it.
  Future<void> _writeQueue = Future<void>.value();

  /// Sidecar path used for [documentPath].
  String fileFor(String documentPath) => '$documentPath$suffix';

  /// Whether the sidecar for [documentPath] exists.
  Future<bool> exists(String documentPath) =>
      File(fileFor(documentPath)).exists();

  /// Loads the comments stored for [documentPath], oldest first.
  ///
  /// Returns an empty list when the sidecar is missing or unreadable, and
  /// skips individual entries that are not valid comments so one bad record
  /// cannot hide the rest.
  Future<List<DocumentComment>> load(String documentPath) =>
      loadFile(File(fileFor(documentPath)));

  /// Loads comments from [file]. See [load] for error semantics.
  Future<List<DocumentComment>> loadFile(File file) async {
    if (!await file.exists()) return const [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return const [];
      final raw = decoded['comments'];
      if (raw is! List) return const [];
      final comments = <DocumentComment>[];
      for (final entry in raw) {
        if (entry is! Map<String, dynamic>) continue;
        try {
          comments.add(DocumentComment.fromJson(entry));
        } on FormatException {
          continue;
        }
      }
      comments.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      return comments;
    } on FormatException {
      return const [];
    } on FileSystemException {
      return const [];
    }
  }

  /// Writes [comments] as the complete comment set for [documentPath].
  Future<void> save(String documentPath, List<DocumentComment> comments) =>
      saveFile(File(fileFor(documentPath)), comments);

  /// Writes [comments] as the complete comment set to [file].
  ///
  /// The write goes through a temporary file and is then renamed, so an
  /// interrupted save cannot truncate the target. Calls are serialized:
  /// each write waits for the previous one to finish.
  Future<void> saveFile(File file, List<DocumentComment> comments) {
    final result = _writeQueue.then((_) => _write(file, comments));
    // Keep the queue alive even when a write fails.
    _writeQueue = result.catchError((_) {});
    return result;
  }

  /// Removes the sidecar for [documentPath] when it exists.
  Future<void> delete(String documentPath) async {
    final file = File(fileFor(documentPath));
    if (await file.exists()) await file.delete();
  }

  Future<void> _write(File file, List<DocumentComment> comments) async {
    final payload = <String, dynamic>{
      'version': 1,
      'document': file.path,
      'updatedAt': DateTime.now().toIso8601String(),
      'comments': comments.map((c) => c.toJson()).toList(),
    };
    await file.parent.create(recursive: true);
    // Unique per write: overlapping _write calls can only happen through
    // direct saveFile use, and a shared name would race on the rename.
    final temporary =
        File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await temporary.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload));
    await temporary.rename(file.path);
  }
}