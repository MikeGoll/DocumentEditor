import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:document_editor/src/ui/chat_layout_controller.dart';

/// A draggable split handle between two panes.
///
/// Presents a minimalist 1px divider centred in an [kPaneSplitterWidth] hit
/// area (a bare 1px divider is unusable as a mouse target). Highlights while
/// hovered or dragged, supports double-tap (e.g. to reset the width) and
/// left/right arrow keys (±16px) so the pane can be resized without a mouse.
class PaneSplitter extends StatefulWidget {
  const PaneSplitter({
    super.key,
    required this.onDrag,
    this.onDoubleTap,
    this.tooltip = 'Resize agent chat pane',
  });

  /// Called with the horizontal pointer delta while dragging. The caller
  /// decides how the delta maps to a size change.
  final void Function(double deltaX) onDrag;

  /// Optional double-tap action, e.g. reset to the default width.
  final VoidCallback? onDoubleTap;

  /// Tooltip / accessibility label.
  final String tooltip;

  @override
  State<PaneSplitter> createState() => _PaneSplitterState();
}

class _PaneSplitterState extends State<PaneSplitter> {
  bool _hovering = false;
  bool _dragging = false;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onDrag(16);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onDrag(-16);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final highlighted = _hovering || _dragging;
    final dividerColor = highlighted
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).dividerColor;

    return Tooltip(
      message: widget.tooltip,
      child: Focus(
        onKeyEvent: _handleKey,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hovering = true),
          onExit: (_) {
            if (_dragging) return;
            setState(() => _hovering = false);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // DragStartBehavior.down: report deltas from the pointer-down
            // position so the pane tracks the finger from the first pixel
            // (the default `start` swallows the initial slop distance).
            // Once the horizontal drag is won Flutter keeps routing pointer
            // events here, so the drag survives the cursor leaving the
            // (narrow) handle.
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: (_) => setState(() => _dragging = true),
            onHorizontalDragUpdate: (details) => widget.onDrag(details.delta.dx),
            onHorizontalDragEnd: (_) => setState(() {
              _dragging = false;
              _hovering = false;
            }),
            onDoubleTap: widget.onDoubleTap,
            child: Semantics(
              label: widget.tooltip,
              button: true,
              child: Container(
                width: kPaneSplitterWidth,
                alignment: Alignment.center,
                child: Center(
                  child: SizedBox(
                    width: 1,
                    // Stretch to the full available height without requiring
                    // tight cross-axis constraints from the parent.
                    height: double.infinity,
                    child: ColoredBox(color: dividerColor),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}