import 'dart:io';

import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/chat/chat_history_store.dart';
import 'package:document_editor/src/comments/comment_store.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/ui/comment_overlay.dart';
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
    tempDir = Directory.systemTemp.createTempSync('comment_ui');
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

  Future<void> openDoc(WidgetTester tester, String path) async {
    await tester.runAsync(() => state.openFile(path));
    await tester.pump();
  }

  /// Selects [base]..[extent] the way a user's drag would.
  Future<void> select(WidgetTester tester, int base, int extent) async {
    state.quill.updateSelection(
      TextSelection(baseOffset: base, extentOffset: extent),
      ChangeSource.local,
    );
    await tester.pump();
  }

  /// Waits (in the real event loop) until the sidecar exists and contains
  /// [content].
  Future<void> awaitSidecar(WidgetTester tester, String path,
      {String? content}) async {
    final sidecar = File('$path${CommentStore.suffix}');
    await tester.runAsync(() async {
      for (var i = 0; i < 200; i++) {
        if (sidecar.existsSync() &&
            (content == null ||
                sidecar.readAsStringSync().contains(content))) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
  }

  /// Lets pending background loads (real file I/O) finish and rebuilds.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
  }

  Future<void> createComment(
      WidgetTester tester, String text) async {
    await tester.tap(find.byIcon(Icons.mode_comment_outlined));
    await tester.pump();
    expect(find.byType(CommentComposer), findsOneWidget);
    // Scope to the composer: the chat pane has a TextField of its own.
    await tester.enterText(
      find.descendant(
        of: find.byType(CommentComposer),
        matching: find.byType(TextField),
      ),
      text,
    );
    // Submit inside runAsync: the comment save performs real file I/O, and
    // real I/O only completes when dispatched from the real event loop.
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Comment'));
      await tester.pump();
    });
    expect(find.byType(CommentComposer), findsNothing);
  }

  testWidgets('comment button is disabled without a selection',
      (tester) async {
    await pumpApp(tester);
    await openDoc(tester, writeTemp('plain.txt', 'hello world\n'));

    expect(
      tester.widget<IconButton>(find.ancestor(
        of: find.byIcon(Icons.mode_comment_outlined),
        matching: find.byType(IconButton),
      )).onPressed,
      isNull,
      reason: 'no selection yet',
    );

    await select(tester, 0, 5);
    expect(
      tester.widget<IconButton>(find.ancestor(
        of: find.byIcon(Icons.mode_comment_outlined),
        matching: find.byType(IconButton),
      )).onPressed,
      isNotNull,
    );
  });

  testWidgets('creates a comment via the toolbar button and shows the marker',
      (tester) async {
    await pumpApp(tester);
    final path = writeTemp('button.txt', 'the quick brown fox\n');
    await openDoc(tester, path);
    await select(tester, 4, 9); // "quick"

    await createComment(tester, 'nice word');

    // The annotation icon appears and its tooltip quotes the selection.
    expect(find.byIcon(Icons.comment), findsOneWidget);
    expect(find.text('nice word'), findsNothing,
        reason: 'comment body is not shown inline, only in tooltip/dialog');

    // The comment is persisted to the sidecar.
    await awaitSidecar(tester, path);
    final sidecar = File('$path${CommentStore.suffix}').readAsStringSync();
    expect(sidecar, contains('nice word'));
    expect(sidecar, contains('"start": 4'));
    expect(sidecar, contains('"end": 9'));
  });

  testWidgets('creates a comment via the Ctrl+Alt+M shortcut',
      (tester) async {
    await pumpApp(tester);
    await openDoc(tester, writeTemp('shortcut.txt', 'alpha beta\n'));

    // Give the editor focus so the shortcut layer receives keys.
    await tester.tap(find.byType(QuillEditor));
    await tester.pump();
    await select(tester, 0, 5); // "alpha"

    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.alt);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.alt);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pump();

    expect(find.byType(CommentComposer), findsOneWidget);

    await createComment(tester, 'from shortcut');
    expect(find.byIcon(Icons.comment), findsOneWidget);
  });

  testWidgets('cancel closes the composer without adding a comment',
      (tester) async {
    await pumpApp(tester);
    await openDoc(tester, writeTemp('cancel.txt', 'keep or drop\n'));
    await select(tester, 0, 4);

    await tester.tap(find.byIcon(Icons.mode_comment_outlined));
    await tester.pump();
    expect(find.byType(CommentComposer), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump();

    expect(find.byType(CommentComposer), findsNothing);
    expect(find.byIcon(Icons.comment), findsNothing);
    expect(
      File('${tempDir.path}/cancel.txt${CommentStore.suffix}').existsSync(),
      isFalse,
    );
  });

  testWidgets('supports multiple comments and deletes one', (tester) async {
    await pumpApp(tester);
    final path = writeTemp('multi.txt', 'one two three\n');
    await openDoc(tester, path);

    await select(tester, 0, 3); // "one"
    await createComment(tester, 'first comment');
    await awaitSidecar(tester, path);
    await select(tester, 4, 7); // "two"
    await createComment(tester, 'second comment');
    expect(find.byIcon(Icons.comment), findsNWidgets(2));
    // Wait until the second comment is on disk before deleting.
    await awaitSidecar(tester, path, content: 'second comment');

    // Delete the first comment through its details dialog. The delete
    // persists through real file I/O, so pump inside a real-loop window
    // until the sidecar is rewritten.
    await tester.tap(find.byIcon(Icons.comment).first);
    await tester.pump();
    expect(find.text('Delete'), findsOneWidget);
    final sidecar = File('$path${CommentStore.suffix}');
    final before = sidecar.readAsStringSync();
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      for (var i = 0; i < 200 && sidecar.readAsStringSync() == before; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });

    expect(find.byIcon(Icons.comment), findsOneWidget);
    final updated = sidecar.readAsStringSync();
    expect(updated, isNot(before));
    expect(updated, isNot(contains('first comment')));
    expect(updated, contains('second comment'));
  });

  testWidgets('comments reappear when the document is reopened',
      (tester) async {
    final path = writeTemp('reopen.txt', 'remember me\n');
    await pumpApp(tester);
    await openDoc(tester, path);
    await select(tester, 0, 7); // "remember"
    await createComment(tester, 'persisted comment');
    expect(find.byIcon(Icons.comment), findsOneWidget);
    await awaitSidecar(tester, path);

    // Switch to another document (comments are per document), then back.
    await openDoc(tester, writeTemp('other.txt', 'different file\n'));
    await settle(tester);
    expect(find.byIcon(Icons.comment), findsNothing);

    await openDoc(tester, path);
    await settle(tester);
    expect(find.byIcon(Icons.comment), findsOneWidget,
        reason: 'comments load back from the sidecar');
  });
}