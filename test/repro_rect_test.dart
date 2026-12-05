import 'dart:io';

import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/documents/edit_suggestions.dart';
import 'package:document_editor/src/ui/document_view_pane.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late DocumentState state;
  late EditSuggestionController suggestions;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('repro_rect');
    state = DocumentState();
    suggestions = EditSuggestionController(state);
  });

  tearDown(() {
    suggestions.dispose();
    state.dispose();
    tempDir.deleteSync(recursive: true);
  });

  Future<void> pumpPane(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DocumentScope(
          document: state,
          child: EditSuggestionScope(
            suggestions: suggestions,
            child: const DocumentViewPane(),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('spacing fix that splits lines', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final file = File('${tempDir.path}/doc.md')
        ..writeAsStringSync('alpha\nbeta\ngamma\n');
      await state.openFile(file.path);
    });

    await pumpPane(tester);

    suggestions.proposeEdits(const [
      TextEdit(oldText: 'beta', newText: 'beta\n\nmore text here'),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('accept-suggestion')), findsWidgets);
  });

  testWidgets('append at end of a long document', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final file = File('${tempDir.path}/doc.md')
        ..writeAsStringSync('${List.generate(200, (i) => 'line $i').join('\n')}\n');
      await state.openFile(file.path);
    });

    await pumpPane(tester);

    suggestions.proposeEdits(const [
      TextEdit(oldText: '', newText: '\nappended paragraph of text'),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('accept-suggestion')), findsWidgets);
  });
}