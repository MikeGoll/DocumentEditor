import '../comments/comment_anchor.dart';
import '../comments/comment_controller.dart';
import '../comments/document_comment.dart';
import '../llm/llm_client.dart';
import 'tool_registry.dart';

/// Lets the agent resolve a comment on the open document.
///
/// Resolving *deletes* the comment (and its annotation in the document):
/// the design deliberately has no "resolved" status, so an ambiguous
/// half-resolved comment can never linger.
class ResolveCommentTool extends AgentTool {
  ResolveCommentTool(this._comments, {this.maxAnchorChars = 80});

  final CommentController _comments;

  /// Characters of the anchored text quoted back to the agent, so it can tell
  /// which comment it just resolved when several look alike.
  final int maxAnchorChars;

  @override
  LlmTool get definition => const LlmTool(
        name: 'resolve_comment',
        description:
            'Resolves a comment on the document. The comment is deleted '
            'along with its annotation, so only call this once the comment '
            'has actually been addressed (or the user explicitly asks you '
            'to resolve it). Pass the comment id shown in brackets in the '
            '"Comments on the document" section of your instructions, e.g. '
            '"comment-123-4"; that section also quotes the text every comment '
            'is anchored to, so you can tell the comments apart.',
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
      return ToolOutcome.error(
        'No comment with id "$id". ${_openComments()}'
        'Read the document comments again and retry with the exact id.',
        summary: 'Comment not found',
      );
    }
    final anchored = _anchorQuote(comment);
    await _comments.deleteComment(id);
    return ToolOutcome(
      content: 'Resolved and removed comment "$id"'
          '${anchored == null ? '' : ' on $anchored'}'
          ': "${comment.text}". The annotation is gone from the user\'s '
          'document.',
      summary: 'Resolved comment "$id"',
    );
  }

  /// The open comments with the text each one covers, so a wrong id can be
  /// corrected without another trip to the document.
  String _openComments() {
    final open = _comments.comments;
    if (open.isEmpty) return 'There are no open comments. ';
    final listed = open.map((comment) {
      final anchored = _anchorQuote(comment);
      return anchored == null
          ? '#${comment.id}'
          : '#${comment.id} on $anchored';
    }).join(', ');
    return 'Open comments: $listed. ';
  }

  /// The text [comment] is anchored to, quoted and shortened, or null when it
  /// covers no text.
  String? _anchorQuote(DocumentComment comment) {
    final covered = CommentAnchor.resolve(
      comment,
      _comments.documentText,
      coveredChars: maxAnchorChars,
      contextChars: 0,
    ).coveredText;
    if (covered == null) return null;
    return '"$covered"';
  }
}
