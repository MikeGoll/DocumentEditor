import 'dart:math';
import 'dart:ui' show Offset, Size;

import 'package:flutter/foundation.dart';

/// Default width of the chat pane in the side-by-side layout.
const double kChatPaneDefaultWidth = 360;

/// Minimum width of the chat pane; below this the pane is unusable.
const double kChatPaneMinWidth = 280;

/// Minimum width of the document pane. The document toolbar (including the
/// zoom controls) needs roughly 520-560px before it overflows, so this
/// clamp protects it.
const double kDocumentPaneMinWidth = 560;

/// Hit area of the splitter between the two panes. The 1px divider visual
/// is drawn centred inside this width.
const double kPaneSplitterWidth = 8;

/// Smallest size the popped-out chat window may be resized to.
const Size kPopoutMinSize = Size(320, 360);

/// Size the popped-out chat window is created with.
const Size kPopoutDefaultSize = Size(420, 600);

/// Height of the popped-out window's drag title bar.
const double kPopoutTitleBarHeight = 40;

/// Owns the geometry/state of the agent chat pane: its docked width, whether
/// it is popped out into a floating window, and that window's position and
/// size.
///
/// Pure Dart + [ChangeNotifier] (no widgets), so it is unit-testable without
/// a widget tree. All mutators clamp their inputs and only notify listeners
/// when a value actually changes, keeping drag-driven rebuilds cheap.
class ChatLayoutController extends ChangeNotifier {
  ChatLayoutController({double chatPaneWidth = kChatPaneDefaultWidth})
      : _chatPaneWidth = chatPaneWidth;

  double _chatPaneWidth;
  bool _isDetached = false;
  Offset _detachedOffset = Offset.zero;
  Size _detachedSize = kPopoutDefaultSize;

  /// Current docked width of the chat pane (already clamped).
  double get chatPaneWidth => _chatPaneWidth;

  /// Whether the chat is popped out into a floating window.
  bool get isDetached => _isDetached;

  /// Top-left corner of the floating window.
  Offset get detachedOffset => _detachedOffset;

  /// Size of the floating window.
  Size get detachedSize => _detachedSize;

  /// Clamps [width] to the range allowed by [windowSize]: at least
  /// [kChatPaneMinWidth], never squeezing the document pane below
  /// [kDocumentPaneMinWidth].
  double clampChatPaneWidth(double width, Size windowSize) {
    final maxWidth = max(
      kChatPaneMinWidth,
      windowSize.width - kDocumentPaneMinWidth - kPaneSplitterWidth,
    );
    return width.clamp(kChatPaneMinWidth, maxWidth).toDouble();
  }

  /// Sets the docked chat pane width (clamped). No-op notify if unchanged.
  void setChatPaneWidth(double width, Size windowSize) {
    final next = clampChatPaneWidth(width, windowSize);
    if (next == _chatPaneWidth) return;
    _chatPaneWidth = next;
    notifyListeners();
  }

  /// Pops the chat out (seeding a centred default floating rect) or docks it
  /// again. Conversation state lives in the widget tree, not here.
  void toggleDetached(Size windowSize) {
    _isDetached = !_isDetached;
    if (_isDetached) {
      _detachedSize = Size(
        min(kPopoutDefaultSize.width, windowSize.width),
        min(kPopoutDefaultSize.height, windowSize.height),
      );
      _detachedOffset = Offset(
        max(0, (windowSize.width - _detachedSize.width) / 2),
        max(0, (windowSize.height - _detachedSize.height) / 2),
      );
    }
    notifyListeners();
  }

  /// Moves the floating window by [delta], clamped so at least the title bar
  /// stays inside [windowSize].
  void moveDetachedBy(Offset delta, Size windowSize) {
    final next = Offset(
      _clampDetachedX(_detachedOffset.dx + delta.dx, windowSize),
      _clampDetachedY(_detachedOffset.dy + delta.dy, windowSize),
    );
    if (next == _detachedOffset) return;
    _detachedOffset = next;
    notifyListeners();
  }

  /// Resizes the floating window by [delta], clamped to [kPopoutMinSize] and
  /// to [windowSize]. The offset is re-clamped so the title bar stays visible.
  void resizeDetachedBy(Offset delta, Size windowSize) {
    final width = min(
      windowSize.width,
      max(kPopoutMinSize.width, _detachedSize.width + delta.dx),
    );
    final height = min(
      windowSize.height,
      max(kPopoutMinSize.height, _detachedSize.height + delta.dy),
    );
    final nextSize = Size(width, height);
    final nextOffset = Offset(
      _clampDetachedX(_detachedOffset.dx, windowSize),
      _clampDetachedY(_detachedOffset.dy, windowSize),
    );
    if (nextSize == _detachedSize && nextOffset == _detachedOffset) return;
    _detachedSize = nextSize;
    _detachedOffset = nextOffset;
    notifyListeners();
  }

  /// Re-clamps the chat pane width and the floating rect after the OS window
  /// was resized, so nothing ends up off-screen or squeezed.
  ///
  /// Deliberately does **not** notify: callers invoke this during build
  /// (from a LayoutBuilder), where the surrounding rebuild already picks up
  /// the new values - notifying mid-build would be illegal, and deferring
  /// the clamp to a post-frame callback would render one bad frame.
  void clampAndApply(Size windowSize) {
    final width = clampChatPaneWidth(_chatPaneWidth, windowSize);
    _chatPaneWidth = width;
    if (_isDetached) {
      _detachedSize = Size(
        min(windowSize.width, max(kPopoutMinSize.width, _detachedSize.width)),
        min(windowSize.height, max(kPopoutMinSize.height, _detachedSize.height)),
      );
      _detachedOffset = Offset(
        _clampDetachedX(_detachedOffset.dx, windowSize),
        _clampDetachedY(_detachedOffset.dy, windowSize),
      );
    }
  }

  // Keep the left edge from leaving the window entirely (at least 80px of
  // the title bar must stay reachable).
  double _clampDetachedX(double x, Size windowSize) => x.clamp(
        -max(0.0, _detachedSize.width - 80),
        max(0.0, windowSize.width - 80),
      ).toDouble();

  // Keep the title bar below the window's top edge.
  double _clampDetachedY(double y, Size windowSize) =>
      y
          .clamp(0.0, max(0.0, windowSize.height - kPopoutTitleBarHeight))
          .toDouble();
}