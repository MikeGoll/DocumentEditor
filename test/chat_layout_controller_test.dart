import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:document_editor/src/ui/chat_layout_controller.dart';

void main() {
  group('clampChatPaneWidth', () {
    late ChatLayoutController controller;

    setUp(() => controller = ChatLayoutController());

    test('returns the requested width when within range', () {
      const window = Size(1400, 900);
      // max = 1400 - kDocumentPaneMinWidth - kPaneSplitterWidth
      const maxWidth = 1400 - kDocumentPaneMinWidth - kPaneSplitterWidth;
      expect(controller.clampChatPaneWidth(400, window), 400);
      expect(controller.clampChatPaneWidth(maxWidth, window), maxWidth);
    });

    test('clamps to the window-derived maximum at 1024px', () {
      const window = Size(1024, 800);
      // max = 1024 - kDocumentPaneMinWidth - kPaneSplitterWidth
      const maxWidth = 1024 - kDocumentPaneMinWidth - kPaneSplitterWidth;
      expect(controller.clampChatPaneWidth(900, window), maxWidth);
    });

    test('returns the minimum at tiny window sizes', () {
      const window = Size(400, 800);
      expect(controller.clampChatPaneWidth(900, window), kChatPaneMinWidth);
      expect(controller.clampChatPaneWidth(10, window), kChatPaneMinWidth);
    });
  });

  group('setChatPaneWidth', () {
    test('stores the clamped width', () {
      final controller = ChatLayoutController();
      controller.setChatPaneWidth(500, const Size(1400, 900));
      expect(controller.chatPaneWidth, 500);
      controller.setChatPaneWidth(100, const Size(1400, 900));
      expect(controller.chatPaneWidth, kChatPaneMinWidth);
    });

    test('notifies listeners on change but not on no-ops', () {
      final controller = ChatLayoutController();
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.setChatPaneWidth(500, const Size(1400, 900));
      expect(notifications, 1);

      // Setting the same width again must not notify.
      controller.setChatPaneWidth(500, const Size(1400, 900));
      expect(notifications, 1);

      // A value that clamps to the current width must not notify either.
      controller.setChatPaneWidth(100, const Size(1400, 900));
      expect(controller.chatPaneWidth, kChatPaneMinWidth);
      controller.setChatPaneWidth(kChatPaneMinWidth, const Size(1400, 900));
      expect(notifications, 2);
    });
  });

  group('toggleDetached', () {
    test('flips the flag and seeds a centred default rect', () {
      final controller = ChatLayoutController();
      const window = Size(1400, 900);

      expect(controller.isDetached, isFalse);
      controller.toggleDetached(window);
      expect(controller.isDetached, isTrue);
      expect(controller.detachedSize, kPopoutDefaultSize);
      expect(
        controller.detachedOffset,
        Offset(
          (window.width - kPopoutDefaultSize.width) / 2,
          (window.height - kPopoutDefaultSize.height) / 2,
        ),
      );

      controller.toggleDetached(window);
      expect(controller.isDetached, isFalse);
    });

    test('shrinks the default rect to smaller windows', () {
      final controller = ChatLayoutController();
      controller.toggleDetached(const Size(400, 500));
      expect(controller.detachedSize, const Size(400, 500));
      expect(controller.detachedOffset, Offset.zero);
    });
  });

  group('moveDetachedBy', () {
    test('moves the window and clamps to the window bounds', () {
      final controller = ChatLayoutController();
      const window = Size(1400, 900);
      controller.toggleDetached(window);
      final start = controller.detachedOffset;

      controller.moveDetachedBy(const Offset(50, 20), window);
      expect(controller.detachedOffset, start + const Offset(50, 20));

      // Dragging far beyond the right edge keeps 80px of the title bar in.
      controller.moveDetachedBy(const Offset(5000, 5000), window);
      expect(controller.detachedOffset.dx, window.width - 80);
      expect(controller.detachedOffset.dy, window.height - kPopoutTitleBarHeight);

      // Dragging far left keeps the title bar reachable.
      controller.moveDetachedBy(const Offset(-5000, -5000), window);
      expect(
        controller.detachedOffset.dx,
        -(kPopoutDefaultSize.width - 80),
      );
      expect(controller.detachedOffset.dy, 0);
    });

    test('does not notify when clamped to the same position', () {
      final controller = ChatLayoutController();
      const window = Size(1400, 900);
      controller.toggleDetached(window);
      // First push the window into its top-left clamp corner.
      controller.moveDetachedBy(const Offset(-5000, -5000), window);
      var notifications = 0;
      controller.addListener(() => notifications++);

      // Dragging further into the same corner is already clamped -> no-op.
      controller.moveDetachedBy(const Offset(-5000, -5000), window);
      expect(notifications, 0);
    });
  });

  group('resizeDetachedBy', () {
    test('resizes and clamps to kPopoutMinSize and the window', () {
      final controller = ChatLayoutController();
      const window = Size(1400, 900);
      controller.toggleDetached(window);

      controller.resizeDetachedBy(const Offset(50, 40), window);
      expect(controller.detachedSize, kPopoutDefaultSize + const Offset(50, 40));

      controller.resizeDetachedBy(const Offset(-5000, -5000), window);
      expect(controller.detachedSize, kPopoutMinSize);

      controller.resizeDetachedBy(const Offset(5000, 5000), window);
      expect(controller.detachedSize, window);
    });
  });

  group('clampAndApply', () {
    test('re-clamps the pane width after the window shrinks', () {
      final controller = ChatLayoutController();
      controller.setChatPaneWidth(700, const Size(1400, 900));
      expect(controller.chatPaneWidth, 700);

      controller.clampAndApply(const Size(1100, 900));
      // max = 1100 - kDocumentPaneMinWidth - kPaneSplitterWidth
      expect(
          controller.chatPaneWidth,
          1100 - kDocumentPaneMinWidth - kPaneSplitterWidth);
    });

    test('re-clamps the floating rect after the window shrinks', () {
      final controller = ChatLayoutController();
      const window = Size(1400, 900);
      controller.toggleDetached(window);
      controller.moveDetachedBy(const Offset(800, 700), window);

      controller.clampAndApply(const Size(800, 600));
      expect(controller.detachedSize.width, lessThanOrEqualTo(800));
      expect(controller.detachedSize.height, lessThanOrEqualTo(600));
      expect(controller.detachedOffset.dy, lessThanOrEqualTo(600 - 40));
      expect(
        controller.detachedOffset.dx + controller.detachedSize.width,
        greaterThanOrEqualTo(80),
      );
    });

    test('does not notify when nothing changes', () {
      final controller = ChatLayoutController();
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.clampAndApply(const Size(1400, 900));
      expect(notifications, 0);
    });
  });
}