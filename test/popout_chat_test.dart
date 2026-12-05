import 'dart:io';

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
import 'package:document_editor/src/ui/popout_chat_window.dart';

/// Tests for popping the chat pane out into a floating window and docking
/// it again.
void main() {
  late Directory tempDir;
  late DocumentState state;
  late ChatController chat;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('popout_chat_test');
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

  Finder popoutButton() => find.byKey(const ValueKey('chat-popout'));
  Finder dockButton() => find.byKey(const ValueKey('chat-dock'));
  Finder floatingWindow() => find.byType(PopoutChatWindow);

  Future<void> sendMessage(WidgetTester tester, String text) async {
    await tester.enterText(
      find.byKey(const ValueKey('chat-input')),
      text,
    );
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('chat-send')));
      await tester.pump();
      await chat.whenIdle;
    });
    await tester.pump();
  }

  testWidgets('pop out hides the docked pane and shows the floating window',
      (tester) async {
    await pumpApp(tester);
    final documentWidthBefore =
        tester.getSize(find.byType(DocumentViewPane)).width;

    await tester.tap(popoutButton());
    await tester.pumpAndSettle();

    expect(floatingWindow(), findsOneWidget);
    // The docked slot (splitter + sized chat) is gone; the chat pane now
    // lives inside the floating window.
    expect(find.byType(PaneSplitter), findsNothing);
    expect(find.byType(AgentChatPane), findsOneWidget);
    // The document pane grows to the full window width.
    expect(
      tester.getSize(find.byType(DocumentViewPane)).width,
      greaterThan(documentWidthBefore),
    );
  });

  testWidgets('an unsent draft survives pop out and pop in',
      (tester) async {
    await pumpApp(tester);

    await tester.enterText(
      find.byKey(const ValueKey('chat-input')),
      'half-typed draft',
    );

    await tester.tap(popoutButton());
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('chat-input'))).controller!.text,
      'half-typed draft',
    );

    await tester.tap(dockButton());
    await tester.pumpAndSettle();
    expect(floatingWindow(), findsNothing);
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('chat-input'))).controller!.text,
      'half-typed draft',
    );
  });

  testWidgets('chat works while popped out', (tester) async {
    await pumpApp(tester);

    await tester.tap(popoutButton());
    await tester.pumpAndSettle();

    await sendMessage(tester, 'message from the floating window');

    expect(find.text('message from the floating window'), findsOneWidget);
    expect(floatingWindow(), findsOneWidget);
  });

  testWidgets('dragging the title bar moves the window within bounds',
      (tester) async {
    await pumpApp(tester);
    await tester.tap(popoutButton());
    await tester.pumpAndSettle();

    final window = find.byType(PopoutChatWindow);
    final before = tester.getTopLeft(window);

    await tester.drag(find.byKey(const ValueKey('popout-drag-handle')),
        const Offset(60, 40));
    await tester.pumpAndSettle();

    final after = tester.getTopLeft(window);
    expect(after.dx, closeTo(before.dx + 60, 0.5));
    expect(after.dy, closeTo(before.dy + 40, 0.5));

    // Dragging far out of bounds keeps the title bar reachable.
    await tester.drag(find.byKey(const ValueKey('popout-drag-handle')),
        const Offset(-5000, -5000));
    await tester.pumpAndSettle();

    final clamped = tester.getTopLeft(window);
    final size = tester.getSize(window);
    expect(clamped.dx, greaterThanOrEqualTo(-(size.width - 80)));
    expect(clamped.dy, 0);
    expect(clamped.dx + size.width, greaterThanOrEqualTo(80));
  });

  testWidgets('dragging the corner resizes and honours the minimum size',
      (tester) async {
    await pumpApp(tester);
    await tester.tap(popoutButton());
    await tester.pumpAndSettle();

    final window = find.byType(PopoutChatWindow);
    final before = tester.getSize(window);

    await tester.drag(find.byKey(const ValueKey('popout-resize-se')),
        const Offset(80, 60));
    await tester.pumpAndSettle();

    final after = tester.getSize(window);
    expect(after.width, closeTo(before.width + 80, 0.5));
    expect(after.height, closeTo(before.height + 60, 0.5));

    await tester.drag(find.byKey(const ValueKey('popout-resize-se')),
        const Offset(-5000, -5000));
    await tester.pumpAndSettle();

    expect(tester.getSize(window), kPopoutMinSize);
  });

  testWidgets('docking restores the side-by-side layout', (tester) async {
    await pumpApp(tester);

    await tester.tap(popoutButton());
    await tester.pumpAndSettle();
    await tester.tap(dockButton());
    await tester.pumpAndSettle();

    expect(floatingWindow(), findsNothing);
    expect(find.byType(PaneSplitter), findsOneWidget);
    expect(popoutButton(), findsOneWidget);
    // Conversation is intact.
    expect(find.text('No messages yet'), findsOneWidget);
  });
}