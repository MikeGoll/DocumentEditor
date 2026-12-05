import 'dart:math';

import 'package:flutter/material.dart';
import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/tools/supporting_files.dart';
import 'package:document_editor/src/ui/agent_chat_pane.dart';
import 'package:document_editor/src/ui/chat_layout_controller.dart';
import 'package:document_editor/src/ui/document_view_pane.dart';
import 'package:document_editor/src/ui/expand_chat_button.dart';
import 'package:document_editor/src/ui/pane_splitter.dart';
import 'package:document_editor/src/ui/popout_chat_window.dart';

/// Minimum window width at which both panes fit side-by-side.
const double kSideBySideMinWidth = 1024;

/// Preferred width of the chat pane in the side-by-side layout.
@Deprecated('Use kChatPaneDefaultWidth from chat_layout_controller.dart')
const double kChatPaneWidth = kChatPaneDefaultWidth;

/// Root layout for the app.
///
/// On wide windows (>= [kSideBySideMinWidth]) the document viewer and agent
/// chat sit side-by-side, separated by a draggable [PaneSplitter] whose chat
/// width is owned by a [ChatLayoutController]. On narrower windows the chat
/// pane collapses and a floating button appears that overlays the chat on
/// top of the document.
///
/// The chat can also be popped out of the dock into a floating
/// [PopoutChatWindow] above the document pane. A single [GlobalKey] on the
/// [AgentChatPane] is shared between the docked and floating slots (which
/// are mutually exclusive) so the conversation draft and scroll position
/// survive popping out and back in.
class MainLayout extends StatefulWidget {
  const MainLayout({super.key, required this.chat, this.supportingFiles});

  /// Chat state shared by both chat pane layouts.
  final ChatController chat;

  /// Files attached for the agent; enables the chat's attach button.
  final SupportingFiles? supportingFiles;

  @override
  State<MainLayout> createState() => _MainLayoutState();
}

class _MainLayoutState extends State<MainLayout> {
  bool _chatOverlayVisible = false;
  late final ChatLayoutController _chatLayout = ChatLayoutController();
  final GlobalKey _chatPaneKey = GlobalKey(debugLabel: 'AgentChatPane');

  @override
  void dispose() {
    _chatLayout.dispose();
    super.dispose();
  }

  void _showChatOverlay() {
    setState(() => _chatOverlayVisible = true);
  }

  void _hideChatOverlay() {
    setState(() => _chatOverlayVisible = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _chatLayout,
      builder: (context, _) => Scaffold(
        body: LayoutBuilder(
          builder: (context, constraints) {
            final size = Size(constraints.maxWidth, constraints.maxHeight);
            // Re-clamp after any OS window resize before building, so a
            // shrunken window never renders an overflow frame (the clamp is
            // silent; this LayoutBuilder rebuild already applies it).
            _chatLayout.clampAndApply(size);
            final isWide = constraints.maxWidth >= kSideBySideMinWidth;

            if (isWide) {
              return Stack(
                children: [
                  Row(
                    children: [
                      const Expanded(child: DocumentViewPane()),
                      if (!_chatLayout.isDetached) ...[
                        PaneSplitter(
                          onDrag: (dx) => _chatLayout.setChatPaneWidth(
                            _chatLayout.chatPaneWidth - dx,
                            size,
                          ),
                          onDoubleTap: () => _chatLayout.setChatPaneWidth(
                            kChatPaneDefaultWidth,
                            size,
                          ),
                        ),
                        SizedBox(
                          width: _chatLayout.chatPaneWidth,
                          child: _buildChatPane(onPopOut: () {
                            _chatLayout.toggleDetached(size);
                          }),
                        ),
                      ],
                    ],
                  ),
                  if (_chatLayout.isDetached)
                    PopoutChatWindow(
                      chat: widget.chat,
                      controller: _chatLayout,
                      paneKey: _chatPaneKey,
                      supportingFiles: widget.supportingFiles,
                      windowSize: size,
                      onDock: () => _chatLayout.toggleDetached(size),
                    ),
                ],
              );
            }

            // Narrow layout: document fills the screen, chat overlays it.
            return Stack(
              children: [
                const Positioned.fill(child: DocumentViewPane()),
                if (_chatOverlayVisible)
                  Positioned(
                    top: 12,
                    right: 12,
                    bottom: 12,
                    width:
                        min(_chatLayout.chatPaneWidth, constraints.maxWidth - 24),
                    child: _buildChatPane(onClose: _hideChatOverlay),
                  ),
                // Hidden (not just disabled) while the overlay is open: a
                // disabled button would still absorb taps aimed at the chat
                // input behind it.
                if (!_chatOverlayVisible)
                  Positioned(
                    bottom: 20,
                    right: 20,
                    child: ExpandChatButton(
                      onPressed: _showChatOverlay,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildChatPane({
    VoidCallback? onClose,
    VoidCallback? onPopOut,
  }) {
    return AgentChatPane(
      key: _chatPaneKey,
      chat: widget.chat,
      supportingFiles: widget.supportingFiles,
      onClose: onClose,
      onPopOut: onPopOut,
    );
  }
}