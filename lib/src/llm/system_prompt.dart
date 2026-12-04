import '../comments/comment_anchor.dart';
import '../comments/document_comment.dart';
import '../config/agent_config.dart';
import 'llm_client.dart';

/// Builds the system prompt injected into every agent call.
///
/// The prompt layers, in order:
/// 1. the configured system prompt (custom or the built-in default),
/// 2. the agent's capabilities: either a reminder that it has no file
///    system or tool access, or (when [tools] are offered) how to use them
///    and which [supportingFiles] the user attached,
/// 3. the current document content (truncated to fit the context window),
/// 4. open comments on the document, each with the text it is anchored to and
///    the text around it, and
/// 5. the translation table, so the agent uses the user's preferred wording.
String buildAgentSystemPrompt({
  required AgentConfig config,
  String? documentName,
  String? documentContent,
  List<DocumentComment> comments = const [],
  List<LlmTool> tools = const [],
  List<String> supportingFiles = const [],
  int maxDocumentChars = 24000,
  int commentQuoteChars = 400,
  int commentContextChars = 200,
}) {
  final buffer = StringBuffer()
    ..writeln(config.effectiveSystemPrompt.trim())
    ..writeln();
  if (tools.isEmpty) {
    buffer.writeln(
      'You have no access to the file system, the internet, or any tools. '
      'The only document material you can see is provided below; treat it as '
      'the complete source of truth.',
    );
  } else {
    _writeToolGuidance(buffer, tools, supportingFiles);
  }

  final content = documentContent;
  if (content == null || content.trim().isEmpty) {
    buffer
      ..writeln()
      ..writeln('## Document')
      ..writeln(
        documentName == null || documentName.trim().isEmpty
            ? 'No document is currently open.'
            : 'The open document "${documentName.trim()}" is empty.',
      );
  } else {
    buffer
      ..writeln()
      ..writeln(
        '## Document'
        '${documentName == null || documentName.trim().isEmpty ? '' : ': ${documentName.trim()}'}',
      )
      ..writeln();
    buffer.writeln(_truncate(content, maxDocumentChars));
  }

  _writeComments(
    buffer,
    comments,
    documentContent,
    maxDocumentChars: maxDocumentChars,
    quoteChars: commentQuoteChars,
    contextChars: commentContextChars,
    canReadDocument: {for (final tool in tools) tool.name}
        .contains('read_document'),
  );

  final table = config.translationTable;
  if (table.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('## Translation table')
      ..writeln(
        'Whenever you write or quote document text, always use the preferred '
        'wording from this table instead of the original phrase:',
      );
    table.forEach((original, entry) {
      buffer.writeln('- "${original.trim()}" → "${entry.correction.trim()}"');
    });
  }

  return buffer.toString().trimRight();
}

/// Writes the open comments together with where each one sits in the document.
///
/// A comment is only half the story without its anchor: the agent has to know
/// *which* text the user meant, especially when several comments look alike or
/// when the document above had to be truncated. Every comment is therefore
/// quoted together with the range it covers, the text before and after it, and
/// the offset and line of that range.
void _writeComments(
  StringBuffer buffer,
  List<DocumentComment> comments,
  String? documentContent, {
  required int maxDocumentChars,
  required int quoteChars,
  required int contextChars,
  required bool canReadDocument,
}) {
  final open = comments.where((c) => c.text.trim().isNotEmpty).toList();
  if (open.isEmpty) return;
  final locate = canReadDocument
      ? 'Line and character offsets locate the anchor precisely; pass one of '
          'them to read_document to read the raw text from there.'
      : 'Line and character offsets locate the anchor precisely.';
  buffer
    ..writeln()
    ..writeln('## Comments on the document')
    ..writeln(
      'The user has left '
      '${open.length == 1 ? 'a comment' : '${open.length} comments'} '
      'on the document below. Each comment is anchored to a range of the '
      'document text: "Anchored text" is exactly the text the comment covers '
      '(it is highlighted in the user\'s editor), and "Before"/"After" quote '
      'the text around it, so you can always tell what a comment refers to '
      'and where it sits — even when the document above was truncated. $locate '
      'When you answer or edit, refer to the text a comment is anchored to so '
      'the user can tell which comment you mean.',
    );
  for (final comment in open) {
    buffer.writeln(_renderComment(
      comment,
      documentContent,
      maxDocumentChars: maxDocumentChars,
      quoteChars: quoteChars,
      contextChars: contextChars,
      canReadDocument: canReadDocument,
    ));
  }
}

/// Renders one comment as a bullet followed by its anchor and context.
String _renderComment(
  DocumentComment comment,
  String? documentContent, {
  required int maxDocumentChars,
  required int quoteChars,
  required int contextChars,
  required bool canReadDocument,
}) {
  final head = '- [#${comment.id}] "${_oneLine(comment.text)}"'
      ' — ${comment.author}';
  final content = documentContent;
  if (content == null) {
    return '$head\n  The open document has no text, so the anchor cannot be '
        'shown; ask the user what the comment refers to.';
  }
  final anchor = CommentAnchor.resolve(
    comment,
    content,
    coveredChars: quoteChars,
    contextChars: contextChars,
  );
  final lines = <String>[
    _anchorLine(
      anchor,
      beyondTruncation:
          content.length > maxDocumentChars && anchor.start >= maxDocumentChars,
      canReadDocument: canReadDocument,
    ),
  ];
  final before = anchor.before;
  if (before != null) lines.add('Before: "$before"');
  final after = anchor.after;
  if (after != null) lines.add('After: "$after"');
  return [head, ...lines].join('\n  ');
}

/// Describes where [anchor] sits and quotes the text it covers.
String _anchorLine(
  CommentAnchor anchor, {
  required bool beyondTruncation,
  required bool canReadDocument,
}) {
  final unit = anchor.coveredLength > 1 ? 'characters' : 'character';
  final position = anchor.endLine > anchor.line
      ? '$unit ${anchor.positionLabel}, lines ${anchor.line}–${anchor.endLine}'
      : '$unit ${anchor.positionLabel}, line ${anchor.line}';
  final notes = <String>[];
  if (anchor.coveredTruncated) {
    notes.add('shortened: only the first ${anchor.quotedLength} of the '
        '${anchor.coveredLength} anchored characters are quoted');
  }
  if (!anchor.matchesDocument) {
    notes.add('the document changed since this comment was written and the '
        'range was clamped; use the quoted text to find the right place');
  }
  if (beyondTruncation) {
    const past = 'this range lies past the point where the document above '
        'was truncated';
    notes.add(canReadDocument
        ? '$past; call read_document with offset ${anchor.start} to see it'
        : past);
  }
  final note = notes.isEmpty ? '' : ' [${notes.join('; ')}]';
  if (!anchor.hasCoveredText) {
    return 'No text is highlighted by this comment; it sits at $position.$note';
  }
  return 'Anchored text ($position): "${anchor.coveredText}"$note';
}

/// Collapses the whitespace of [text] so it fits on a single prompt line.
String _oneLine(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Explains the available [tools] and attached [supportingFiles].
void _writeToolGuidance(
  StringBuffer buffer,
  List<LlmTool> tools,
  List<String> supportingFiles,
) {
  final names = {for (final tool in tools) tool.name};
  buffer.writeln(
    'You have no access to the file system or the internet. You can act '
    'only through these tools: ${names.join(', ')}.',
  );
  if (names.contains('write_document')) {
    buffer.writeln(
      'When the user asks you to change the document, make the change with '
      'write_document instead of pasting revised text into the chat, then '
      'briefly say what you suggested. Your edits appear in the document as '
      'inline suggestions: the replaced text is struck through next to your '
      'replacement, with Accept and Deny buttons. The user decides which '
      'suggestions to keep, so describe them as proposals, not as finished '
      'changes.',
    );
  }
  if (names.contains('resolve_comment')) {
    buffer.writeln(
      'Comments below are labelled with their id, e.g. [#comment-1], and each '
      'one quotes the text it is anchored to. When the user asks you to '
      'resolve a comment — or once you have addressed one and the user '
      'confirms — call resolve_comment with the id of that comment. '
      'Resolving deletes the comment from the document.',
    );
  }
  if (names.contains('read_document')) {
    buffer.writeln(
      'The user may edit the document while you work, so the snapshot below '
      'can be out of date. If an edit fails because text was not found, call '
      'read_document for the current content and try again.',
    );
  }
  if (names.contains('read_supporting_file')) {
    buffer
      ..writeln()
      ..writeln('## Supporting files');
    if (supportingFiles.isEmpty) {
      buffer.writeln(
        'The user has not attached any supporting files. If you need one, '
        'ask the user to attach it with the paperclip button in the chat.',
      );
    } else {
      buffer.writeln(
        'The user attached these files for reference. Read them with '
        'read_supporting_file when they are relevant:',
      );
      for (final name in supportingFiles) {
        buffer.writeln('- $name');
      }
    }
  }
}

/// Truncates [text] to at most [maxChars] characters.
///
/// When truncation happens, the cut is moved to the last newline before the
/// limit (so paragraphs are not split mid-line) and a marker is appended.
String _truncate(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  var cut = text.lastIndexOf('\n', maxChars);
  if (cut < maxChars ~/ 2) cut = maxChars;
  return '${text.substring(0, cut).trimRight()}\n[... document truncated ...]';
}
