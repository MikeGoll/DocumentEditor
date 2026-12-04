import 'package:document_editor/src/comments/document_comment.dart';
import 'package:document_editor/src/config/agent_config.dart';
import 'package:document_editor/src/config/translation_entry.dart';
import 'package:document_editor/src/llm/llm_client.dart';
import 'package:document_editor/src/llm/system_prompt.dart';
import 'package:flutter_test/flutter_test.dart';

const _readDocumentTool = LlmTool(
  name: 'read_document',
  description: 'Reads the document.',
  parameters: {},
);

void main() {
  group('buildAgentSystemPrompt', () {
    test('includes the default system prompt when none is configured', () {
      final prompt = buildAgentSystemPrompt(config: AgentConfig());

      expect(prompt, contains(AgentConfig.defaultSystemPrompt));
      expect(prompt, contains('no access to the file system'));
    });

    test('includes a custom system prompt instead of the default', () {
      final config = AgentConfig(systemPrompt: 'Be brief and formal.');
      final prompt = buildAgentSystemPrompt(config: config);

      expect(prompt, contains('Be brief and formal.'));
      expect(prompt, isNot(contains(AgentConfig.defaultSystemPrompt)));
    });

    test('includes the document name and content', () {
      final prompt = buildAgentSystemPrompt(
        config: AgentConfig(),
        documentName: 'notes.txt',
        documentContent: 'The sky is blue.',
      );

      expect(prompt, contains('## Document: notes.txt'));
      expect(prompt, contains('The sky is blue.'));
    });

    test('reports when no document is open', () {
      final prompt = buildAgentSystemPrompt(config: AgentConfig());

      expect(prompt, contains('No document is currently open.'));
    });

    test('reports an empty open document', () {
      final prompt = buildAgentSystemPrompt(
        config: AgentConfig(),
        documentName: 'empty.txt',
        documentContent: '   ',
      );

      expect(prompt, contains('The open document "empty.txt" is empty.'));
    });

    test('includes open comments', () {
      final prompt = buildAgentSystemPrompt(
        config: AgentConfig(),
        documentContent: 'Body text.',
        comments: [
          DocumentComment.create(
            id: 'c1',
            start: 0,
            end: 4,
            text: 'Make the intro shorter',
          ),
          DocumentComment.create(id: 'c2', start: 0, end: 0, text: '   '),
        ],
      );

      expect(prompt, contains('## Comments on the document'));
      expect(prompt, contains('- [#c1] "Make the intro shorter"'));
      // Blank comments are filtered out: exactly one bullet is rendered.
      expect(RegExp(r'^- ', multiLine: true).allMatches(prompt).length, 1);
    });

    test('omits the comments section when there are no comments', () {
      final prompt = buildAgentSystemPrompt(config: AgentConfig());

      expect(prompt, isNot(contains('## Comments')));
    });

    group('comment anchors', () {
      // "dog" sits at characters 36..39 of this line.
      const document = 'The quick brown fox jumps. The lazy dog sleeps.\n';
      final comment = DocumentComment.create(
        id: 'c1',
        start: 36,
        end: 39,
        text: 'Rename this dog',
        author: 'Ada',
      );

      String promptFor({
        String? documentContent = document,
        int commentQuoteChars = 400,
        int commentContextChars = 200,
        List<DocumentComment>? comments,
        List<LlmTool> tools = const [],
      }) =>
          buildAgentSystemPrompt(
            config: AgentConfig(),
            documentContent: documentContent,
            comments: comments ?? [comment],
            commentQuoteChars: commentQuoteChars,
            commentContextChars: commentContextChars,
            tools: tools,
          );

      test('quotes the text the comment covers', () {
        final prompt = promptFor();

        expect(
          prompt,
          contains('Anchored text (characters 36\u201339, line 1): "dog"'),
        );
      });

      test('quotes the text around the anchor', () {
        final prompt = promptFor();

        expect(
          prompt,
          contains('Before: "The quick brown fox jumps. The lazy"'),
        );
        expect(prompt, contains('After: "sleeps."'));
      });

      test('names the comment author and its id', () {
        final prompt = promptFor();

        expect(prompt, contains('- [#c1] "Rename this dog" \u2014 Ada'));
      });

      test('reports a collapsed anchor as having no highlighted text', () {
        final prompt = promptFor(comments: [
          DocumentComment.create(id: 'c2', start: 4, end: 4, text: 'Here?'),
        ]);

        expect(
          prompt,
          contains(
            'No text is highlighted by this comment; it sits at character 4, '
            'line 1.',
          ),
        );
        expect(prompt, contains('Before: "The"'));
        expect(
          prompt,
          contains('After: "quick brown fox jumps. The lazy dog sleeps."'),
        );
      });

      test('shortens an anchored range that is longer than the quote limit', () {
        final prompt = promptFor(
          comments: [
            DocumentComment.create(
              id: 'c3',
              start: 0,
              end: 20,
              text: 'Rewrite the opening',
            ),
          ],
          commentQuoteChars: 12,
        );

        // Cut at a word boundary, marked with an ellipsis, and the real size
        // of the range is still reported.
        expect(
          prompt,
          contains('Anchored text (characters 0\u201320, line 1): '
              '"The quick\u2026"'),
        );
        expect(
          prompt,
          contains('[shortened: only the first 9 of the 20 anchored '
              'characters are quoted]'),
        );
      });

      test('shortens long surrounding text and keeps the part next to the anchor', () {
        final prompt = promptFor(commentContextChars: 10);

        expect(prompt, contains('Before: "\u2026The lazy"'));
        expect(
          prompt,
          isNot(contains('Before: "The quick brown fox jumps. The lazy"')),
        );
      });

      test('flags an anchor that no longer fits the document', () {
        final prompt = promptFor(
          documentContent: 'Short.',
          comments: [
            DocumentComment.create(
              id: 'c4',
              start: 30,
              end: 40,
              text: 'Gone?',
            ),
          ],
        );

        expect(prompt, contains('the document changed since this comment was '
            'written'));
      });

      test('points at read_document when the anchor is past the truncation', () {
        final long = '${List.filled(200, 'word ').join()}the end.';
        final prompt = buildAgentSystemPrompt(
          config: AgentConfig(),
          documentContent: long,
          comments: [
            DocumentComment.create(
              id: 'c5',
              start: long.length - 8,
              end: long.length - 4,
              text: 'Finish this',
            ),
          ],
          tools: const [_readDocumentTool],
          maxDocumentChars: 500,
        );

        expect(prompt, contains('truncated'));
        expect(
          prompt,
          contains('call read_document with offset ${long.length - 8}'),
        );
      });

      test('does not point at a tool the agent does not have', () {
        final prompt = promptFor();

        expect(prompt, isNot(contains('read_document')));
      });

      test('renders a comment without anchors when no document is open', () {
        final prompt = promptFor(documentContent: null);

        expect(prompt, contains('- [#c1] "Rename this dog"'));
        expect(prompt, contains('the anchor cannot be shown'));
      });

      test('explains that the quotes locate the comment in the document', () {
        final prompt = promptFor(
          tools: const [_readDocumentTool],
        );

        expect(prompt, contains('"Anchored text" is exactly the text'));
        expect(prompt, contains('Line and character offsets locate the anchor'));
        expect(
          prompt,
          contains('pass one of them to read_document to read the raw text'),
        );
      });
    });

    test('injects the translation table', () {
      final config = AgentConfig(
        translationTable: {
          'utilize':
              const TranslationEntry(original: 'utilize', correction: 'use'),
          'leverage':
              const TranslationEntry(original: 'leverage', correction: 'use'),
        },
      );
      final prompt = buildAgentSystemPrompt(config: config);

      expect(prompt, contains('## Translation table'));
      expect(prompt, contains('- "utilize" → "use"'));
      expect(prompt, contains('- "leverage" → "use"'));
    });

    test('omits the translation table when it is empty', () {
      final prompt = buildAgentSystemPrompt(config: AgentConfig());

      expect(prompt, isNot(contains('## Translation table')));
    });

    test('truncates long documents and marks the cut', () {
      final longContent = List.generate(500, (i) => 'Line $i.').join('\n');
      final prompt = buildAgentSystemPrompt(
        config: AgentConfig(),
        documentContent: longContent,
        maxDocumentChars: 1000,
      );

      expect(prompt, contains('[... document truncated ...]'));
      expect(prompt, isNot(contains('Line 499')));
      // The cut lands on a line boundary: the last included line is whole.
      expect(prompt, contains('Line 100.'));
      expect(prompt, isNot(contains('Line 111')));
    });

    test('leaves short documents untouched', () {
      final prompt = buildAgentSystemPrompt(
        config: AgentConfig(),
        documentContent: 'Short.',
        maxDocumentChars: 100,
      );

      expect(prompt, contains('Short.'));
      expect(prompt, isNot(contains('truncated')));
    });
  });
}
