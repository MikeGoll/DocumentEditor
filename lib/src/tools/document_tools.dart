import '../documents/document_state.dart';
import '../documents/edit_suggestions.dart';
import '../llm/llm_client.dart';
import 'tool_registry.dart';

/// Lets the agent read the live content of the open document.
///
/// Unlike the snapshot in the system prompt, this always reflects the
/// latest state, including edits the user made while the agent was
/// working.
class ReadDocumentTool extends AgentTool {
  ReadDocumentTool(this._document, {this.maxChars = 24000});

  final DocumentState _document;

  /// Characters returned per call; longer documents are paged.
  final int maxChars;

  @override
  LlmTool get definition => const LlmTool(
        name: 'read_document',
        description:
            'Returns the current plain-text content of the open document. '
            'The user may edit the document while you work, so call this '
            'again before editing if your copy may be stale. Tables are '
            'shown as Markdown-style pipe-separated rows; embedded objects '
            'cannot be edited as text, so edits must not overlap them. '
            'Long documents are returned in pages.',
        parameters: {
          'type': 'object',
          'properties': {
            'offset': {
              'type': 'integer',
              'description':
                  'Character offset to start reading from (default 0).',
            },
          },
        },
      );

  @override
  Future<ToolOutcome> execute(Map<String, dynamic> arguments) async {
    if (!_document.hasDocument) {
      return const ToolOutcome.error('No document is open.',
          summary: 'Tried to read the document, but none is open');
    }
    final offset = optionalInt(arguments, 'offset') ?? 0;
    final text = _document.agentText;
    return ToolOutcome(
      content: pageText(text, offset: offset, maxChars: maxChars),
      summary: 'Read the document',
    );
  }
}

/// Lets the agent propose edits to the open document.
///
/// Proposals appear inline in the live editor as suggestions: the replaced
/// text is kept with a strikethrough next to the proposed text, each with
/// Accept/Deny controls the user works through. See
/// [EditSuggestionController.proposeEdits] for how concurrent user edits
/// are handled.
class WriteDocumentTool extends AgentTool {
  WriteDocumentTool(this._suggestions);

  final EditSuggestionController _suggestions;

  @override
  LlmTool get definition => const LlmTool(
        name: 'write_document',
        description:
            'Proposes edits to the open document. Each edit replaces old_text, '
            'which must match exactly one place in the current document '
            '(including whitespace and line breaks), with new_text. Use an '
            'empty old_text to append new_text to the end of the document. '
            'Proposals appear inline in the user\u0027s editor as suggestions: '
            'the replaced text is shown struck through next to your '
            'replacement, with Accept and Deny buttons. The user decides '
            'which suggestions to keep; nothing is saved to disk. All '
            'proposals in one call are inserted together; if any edit cannot '
            'be located, none are proposed. Text is inserted as plain text '
            'and keeps the formatting of the text it replaces; inline '
            'Markdown is not interpreted, except that GitHub-flavored '
            'Markdown tables in new_text are inserted as real tables in '
            'Markdown documents.',
        parameters: {
          'type': 'object',
          'properties': {
            'edits': {
              'type': 'array',
              'description': 'The replacements to apply.',
              'items': {
                'type': 'object',
                'properties': {
                  'old_text': {
                    'type': 'string',
                    'description':
                        'Exact existing text to replace; include enough '
                        'context to be unique. Empty to append.',
                  },
                  'new_text': {
                    'type': 'string',
                    'description': 'Replacement text (empty to delete).',
                  },
                },
                'required': ['old_text', 'new_text'],
              },
            },
          },
          'required': ['edits'],
        },
      );

  @override
  Future<ToolOutcome> execute(Map<String, dynamic> arguments) async {
    final rawEdits = arguments['edits'];
    if (rawEdits is! List || rawEdits.isEmpty) {
      throw const ToolArgumentException('"edits" must be a non-empty array.');
    }
    final edits = <TextEdit>[];
    for (final raw in rawEdits) {
      if (raw is! Map<String, dynamic>) {
        throw const ToolArgumentException(
            'Each edit must be an object with old_text and new_text.');
      }
      edits.add(TextEdit(
        oldText: requireString(raw, 'old_text'),
        newText: requireString(raw, 'new_text'),
      ));
    }

    try {
      final proposed = _suggestions.proposeEdits(edits);
      if (proposed == 0) {
        return const ToolOutcome(
          content: 'No changes: the new text matches the existing text.',
          summary: 'Proposed edits made no changes',
        );
      }
      return ToolOutcome(
        content: 'Proposed $proposed edit${proposed == 1 ? '' : 's'}. They '
            'appear inline in the user\u0027s editor as suggestions with '
            'Accept and Deny buttons; the user decides which to keep.',
        summary: proposed == 1
            ? 'Proposed an edit'
            : 'Proposed edits ($proposed)',
      );
    } on DocumentEditException catch (error) {
      return ToolOutcome.error(
        '${error.message} No edits were proposed. Call read_document to get '
        'the current content, then retry.',
        summary: 'Document edit failed',
      );
    }
  }
}
