import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/tools/supporting_files.dart';
import 'package:document_editor/src/ui/agent_chat_pane.dart';
import 'package:document_editor/src/ui/chat_layout_controller.dart';

/// A free-floating chat window shown when the chat pane is popped out of the
/// dock ([ChatLayoutController.isDetached]).
///
/// Rendered as a [Positioned] child of the [Stack] that wraps the Scaffold
/// body in `MainLayout`, so it floats above the document pane. It hosts the
/// very same [AgentChatPane] as the docked layout - driven by a shared
/// [GlobalKey] so draft text, scroll position and focus survive the move.
class PopoutChatWindow extends StatelessWidget {
  const PopoutChatWindow({
    super.key,
    required this.chat,
    required this.controller,
    required this.paneKey,
    required this.windowSize,
    required this.onDock,
    this.supportingFiles,
  });

  /// Chat state for the current document.
  final ChatController chat;

  /// Owns the floating window's position and size.
  final ChatLayoutController controller;

  /// The chat pane's global key, shared with the docked slot so its state is
  /// preserved across pop out / pop in. The two slots are mutually exclusive.
  final GlobalKey paneKey;

  /// Current size of the application window, used to clamp drag/resize.
  final Size windowSize;

  /// Returns the chat to the docked pane.
  final VoidCallback onDock;

  /// Files the user has attached for the agent, if attaching is enabled.
  final SupportingFiles? supportingFiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Positioned(
      left: controller.detachedOffset.dx,
      top: controller.detachedOffset.dy,
      width: controller.detachedSize.width,
      height: controller.detachedSize.height,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): onDock,
        },
        child: Material(
          elevation: 8,
          color: theme.colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: theme.dividerColor),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Column(
                children: [
                  _PopoutTitleBar(
                    controller: controller,
                    windowSize: windowSize,
                  ),
                  Expanded(
                    child: AgentChatPane(
                      key: paneKey,
                      chat: chat,
                      supportingFiles: supportingFiles,
                      onDock: onDock,
                    ),
                  ),
                ],
              ),
              Positioned(
                right: 0,
                top: _PopoutTitleBar.height,
                bottom: 0,
                width: 6,
                child: _ResizeGrip(
                  key: const ValueKey('popout-resize-e'),
                  cursor: SystemMouseCursors.resizeLeftRight,
                  onDrag: (delta) => controller.resizeDetachedBy(
                    Offset(delta.dx, 0),
                    windowSize,
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 6,
                child: _ResizeGrip(
                  key: const ValueKey('popout-resize-s'),
                  cursor: SystemMouseCursors.resizeUpDown,
                  onDrag: (delta) => controller.resizeDetachedBy(
                    Offset(0, delta.dy),
                    windowSize,
                  ),
                ),
              ),
              Positioned(
                right: 0,
                bottom: 0,
                width: 18,
                height: 18,
                child: _ResizeGrip(
                  key: const ValueKey('popout-resize-se'),
                  cursor: SystemMouseCursors.resizeUpRightDownLeft,
                  onDrag: (delta) =>
                      controller.resizeDetachedBy(delta, windowSize),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Draggable title bar of the floating window: drag anywhere to move it.
class _PopoutTitleBar extends StatelessWidget {
  const _PopoutTitleBar({
    required this.controller,
    required this.windowSize,
  });

  /// Height of the title bar; also used to offset the edge resize grips.
  static const double height = kPopoutTitleBarHeight;

  final ChatLayoutController controller;
  final Size windowSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      key: const ValueKey('popout-titlebar'),
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: MouseRegion(
        cursor: SystemMouseCursors.move,
        child: GestureDetector(
          key: const ValueKey('popout-drag-handle'),
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) =>
              controller.moveDetachedBy(details.delta, windowSize),
          child: Row(
            children: [
              Icon(Icons.drag_handle,
                  size: 16, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                'Agent Chat',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An edge/corner grip that resizes the floating window by dragging.
///
/// Must be placed as the child of a [Positioned] widget inside the window's
/// [Stack]; fills its allotted area and reports drags via [onDrag].
class _ResizeGrip extends StatelessWidget {
  const _ResizeGrip({
    super.key,
    required this.cursor,
    required this.onDrag,
  });

  final MouseCursor cursor;
  final void Function(Offset delta) onDrag;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: cursor,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (details) => onDrag(details.delta),
        child: const SizedBox.expand(),
      ),
    );
  }
}