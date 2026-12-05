import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/chat/chat_history_store.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/ui/document_view_pane.dart';
import 'package:document_editor/src/ui/main_layout.dart';

/// Tests for selectable / copyable chat message text.
void main() {
  late Directory tempDir;
  late DocumentState state;
  late ChatController chat;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('chat_selection_test');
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

  testWidgets('the transcript is wrapped in a SelectionArea', (tester) async {
    await pumpApp(tester);
    expect(find.byType(SelectionArea), findsOneWidget);
  });

  testWidgets('the copy button puts the message text on the clipboard',
      (tester) async {
    // flutter_test has no built-in clipboard mock, so capture the platform
    // channel calls ourselves.
    final clipboard = StringBuffer();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          clipboard
            ..clear()
            ..write(call.arguments['text'] as String);
        case 'Clipboard.getData':
          return <String, String>{'text': clipboard.toString()};
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await pumpApp(tester);
    await sendMessage(tester, 'copy me please');

    // Hover over the bubble so the copy button becomes interactive.
    final gesture = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse);
    await gesture.addPointer();
    await gesture.moveTo(tester.getCenter(find.text('copy me please')));
    await tester.pump();

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('copy-message')));
      await tester.pump();
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      expect(data?.text, 'copy me please');
    });
  });

  testWidgets('the chat input field still works (not swallowed by '
      'SelectionArea)', (tester) async {
    await pumpApp(tester);

    // The input field is not inside the SelectionArea.
    final input = find.byKey(const ValueKey('chat-input'));
    expect(
      find.ancestor(of: input, matching: find.byType(SelectionArea)),
      findsNothing,
    );

    await sendMessage(tester, 'still works');
    expect(find.text('still works'), findsOneWidget);
  });

  testWidgets('a mouse drag across messages is selectable', (tester) async {
    await pumpApp(tester);
    await sendMessage(tester, 'first message');
    await sendMessage(tester, 'second message');

    // Simulate a drag across the transcript: it must not throw, and the
    // selection toolbar machinery inside SelectionArea takes over.
    final first = tester.getCenter(find.text('first message'));
    final second = tester.getCenter(find.text('second message'));
    final gesture =
        await tester.startGesture(first, kind: ui.PointerDeviceKind.mouse);
    await gesture.moveTo(second);
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}