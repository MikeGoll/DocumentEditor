import 'dart:io';

import 'package:document_editor/src/comments/comment_controller.dart';
import 'package:document_editor/src/comments/comment_store.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/llm/llm_client.dart';
import 'package:document_editor/src/tools/comment_tools.dart';
import 'package:document_editor/src/tools/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

LlmToolCall call(String name, Map<String, dynamic> arguments) =>
    LlmToolCall(id: 'id-$name', name: name, arguments: arguments);

void main() {
  late Directory tempDir;
  late DocumentState document;
  late CommentController comments;
  late ToolRegistry registry;

  setUp(() async {
    tempDir =
        await Directory.systemTemp.createTemp('comment_tools_test');
    document = DocumentState();
    comments = CommentController(
      document: document,
      store: CommentStore(),
      fallbackDirectory: tempDir.path,
    );
    registry = ToolRegistry([ResolveCommentTool(comments)]);
    final file = File('${tempDir.path}/doc.txt')..writeAsStringSync('Body\n');
    await document.openFile(file.path);
    await comments.addComment(start: 0, end: 4, text: 'Rewrite this.');
  });

  tearDown(() async {
    comments.dispose();
    document.dispose();
    await tempDir.delete(recursive: true);
  });

  test('resolves and deletes the comment', () async {
    final id = comments.comments.single.id;

    final execution =
        await registry.execute(call('resolve_comment', {'comment_id': id}));

    expect(execution.result.isError, isFalse);
    expect(execution.result.content, contains('Resolved and removed'));
    expect(execution.summary, 'Resolved comment "$id"');
    expect(comments.hasComments, isFalse);
    // The deletion is persisted: a fresh controller loads no comments.
    final reloaded =
        CommentController(document: document, fallbackDirectory: tempDir.path);
    addTearDown(reloaded.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(reloaded.hasComments, isFalse);
  });

  test('reports unknown ids and lists the open comments', () async {
    final id = comments.comments.single.id;

    final execution =
        await registry.execute(call('resolve_comment', {'comment_id': 'x'}));

    expect(execution.result.isError, isTrue);
    expect(execution.result.content, contains('No comment with id "x"'));
    expect(execution.result.content, contains('#$id'));
    // The open comments are listed with the text each one covers, so the
    // agent can pick the right id without reading the document again.
    expect(execution.result.content, contains('#$id on "Body"'));
    expect(execution.summary, 'Comment not found');
    expect(comments.comments, hasLength(1));
  });

  test('names the text the resolved comment was anchored to', () async {
    final id = comments.comments.single.id;

    final execution =
        await registry.execute(call('resolve_comment', {'comment_id': id}));

    expect(execution.result.isError, isFalse);
    expect(execution.result.content, contains('comment "$id" on "Body"'));
    expect(execution.result.content, contains('"Rewrite this."'));
  });

  test('rejects missing arguments', () async {
    final execution = await registry.execute(call('resolve_comment', const {}));

    expect(execution.result.isError, isTrue);
    expect(execution.result.content, contains('Invalid arguments'));
  });
}