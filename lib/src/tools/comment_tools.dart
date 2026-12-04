import '../comments/comment_controller.dart';
import '../llm/llm_client.dart';
import 'tool_registry.dart';

/// Lets the agent resolve a comment on the open document.
///
/// Resolving *deletes* the comment (and its annotation in the document):
/// the design deliberately has no "resolved" status, so an ambiguous
/// half-resolved comment can never linger.
class ResolveCommentTool extends AgentTool {
  ResolveCommentTool(this._comments);

  final CommentController _comments;

  @override
  LlmTool get definition => const LlmTool(
        name: 'resolve_comment',
        description:
            'Resolves a comment on the document. The comment is deleted '
            'along with its annotation, so only call this once the comment '
            'has actually been addressed (or the user explicitly asks you '
            'to resolve it). Pass the comment id shown in brackets in the '
            '"Comments on the document" section of your instructions, e.g. '
            '"comment-123-4".',
        parameters: {
          'type': 'object',
          'properties': {
            'comment_id': {
              'type': 'string',
              'description':
                  'Id of the comment to resolve, as listed in the '
                  '"Comments on the document" section.',
            },
          },
          'required': ['comment_id'],
        },
      );

  @override
  Future<ToolOutcome> execute(Map<String, dynamic> arguments) async {
    final id = requireString(arguments, 'comment_id');
    final comment = _comments.commentById(id);
    if (comment == null) {
      final open = _comments.comments;
      final available = open.isEmpty
          ? 'There are no open comments.'
          : 'Open comments: ${open.map((c) => '#${c.id}').join(', ')}.';
      return ToolOutcome.error(
        'No comment with id "$id". $available Read the document comments '
        'again and retry with the exact id.',
        summary: 'Comment not found',
      );
    }
    await _comments.deleteComment(id);
    return ToolOutcome(
      content: 'Resolved and removed comment "$id": "${comment.text}". The '
          "annotation is gone from the user's document.",
      summary: 'Resolved comment "$id"',
    );
  }
}