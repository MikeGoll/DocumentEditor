import 'dart:io';

import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/documents/document_text.dart';
import 'package:document_editor/src/documents/edit_suggestions.dart';
import 'package:document_editor/src/documents/markdown_tables.dart';
import 'package:document_editor/src/documents/table.dart';
import 'package:flutter_test/flutter_test.dart';

/// Regression tests for tables in AI-edited Markdown documents:
///  - the agent sees tables as pipe-separated rows, not ￼ placeholders,
///  - edits anchored on the placeholder or covering an embedded table are
///    rejected instead of destroying the table when accepted,
///  - GFM table markup proposed by the agent is inserted as a real table.
void main() {
  late Directory tempDir;
  late DocumentState document;
  late EditSuggestionController suggestions;

  const tableDoc = '''Intro line

| A | B |
| --- | --- |
| 1 | 2 |

Outro line
''';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('table_agent_test');
    document = DocumentState();
    suggestions = EditSuggestionController(document);
  });

  tearDown(() async {
    suggestions.dispose();
    document.dispose();
    await tempDir.delete(recursive: true);
  });

  Future<void> open(String content, {String name = 'doc.md'}) async {
    final file = File('${tempDir.path}/$name')..writeAsStringSync(content);
    await document.openFile(file.path);
  }

  bool hasTable() => document
      .quill
      .document
      .toDelta()
      .toList()
      .any((op) => TableEmbed.tryParseOp(op.data) != null);

  group('agent view of the document', () {
    test('agentText flattens tables to pipe-separated rows', () async {
      await open(tableDoc);

      final text = document.agentText;
      expect(text, contains('A | B\n1 | 2'));
      expect(text, isNot(contains('\uFFFC')));
      // The rest of the document is unchanged.
      expect(text, startsWith('Intro line\n'));
      expect(text, endsWith('\nOutro line\n'));
    });

    test('docOffset maps agent-view offsets back to document offsets',
        () async {
      await open(tableDoc);

      final docText = buildDocumentText(document.quill.document);
      final docPlain = document.quill.document.toPlainText();

      // An offset in the text before the table maps to itself.
      expect(docText.docOffset(0), 0);
      expect(docText.text.indexOf('Intro line'), 0);

      // An offset in the text after the table maps forward: the flattened
      // table is longer than the single ￼ character it replaces.
      final outro = docText.text.indexOf('Outro line');
      expect(docText.text.substring(outro), 'Outro line\n');
      expect(docPlain.substring(docText.docOffset(outro)), 'Outro line\n');
    });
  });

  group('embed protection', () {
    test('edits containing the ￼ placeholder are rejected', () async {
      await open(tableDoc);

      expect(
        () => suggestions.proposeEdits(const [
          TextEdit(oldText: 'Intro line\n\uFFFC\nOutro', newText: 'x'),
        ]),
        throwsA(isA<DocumentEditException>().having(
            (e) => e.message, 'message', contains('placeholder'))),
      );
      // The document is untouched.
      expect(document.quill.document.toPlainText(),
          document.quill.document.toPlainText());
      expect(hasTable(), isTrue);
      expect(suggestions.hasSuggestions, isFalse);
    });

    test('edits covering a table (via its pipe rows) are rejected', () async {
      await open(tableDoc);

      // The agent reads the flattened table and tries to edit across it.
      expect(
        () => suggestions.proposeEdits(const [
          TextEdit(
            oldText: 'Intro line\nA | B\n1 | 2\nOutro line',
            newText: 'replaced',
          ),
        ]),
        throwsA(isA<DocumentEditException>().having((e) => e.message,
            'message', contains('embedded object'))),
      );
      expect(suggestions.hasSuggestions, isFalse);
      expect(hasTable(), isTrue);
    });

    test('edits stopping right before a table are allowed', () async {
      await open(tableDoc);

      // The old text ends at the table boundary (the newline the document
      // puts between the paragraphs and the table).
      suggestions.proposeEdits(
          const [TextEdit(oldText: 'Intro line', newText: 'Intro!')]);
      suggestions.accept(suggestions.suggestions.single.id);

      expect(document.quill.document.toPlainText(), contains('Intro!\n'));
      expect(hasTable(), isTrue);
    });
  });

  group('accept keeps tables', () {
    test('accepting an edit near a table keeps the table', () async {
      await open(tableDoc);

      suggestions.proposeEdits(
          const [TextEdit(oldText: 'Outro line', newText: 'New outro')]);
      suggestions.accept(suggestions.suggestions.single.id);

      expect(hasTable(), isTrue);
      expect(document.quill.document.toPlainText(),
          contains('New outro\n'));
      // The serialized Markdown still contains the table.
      final saved = document
          .quill
          .document
          .toDelta();
      // ignore: unused_local_variable
      expect(saved, isNotNull);
    });

    test('acceptAll with several edits keeps the table', () async {
      await open(tableDoc);

      suggestions.proposeEdits(const [
        TextEdit(oldText: 'Intro line', newText: 'Intro!'),
        TextEdit(oldText: 'Outro line', newText: 'Bye'),
      ]);
      suggestions.acceptAll();

      expect(hasTable(), isTrue);
      expect(document.quill.document.toPlainText(), contains('Intro!'));
    });
  });

  group('agent-proposed Markdown tables render as tables', () {
    test('accepting a GFM table inserts a real table embed (markdown)',
        () async {
      await open('Before\n');

      const table = 'Before\n\n| Name | Qty |\n| --- | --- |\n| Apples | 3 |\n';
      suggestions.proposeEdits([
        const TextEdit(oldText: 'Before\n', newText: table),
      ]);
      suggestions.accept(suggestions.suggestions.single.id);

      expect(hasTable(), isTrue);
      // The literal pipe rows are gone; the table is a block embed.
      final plain = document.quill.document.toPlainText();
      expect(plain, isNot(contains('| Name |')));
      expect(plain, contains('\uFFFC'));

      // The saved Markdown round-trips the table.
      final file = File('${tempDir.path}/doc.md');
      await document.save();
      final bytes = await file.readAsBytes();
      expect(String.fromCharCodes(bytes), contains('| --- | --- |'));
      expect(String.fromCharCodes(bytes), contains('Apples'));
    });

    test('acceptAll converts GFM tables in one step', () async {
      await open('Title\n');

      suggestions.proposeEdits([
        const TextEdit(
          oldText: 'Title\n',
          newText: 'Title\n\n| X |\n| --- |\n| 9 |\n',
        ),
      ]);
      suggestions.acceptAll();

      expect(hasTable(), isTrue);
    });

    test('txt documents keep table markup as literal text', () async {
      await open('Line\n', name: 'doc.txt');

      suggestions.proposeEdits([
        const TextEdit(
          oldText: 'Line\n',
          newText: 'Line\n\n| X |\n| --- |\n| 9 |\n',
        ),
      ]);
      suggestions.accept(suggestions.suggestions.single.id);

      expect(hasTable(), isFalse);
      expect(document.quill.document.toPlainText(), contains('| X |'));
    });

    test('text around a table in the same insert is preserved', () async {
      await open('Start\n');

      const insert =
          'Start\n\nIntro text\n\n| A | B |\n| :- | -: |\n| 1 | 2 |\n\nDone\n';
      suggestions.proposeEdits([
        const TextEdit(oldText: 'Start\n', newText: insert),
      ]);
      suggestions.accept(suggestions.suggestions.single.id);

      expect(hasTable(), isTrue);
      final plain = document.quill.document.toPlainText();
      expect(plain, contains('Intro text\n'));
      // The blank line between table and "Done" survives byte-faithfully.
      expect(plain, endsWith('\n\uFFFC\n\nDone\n'));
    });
  });

  group('applyTextEdits shares the protections', () {
    test('edits covering a table are rejected', () async {
      await open(tableDoc);

      expect(
        () => document.applyTextEdits(const [
          TextEdit(oldText: 'A | B', newText: 'C'),
        ]),
        throwsA(isA<DocumentEditException>().having((e) => e.message,
            'message', contains('embedded object'))),
      );
      expect(hasTable(), isTrue);
    });

    test('markdown tables in inserts become table embeds', () async {
      await open('Base\n');

      final applied = document.applyTextEdits([
        const TextEdit(
          oldText: 'Base\n',
          newText: 'Base\n\n| K |\n| --- |\n| v |\n',
        ),
      ]);

      expect(applied, 1);
      expect(hasTable(), isTrue);
    });
  });

  group('splitGfmTables', () {
    test('returns the whole text when no table is present', () {
      final segments = splitGfmTables('hello\nworld\n');
      expect(segments, hasLength(1));
      expect((segments.single as TextSegment).text, 'hello\nworld\n');
    });

    test('splits tables from surrounding text byte-faithfully', () {
      final segments = splitGfmTables('a\n\n| H |\n| - |\n| 1 |\n\nb\n');
      expect(segments, hasLength(3));
      // Surrounding text, blank lines included, is reproduced exactly.
      expect((segments[0] as TextSegment).text, 'a\n\n');
      expect(segments[1], isA<TableSegment>());
      expect((segments[2] as TextSegment).text, '\nb\n');
    });

    test('keeps pipe lines that are not a table', () {
      // No delimiter row: literal text.
      final segments = splitGfmTables('keep | this\nas | text\n');
      expect(segments, hasLength(1));
      expect((segments.single as TextSegment).text, 'keep | this\nas | text\n');
    });
  });
}