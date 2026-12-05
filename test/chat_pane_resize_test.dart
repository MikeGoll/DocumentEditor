import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/chat/chat_history_store.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/ui/agent_chat_pane.dart';
import 'package:document_editor/src/ui/chat_layout_controller.dart';
import 'package:document_editor/src/ui/document_view_pane.dart';
import 'package:document_editor/src/ui/main_layout.dart';
import 'package:document_editor/src/ui/pane_splitter.dart';

/// Tests for the resizable split between the document pane and the chat pane.
void main() {
  late Directory tempDir;
  late DocumentState state;
  late ChatController chat;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('chat_resize_test');
    state = DocumentState();
  });

  tearDown(() {
    chat.dispose();
    state.dispose();
    tempDir.deleteSync(recursive: true);
  });

  Future<void> pumpApp(WidgetTester tester,
      {Size size = const Size(1400, 900)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      chat = ChatController(
        document: state,
        store: ChatHistoryStore(baseDirectory: tempDir.path),
      );
      await chat.whenIdle;
    });

    await tester.pumpWidget(
      MaterialApp(
        home: DocumentScope(
          document: state,
          child: MainLayout(chat: chat),
        ),
      ),
    );
    await tester.pump();
  }

  double chatPaneWidth(WidgetTester tester) =>
      tester.getSize(find.byType(AgentChatPane)).width;

  testWidgets('starts at the default width with a splitter present',
      (tester) async {
    await pumpApp(tester);
    expect(find.byType(PaneSplitter), findsOneWidget);
    expect(chatPaneWidth(tester), kChatPaneDefaultWidth);
  });

  testWidgets('dragging the splitter left widens the chat pane',
      (tester) async {
    await pumpApp(tester);

    await tester.drag(find.byType(PaneSplitter), const Offset(-100, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(chatPaneWidth(tester), closeTo(kChatPaneDefaultWidth + 100, 0.5));
  });

  testWidgets('dragging the splitter right narrows the chat pane',
      (tester) async {
    await pumpApp(tester);

    await tester.drag(find.byType(PaneSplitter), const Offset(-100, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(PaneSplitter), const Offset(60, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(chatPaneWidth(tester), closeTo(kChatPaneDefaultWidth + 40, 0.5));
  });

  testWidgets('dragging far right clamps at the minimum width',
      (tester) async {
    await pumpApp(tester);

    await tester.drag(find.byType(PaneSplitter), const Offset(2000, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(chatPaneWidth(tester), kChatPaneMinWidth);
    // The document pane keeps everything else.
    expect(
      tester.getSize(find.byType(DocumentViewPane)).width,
      1400 - kChatPaneMinWidth - kPaneSplitterWidth,
    );
  });

  testWidgets('dragging far left clamps at the window-derived maximum',
      (tester) async {
    await pumpApp(tester);

    await tester.drag(find.byType(PaneSplitter), const Offset(-3000, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    const expectedMax = 1400 - kDocumentPaneMinWidth - kPaneSplitterWidth;
    expect(chatPaneWidth(tester), expectedMax);
    // The document pane is never squeezed below its minimum.
    expect(
      tester.getSize(find.byType(DocumentViewPane)).width,
      greaterThanOrEqualTo(kDocumentPaneMinWidth),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('double-tapping the splitter restores the default width',
      (tester) async {
    await pumpApp(tester);

    await tester.drag(find.byType(PaneSplitter), const Offset(-100, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(chatPaneWidth(tester), closeTo(kChatPaneDefaultWidth + 100, 0.5));

    final splitter = find.byType(PaneSplitter);
    await tester.tap(splitter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(splitter);
    await tester.pumpAndSettle();

    expect(chatPaneWidth(tester), kChatPaneDefaultWidth);
  });

  testWidgets('a widened chat re-clamps when the window shrinks',
      (tester) async {
    await pumpApp(tester);

    // Widen the chat to its maximum at 1400px (912).
    await tester.drag(find.byType(PaneSplitter), const Offset(-3000, 0), kind: ui.PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(chatPaneWidth(tester), 1400 - kDocumentPaneMinWidth - kPaneSplitterWidth);

    // Shrink the OS window; the layout must re-clamp without overflow.
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(chatPaneWidth(tester), 1200 - kDocumentPaneMinWidth - kPaneSplitterWidth);
    expect(tester.takeException(), isNull);
  });
}