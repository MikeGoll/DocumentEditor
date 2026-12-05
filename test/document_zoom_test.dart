import 'dart:io';

import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/chat/chat_history_store.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/ui/document_view_pane.dart';
import 'package:document_editor/src/ui/main_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late DocumentState state;
  late ChatController chat;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('document_editor_zoom');
    state = DocumentState();
    chat = ChatController(
      document: state,
      store: ChatHistoryStore(baseDirectory: tempDir.path),
    );
  });

  tearDown(() {
    chat.dispose();
    state.dispose();
    tempDir.deleteSync(recursive: true);
  });

  String writeTemp(String name, String content) {
    final file = File('${tempDir.path}/$name')..writeAsStringSync(content);
    return file.path;
  }

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: DocumentScope(
          document: state,
          child: MainLayout(chat: chat),
        ),
      ),
    );
  }

  Future<void> openDocument(WidgetTester tester) async {
    await tester.runAsync(
        () => state.openFile(writeTemp('zoom.txt', 'hello document\n')));
    await tester.pump();
  }

  /// The zoom multiplier the editor's first line renders with.
  double editorScale(WidgetTester tester) {
    final scaler = tester
        .widget<RichText>(
          find
              .descendant(
                of: find.byType(QuillEditor),
                matching: find.byType(RichText),
              )
              .first,
        )
        .textScaler;
    return scaler.scale(1);
  }

  /// Presses Ctrl/Cmd+[key].
  Future<void> pressCtrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();
  }

  /// Gives the editor focus so keyboard shortcuts reach the pane.
  Future<void> focusEditor(WidgetTester tester) async {
    await tester.tap(find.byType(QuillEditor));
    await tester.pump();
  }

  testWidgets('defaults to 100% zoom', (tester) async {
    await pumpApp(tester);
    await openDocument(tester);

    expect(find.text('100%'), findsOneWidget);
    expect(editorScale(tester), 1.0);
  });

  testWidgets('zoom menu offers all supported levels and applies one',
      (tester) async {
    await pumpApp(tester);
    await openDocument(tester);

    await tester.tap(find.byTooltip('Zoom (Ctrl/Cmd+= in, Ctrl/Cmd+- out)'));
    await tester.pumpAndSettle();

    for (final level in kDocumentZoomLevels) {
      // The toolbar label duplicates the 100% menu entry.
      expect(find.text(zoomLabel(level)), findsWidgets);
    }

    await tester.tap(find.text('50%'));
    await tester.pumpAndSettle();

    expect(find.text('50%'), findsOneWidget,
        reason: 'toolbar shows the new level and the menu is closed');
    expect(editorScale(tester), closeTo(0.5, 0.001));
  });

  testWidgets('Ctrl/Cmd+= and Ctrl/Cmd+- step the zoom', (tester) async {
    await pumpApp(tester);
    await openDocument(tester);
    await focusEditor(tester);

    await pressCtrl(tester, LogicalKeyboardKey.equal);
    expect(find.text('125%'), findsOneWidget);
    expect(editorScale(tester), closeTo(1.25, 0.001));

    // Steps down through 100% to 90%.
    await pressCtrl(tester, LogicalKeyboardKey.minus);
    expect(find.text('100%'), findsOneWidget);
    await pressCtrl(tester, LogicalKeyboardKey.minus);
    expect(find.text('90%'), findsOneWidget);
    expect(editorScale(tester), closeTo(0.9, 0.001));
  });

  testWidgets('keyboard zoom clamps at the smallest and largest levels',
      (tester) async {
    await pumpApp(tester);
    await openDocument(tester);
    await focusEditor(tester);

    for (var i = 0; i < kDocumentZoomLevels.length + 2; i++) {
      await pressCtrl(tester, LogicalKeyboardKey.minus);
    }
    expect(find.text('25%'), findsOneWidget);
    expect(editorScale(tester), closeTo(0.25, 0.001));

    for (var i = 0; i < kDocumentZoomLevels.length + 2; i++) {
      await pressCtrl(tester, LogicalKeyboardKey.equal);
    }
    expect(find.text('150%'), findsOneWidget);
    expect(editorScale(tester), closeTo(1.5, 0.001));
  });
}
