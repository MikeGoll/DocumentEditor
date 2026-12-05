import 'dart:async';
import 'dart:io';

import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/chat/chat_history_store.dart';
import 'package:document_editor/src/chat/chat_message.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/documents/edit_suggestions.dart';
import 'package:document_editor/src/llm/llm_client.dart';
import 'package:document_editor/src/tools/document_tools.dart';
import 'package:document_editor/src/tools/supporting_files.dart';
import 'package:document_editor/src/tools/tool_registry.dart';
import 'package:document_editor/src/ui/document_view_pane.dart';
import 'package:document_editor/src/ui/main_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';

/// Writes [content] to [name] in [dir] and returns the file path.
String _writeTempFile(Directory dir, String name, String content) {
  final file = File('${dir.path}/$name')..writeAsStringSync(content);
  return file.path;
}

/// UI tests for agent tool use: edits made through the write tool appear in
/// the open editor, tool activity shows in the chat, and attached
/// supporting files are listed.
///
/// As in chat_ui_test, real file I/O is started inside
/// [WidgetTester.runAsync].
void main() {
  late Directory tempDir;
  late DocumentState state;
  late EditSuggestionController suggestions;
  late SupportingFiles files;
  late ChatController chat;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('agent_tools_ui_test');
    state = DocumentState();
    suggestions = EditSuggestionController(state);
    files = SupportingFiles();
  });

  tearDown(() {
    chat.dispose();
    suggestions.dispose();
    files.dispose();
    state.dispose();
    tempDir.deleteSync(recursive: true);
  });

  /// An agent that edits the document through the real write tool.
  AgentResponder editingAgent(String oldText, String newText) {
    final tools = ToolRegistry([WriteDocumentTool(suggestions)]);
    return ({
      required List<ChatMessage> history,
      required void Function(String chunk) onChunk,
      required void Function(String error) onError,
      required void Function(String summary) onToolActivity,
      required bool Function() isCancelled,
    }) async {
      final execution = await tools.execute(LlmToolCall(
        id: 'w',
        name: 'write_document',
        arguments: {
          'edits': [
            {'old_text': oldText, 'new_text': newText},
          ],
        },
      ));
      onToolActivity(execution.summary);
      onChunk('Done.');
    };
  }

  Future<void> pumpApp(WidgetTester tester, {AgentResponder? agent}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final file = File('${tempDir.path}/doc.txt')
        ..writeAsStringSync('The draft sentence.');
      await state.openFile(file.path);
      chat = ChatController(
        document: state,
        store: ChatHistoryStore(baseDirectory: tempDir.path),
        agent: agent,
      );
      await chat.whenIdle;
    });

    await tester.pumpWidget(
      MaterialApp(
        home: DocumentScope(
          document: state,
          child: MainLayout(chat: chat, supportingFiles: files),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('agent edits appear inline with accept/deny controls',
      (tester) async {
    await pumpApp(tester,
        agent: editingAgent('draft sentence', 'final sentence'));
    expect(find.textContaining('The draft sentence.', findRichText: true),
        findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('chat-input')), 'Fix');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('chat-send')));
      await tester.pump();
      await chat.whenReplyDone;
      await chat.whenIdle;
    });
    await tester.pumpAndSettle();

    // The proposal appears inline next to the struck-through original...
    expect(
        find.textContaining('draft sentencefinal sentence.',
            findRichText: true),
        findsOneWidget);
    // ...with accept/deny controls next to it.
    expect(find.byKey(const ValueKey('accept-suggestion')), findsOneWidget);
    expect(find.byKey(const ValueKey('deny-suggestion')), findsOneWidget);
    expect(find.text('Proposed an edit'), findsOneWidget);
    expect(find.text('Done.'), findsOneWidget);
    // Unsaved agent edits mark the document dirty.
    expect(find.text('doc.txt*'), findsOneWidget);

    // Accepting keeps the new text and drops the original.
    await tester.tap(find.byKey(const ValueKey('accept-suggestion')));
    await tester.pumpAndSettle();
    expect(find.textContaining('The final sentence.', findRichText: true),
        findsOneWidget);
    expect(find.textContaining('draft sentence', findRichText: true),
        findsNothing);
    expect(find.byKey(const ValueKey('accept-suggestion')), findsNothing);

    // Accepting is undoable from the toolbar: the suggestion comes back.
    await tester.tap(find.byTooltip('Undo (Ctrl/Cmd+Z)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('draft sentencefinal sentence.',
        findRichText: true),
        findsOneWidget);
    expect(find.byKey(const ValueKey('accept-suggestion')), findsOneWidget);
  });

  testWidgets('denying a suggestion removes it and keeps the original',
      (tester) async {
    await pumpApp(tester,
        agent: editingAgent('draft sentence', 'final sentence'));

    await tester.enterText(find.byKey(const ValueKey('chat-input')), 'Fix');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('chat-send')));
      await tester.pump();
      await chat.whenReplyDone;
      await chat.whenIdle;
    });
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('deny-suggestion')));
    await tester.pumpAndSettle();
    expect(find.textContaining('The draft sentence.', findRichText: true),
        findsOneWidget);
    expect(find.textContaining('final sentence', findRichText: true),
        findsNothing);
    expect(find.byKey(const ValueKey('deny-suggestion')), findsNothing);
  });

  testWidgets('accept all changes applies a sweeping proposal in one step',
      (tester) async {
    final tools = ToolRegistry([WriteDocumentTool(suggestions)]);
    await pumpApp(tester, agent: ({
      required List<ChatMessage> history,
      required void Function(String chunk) onChunk,
      required void Function(String error) onError,
      required void Function(String summary) onToolActivity,
      required bool Function() isCancelled,
    }) async {
      final execution = await tools.execute(const LlmToolCall(
        id: 'w',
        name: 'write_document',
        arguments: {
          'edits': [
            {'old_text': 'draft', 'new_text': 'final'},
            {'old_text': 'sentence', 'new_text': 'paragraph'},
          ],
        },
      ));
      onToolActivity(execution.summary);
    });

    await tester.enterText(find.byKey(const ValueKey('chat-input')), 'Fix');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('chat-send')));
      await tester.pump();
      await chat.whenReplyDone;
      await chat.whenIdle;
    });
    await tester.pumpAndSettle();

    // Both proposals are pending, each with its own controls, and the
    // banner offers a single accept-all action.
    expect(find.byKey(const ValueKey('accept-suggestion')), findsNWidgets(2));
    expect(
        find.byKey(const ValueKey('accept-all-suggestions')), findsOneWidget);
    expect(find.text('The agent proposed 2 edits.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('accept-all-suggestions')));
    await tester.pumpAndSettle();

    // Every proposal is applied, no controls or banner remain.
    expect(find.textContaining('The final paragraph.', findRichText: true),
        findsOneWidget);
    expect(find.textContaining('draft', findRichText: true), findsNothing);
    expect(find.textContaining('sentence', findRichText: true), findsNothing);
    expect(find.byKey(const ValueKey('accept-suggestion')), findsNothing);
    expect(find.byKey(const ValueKey('accept-all-suggestions')), findsNothing);
  });

  testWidgets('accepting a suggestion keeps the scroll position',
      (tester) async {
    // A long document so the editor actually scrolls. Proposals are added
    // through the controller directly; no chat round-trip is needed.
    final longText =
        '${List.generate(120, (i) => 'line $i').join('\n')}\n';
    await pumpApp(tester);
    await tester.runAsync(
        () => state.openFile(_writeTempFile(tempDir, 'long.txt', longText)));
    await tester.pump();

    suggestions.proposeEdits(const [
      TextEdit(oldText: 'line 110', newText: 'LINE ONE TEN'),
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('accept-suggestion')), findsOneWidget);

    // Scroll to the bottom, well away from the proposal at the top.
    final scrollable = tester.state<ScrollableState>(find.descendant(
      of: find.byType(QuillEditor),
      matching: find.byType(Scrollable),
    ));
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(0));

    await tester.tap(find.byKey(const ValueKey('accept-suggestion')));
    await tester.pumpAndSettle();

    // The position stays where the user left it (at the bottom here; the
    // exact offset shifts only because the banner disappears and the
    // viewport grows). It must not jump back to the top.
    expect(scrollable.position.pixels, scrollable.position.maxScrollExtent,
        reason: 'accepting a suggestion must not move the scroll position');
  });

  testWidgets('scroll-to-change button moves through the suggestions',
      (tester) async {
    final longText =
        '${List.generate(120, (i) => 'line $i').join('\n')}\n';
    await pumpApp(tester);
    await tester.runAsync(
        () => state.openFile(_writeTempFile(tempDir, 'long2.txt', longText)));
    await tester.pump();

    suggestions.proposeEdits(const [
      TextEdit(oldText: 'line 40', newText: 'FORTY'),
      TextEdit(oldText: 'line 80', newText: 'EIGHTY'),
    ]);
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(find.descendant(
      of: find.byType(QuillEditor),
      matching: find.byType(Scrollable),
    ));
    scrollable.position.jumpTo(0);
    await tester.pump();

    // First tap brings the first suggestion to the top of the viewport.
    await tester.tap(find.byKey(const ValueKey('scroll-to-change')));
    await tester.pumpAndSettle();
    final firstStop = scrollable.position.pixels;
    expect(firstStop, greaterThan(0));

    // Second tap moves to the next suggestion further down.
    await tester.tap(find.byKey(const ValueKey('scroll-to-change')));
    await tester.pumpAndSettle();
    final secondStop = scrollable.position.pixels;
    expect(secondStop, greaterThanOrEqualTo(firstStop));

    // Past the last suggestion the taps wrap around to the first.
    await tester.tap(find.byKey(const ValueKey('scroll-to-change')));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, firstStop);
  });

  testWidgets('user can keep editing while the agent is responding',
      (tester) async {
    // The agent waits for [release] before writing, so the user can type
    // while the reply is in flight. Created inside runAsync below: a
    // completer from the fake-async zone would never deliver its value.
    late Completer<void> release;
    final tools = ToolRegistry([WriteDocumentTool(suggestions)]);
    await pumpApp(tester, agent: ({
      required List<ChatMessage> history,
      required void Function(String chunk) onChunk,
      required void Function(String error) onError,
      required void Function(String summary) onToolActivity,
      required bool Function() isCancelled,
    }) async {
      await release.future;
      final execution = await tools.execute(const LlmToolCall(
        id: 'w',
        name: 'write_document',
        arguments: {
          'edits': [
            {'old_text': 'draft', 'new_text': 'final'},
          ],
        },
      ));
      onToolActivity(execution.summary);
    });

    await tester.enterText(find.byKey(const ValueKey('chat-input')), 'Fix');
    await tester.runAsync(() async {
      release = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('chat-send')));
      await tester.pump();
      expect(chat.isResponding, isTrue);

      // The user types at the start of the document mid-reply.
      state.quill.replaceText(
          0, 0, 'Note: ', const TextSelection.collapsed(offset: 6));
      await tester.pump();
      expect(
          find.textContaining('Note: The draft sentence.', findRichText: true),
          findsOneWidget);

      release.complete();
      await chat.whenReplyDone;
      await chat.whenIdle;
    });
    await tester.pumpAndSettle();

    // Both the user's typing and the agent's proposal are present, and the
    // user's caret stayed with the text it was in.
    expect(
        find.textContaining('Note: The draftfinal sentence.',
            findRichText: true),
        findsOneWidget);
    expect(state.quill.selection, const TextSelection.collapsed(offset: 6));

    // Accepting the proposal applies it on top of the user's typing.
    suggestions.accept(suggestions.suggestions.single.id);
    await tester.pump();
    expect(
        find.textContaining('Note: The final sentence.', findRichText: true),
        findsOneWidget);
  });

  testWidgets('attached supporting files are listed and removable',
      (tester) async {
    await pumpApp(tester);
    expect(find.byTooltip('Attach supporting files for the agent'),
        findsOneWidget);
    expect(find.byType(InputChip), findsNothing);

    files.addAll(['/data/notes.md', '/data/brief.docx']);
    await tester.pump();
    expect(find.widgetWithText(InputChip, 'notes.md'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'brief.docx'), findsOneWidget);

    await tester.tap(find.descendant(
      of: find.widgetWithText(InputChip, 'notes.md'),
      matching: find.byTooltip('Remove'),
    ));
    await tester.pump();
    expect(files.paths, ['/data/brief.docx']);
    expect(find.widgetWithText(InputChip, 'notes.md'), findsNothing);
  });
}
