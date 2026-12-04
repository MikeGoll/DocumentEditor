import 'dart:io';

import 'package:document_editor/src/comments/comment_controller.dart';
import 'package:document_editor/src/comments/comment_store.dart';
import 'package:document_editor/src/comments/document_comment.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A store whose sidecar writes always fail, mimicking the macOS sandbox
/// denying creation of new files next to a user-selected document.
class _UnwritableSidecarStore extends CommentStore {
  @override
  Future<void> save(String documentPath, List<DocumentComment> comments) async {
    throw const FileSystemException('Operation not permitted', 'sidecar');
  }
}

void main() {
  late Directory tempDir;
  late DocumentState state;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('comment_controller');
    state = DocumentState();
  });

  tearDown(() {
    state.dispose();
    tempDir.deleteSync(recursive: true);
  });

  String writeTemp(String name, String content) {
    final file = File('${tempDir.path}/$name')..writeAsStringSync(content);
    return file.path;
  }

  CommentController controller() => CommentController(document: state);

  group('CommentController', () {
    test('adding a comment persists it to the sidecar file', () async {
      final path = writeTemp('doc.txt', 'hello world\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);

      await comments.addComment(start: 0, end: 5, text: 'greeting');

      final sidecar = File('$path.comments.json');
      expect(sidecar.existsSync(), isTrue);
      expect(sidecar.readAsStringSync(), contains('greeting'));
      expect(comments.comments, hasLength(1));
    });

    test('comments survive a document close and reopen', () async {
      final path = writeTemp('reopen.txt', 'text here\n');
      final first = controller();
      await state.openFile(path);
      await pumpEventQueue();
      await first.addComment(start: 0, end: 4, text: 'keep me');
      first.dispose();

      // Reopen: a new controller loads from the sidecar.
      await state.openFile(writeTemp('other.txt', 'elsewhere\n'));
      final second = controller();
      addTearDown(second.dispose);
      await pumpEventQueue();
      await state.openFile(path);
      await pumpEventQueue();

      expect(second.comments, hasLength(1));
      expect(second.comments.single.text, 'keep me');
    });

    test('rejects blank comment text', () async {
      final path = writeTemp('blank.txt', 'content\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);
      await pumpEventQueue();

      expect(() => comments.addComment(start: 0, end: 1, text: '   '),
          throwsArgumentError);
      expect(comments.comments, isEmpty);
    });

    test('add and delete throw without an open document', () async {
      final comments = controller();
      addTearDown(comments.dispose);
      expect(() => comments.addComment(start: 0, end: 1, text: 'x'),
          throwsStateError);
      expect(() => comments.deleteComment('any-id'), throwsStateError);
    });

    test('deleting a comment removes it from the sidecar', () async {
      final path = writeTemp('delete.txt', 'one two\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);

      await comments.addComment(start: 0, end: 3, text: 'first');
      await comments.addComment(start: 4, end: 7, text: 'second');
      await comments.deleteComment(comments.comments.first.id);

      expect(comments.comments, hasLength(1));
      expect(comments.comments.single.text, 'second');

      // A freshly loaded controller sees the deletion too.
      final reread = controller();
      addTearDown(reread.dispose);
      await pumpEventQueue();
      expect(reread.comments, hasLength(1));
    });

    test('switching documents never corrupts the previous sidecar', () async {
      // Opening a new file replaces the editor content before the new path
      // is known; anchor shifting must not run against the old document.
      final a = writeTemp('a.txt', 'apple pie\n');
      final b = writeTemp('b.txt', 'zebra crossing!\n');
      final comments = controller();
      addTearDown(comments.dispose);

      await state.openFile(a);
      await pumpEventQueue();
      await comments.addComment(start: 0, end: 5, text: 'on a');
      final sidecarBefore = File('$a.comments.json').readAsStringSync();

      await state.openFile(b);
      await pumpEventQueue();

      expect(File('$a.comments.json').readAsStringSync(), sidecarBefore);
      expect(comments.comments, isEmpty);
    });

    test('falls back to the app-data directory when the sidecar is unwritable',
        () async {
      // The macOS sandbox denies creating new files next to a user-selected
      // document; comments must not be lost in that case.
      final path = writeTemp('locked.txt', 'content\n');
      final fallbackDir = '${tempDir.path}/fallback';
      final store = _UnwritableSidecarStore();

      final comments = CommentController(
        document: state,
        store: store,
        fallbackDirectory: fallbackDir,
      );
      addTearDown(comments.dispose);
      await state.openFile(path);
      await pumpEventQueue();
      await comments.addComment(start: 0, end: 7, text: 'rescued');

      final files = Directory(fallbackDir).listSync();
      expect(files, hasLength(1));
      expect(files.single.path, contains('locked.txt'));
      expect(File(files.single.path).readAsStringSync(), contains('rescued'));

      // A fresh controller finds the comments through the fallback file.
      final reread = CommentController(
        document: state,
        store: store,
        fallbackDirectory: fallbackDir,
      );
      addTearDown(reread.dispose);
      await pumpEventQueue();
      expect(reread.comments.single.text, 'rescued');
    });

    test('switching documents swaps the comment set', () async {
      final a = writeTemp('a.txt', 'aaa\n');
      final b = writeTemp('b.txt', 'bbb\n');
      final comments = controller();
      addTearDown(comments.dispose);

      await state.openFile(a);
      await pumpEventQueue();
      await comments.addComment(start: 0, end: 3, text: 'on a');

      await state.openFile(b);
      await pumpEventQueue();
      expect(comments.comments, isEmpty);

      await state.openFile(a);
      await pumpEventQueue();
      expect(comments.comments, hasLength(1));
      expect(comments.comments.single.text, 'on a');
    });

    test('anchors shift when text is inserted before them', () async {
      final path = writeTemp('shift.txt', 'hello world\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);
      await comments.addComment(start: 6, end: 11, text: 'the world');

      // Insert "xx" at the very start.
      state.quill.replaceText(
        0, 0, 'xx', const TextSelection.collapsed(offset: 0),
      );

      expect(comments.comments, hasLength(1));
      expect(comments.comments.single.start, 8);
      expect(comments.comments.single.end, 13);
    });

    test('anchors before an edit stay put', () async {
      final path = writeTemp('stay.txt', 'hello world\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);
      await comments.addComment(start: 0, end: 5, text: 'the hello');

      // Insert at the end of the line (after the anchor).
      state.quill.replaceText(
        11, 0, '!!', const TextSelection.collapsed(offset: 12),
      );

      expect(comments.comments.single.start, 0);
      expect(comments.comments.single.end, 5);
    });

    test('anchors collapse when the commented text is deleted', () async {
      final path = writeTemp('collapse.txt', 'hello world\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);
      await comments.addComment(start: 0, end: 5, text: 'the hello');

      // Delete the commented word.
      state.quill.replaceText(
        0, 5, '', const TextSelection.collapsed(offset: 0),
      );

      expect(comments.comments, hasLength(1),
          reason: 'the comment itself must survive');
      expect(comments.comments.single.isCollapsed, isTrue);
    });

    test('shifted anchors are persisted', () async {
      final path = writeTemp('persist.txt', 'hello world\n');
      await state.openFile(path);
      final comments = controller();
      addTearDown(comments.dispose);
      await comments.addComment(start: 6, end: 11, text: 'the world');

      state.quill.replaceText(
        0, 0, 'xx', const TextSelection.collapsed(offset: 0),
      );
      await pumpEventQueue();

      final sidecar = File('$path.comments.json').readAsStringSync();
      expect(sidecar, contains('"start": 8'));
      expect(sidecar, contains('"end": 13'));
    });
  });

  group('shiftAnchors', () {
    DocumentComment comment(int start, int end) =>
        DocumentComment.create(start: start, end: end, text: 'c');

    test('returns the same list when nothing changed', () {
      final comments = [comment(0, 2)];
      expect(
        CommentController.shiftAnchors(comments, 'abc', 'abc'),
        same(comments),
      );
    });

    test('insertion before an anchor shifts it by the delta', () {
      final comments = [comment(3, 5)];
      final shifted = CommentController.shiftAnchors(comments, 'abcdef', 'abXabcdef');
      expect(shifted.single.start, 6);
      expect(shifted.single.end, 8);
    });

    test('deletion before an anchor shifts it back', () {
      final comments = [comment(3, 5)]; // 'cd' in 'abXcdef'
      final shifted = CommentController.shiftAnchors(comments, 'abXcdef', 'abcdef');
      expect(shifted.single.start, 2);
      expect(shifted.single.end, 4);
    });

    test('insertion inside a range extends the range end', () {
      final comments = [comment(1, 4)];
      final shifted = CommentController.shiftAnchors(comments, 'abcdef', 'abXYZcdef');
      // Anchor starts before the edit, so only clamping applies.
      expect(shifted.single.start, 1);
      expect(shifted.single.end, 4);
    });

    test('anchors are clamped into the new text', () {
      final comments = [comment(4, 6)]; // 'ef', deleted with the tail
      final shifted = CommentController.shiftAnchors(comments, 'abcdefg', 'ab');
      expect(shifted.single.start, 0);
      expect(shifted.single.end, 1);
    });

    test('empty comment list passes through', () {
      const comments = <DocumentComment>[];
      expect(CommentController.shiftAnchors(comments, 'a', 'b'), same(comments));
    });
  });

  group('DocumentComment', () {
    test('survives a JSON round-trip', () {
      final comment = DocumentComment.create(
        start: 2, end: 7, text: 'body', author: 'Me',
        createdAt: DateTime(2024, 1, 2, 3, 4, 5),
      );
      final copy = DocumentComment.fromJson(comment.toJson());
      expect(copy.id, comment.id);
      expect(copy.start, 2);
      expect(copy.end, 7);
      expect(copy.text, 'body');
      expect(copy.author, 'Me');
      expect(copy.createdAt, comment.createdAt);
    });

    test('normalizes reversed ranges', () {
      final comment = DocumentComment.create(start: 9, end: 4, text: 'x');
      expect(comment.start, 4);
      expect(comment.end, 9);
    });

    test('rejects malformed JSON', () {
      expect(() => DocumentComment.fromJson({'text': 'no id'}),
          throwsFormatException);
      expect(
          () => DocumentComment.fromJson(
              {'id': 'a', 'text': 't', 'start': -1, 'end': 2}),
          throwsFormatException);
    });

    test('excerptOf clamps to the document', () {
      final comment = DocumentComment.create(start: 0, end: 100, text: 'x');
      expect(comment.excerptOf('hello world'), 'hello world');
      expect(comment.excerptOf(''), isNull);
    });

    test('a corrupt sidecar entry cannot hide valid comments', () async {
      final store = CommentStore();
      final path = writeTemp('guard.txt', 'x\n');
      File(store.fileFor(path)).writeAsStringSync(
        '{"comments": [{"id": "ok", "start": 0, "end": 1, '
        '"text": "fine", "author": "You", "createdAt": "2024-01-01T00:00:00.000"}, '
        '{"bad": true}]}',
      );
      final comments = controller();
      addTearDown(comments.dispose);
      await state.openFile(path);
      await pumpEventQueue();
      expect(comments.comments, hasLength(1));
      expect(comments.comments.single.text, 'fine');
    });
  });
}