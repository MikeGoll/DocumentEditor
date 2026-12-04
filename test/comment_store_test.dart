import 'dart:convert';
import 'dart:io';

import 'package:document_editor/src/comments/comment_store.dart';
import 'package:document_editor/src/comments/document_comment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  final store = CommentStore();

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('comment_store');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  String docPath(String name) => '${tempDir.path}/$name';

  test('sidecar lives next to the document', () {
    expect(store.fileFor('/tmp/notes.txt'), '/tmp/notes.txt.comments.json');
  });

  test('returns no comments when the sidecar is missing', () async {
    expect(await store.load(docPath('missing.txt')), isEmpty);
  });

  test('round-trips comments through the sidecar', () async {
    final path = docPath('doc.txt');
    final base = DateTime(2024, 5, 1, 12);
    final comments = [
      DocumentComment.create(
          start: 0, end: 5, text: 'first', createdAt: base),
      DocumentComment.create(
          start: 6, end: 11, text: 'second', createdAt: base.add(const Duration(minutes: 1))),
    ];

    await store.save(path, comments);
    final loaded = await store.load(path);

    expect(loaded.map((c) => c.text), ['first', 'second']);
    expect(loaded.first.start, 0);
    expect(loaded.first.end, 5);
    expect(loaded.first.author, DocumentComment.localAuthor);
    expect(loaded.first.createdAt, base);
  });

  test('skips unreadable entries without losing the rest', () async {
    final path = docPath('mixed.txt');
    File(store.fileFor(path)).writeAsStringSync(jsonEncode({
      'version': 1,
      'comments': [
        {'id': 'good', 'start': 0, 'end': 1, 'text': 'ok', 'author': 'You',
         'createdAt': DateTime(2024).toIso8601String()},
        {'id': 'broken'}, // missing required fields
        'not even a map',
      ],
    }));

    final loaded = await store.load(path);
    expect(loaded, hasLength(1));
    expect(loaded.single.id, 'good');
  });

  test('a corrupt sidecar is treated as no comments', () async {
    final path = docPath('corrupt.txt');
    File(store.fileFor(path)).writeAsStringSync('{ not json');
    expect(await store.load(path), isEmpty);
  });

  test('overlapping saves are serialized and leave no temp files', () async {
    final path = docPath('race.txt');
    final comments = [
      DocumentComment.create(start: 0, end: 1, text: 'a'),
    ];

    // Fire three saves at once; a shared temp name would race on the
    // rename and throw for some of them.
    await Future.wait([
      store.save(path, comments),
      store.save(path, comments),
      store.save(path, comments),
    ]);

    expect(await store.load(path), hasLength(1));
    final leftovers = Directory(tempDir.path)
        .listSync()
        .where((e) => e.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('delete removes the sidecar', () async {
    final path = docPath('temp.txt');
    await store.save(path, [
      DocumentComment.create(start: 0, end: 1, text: 'x'),
    ]);
    expect(File(store.fileFor(path)).existsSync(), isTrue);

    await store.delete(path);
    expect(File(store.fileFor(path)).existsSync(), isFalse);
  });
}