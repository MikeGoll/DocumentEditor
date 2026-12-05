import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:document_editor/src/chat/chat_controller.dart';
import 'package:document_editor/src/chat/chat_message.dart';
import 'package:document_editor/src/tools/supporting_files.dart';
import 'package:path/path.dart' as p;

/// The agent chat pane (right side of the app).
///
/// On wide windows this sits side-by-side with the document viewer. On
/// narrow windows it is shown as an overlay driven by [MainLayout] and an
/// [onClose] callback lets the user dismiss the overlay.
///
/// Messages are stored locally per document via [ChatController]. When an
/// agent responder is configured, replies stream in live and a progress
/// indicator is shown while the provider is responding. Actions the agent
/// takes with its tools appear as compact rows between messages.
///
/// When [supportingFiles] is given, a paperclip button lets the user attach
/// files the agent may read; attached files are listed as removable chips.
///
/// Message text is selectable (the transcript is wrapped in a
/// [SelectionArea]) and each bubble has a hover copy button.
class AgentChatPane extends StatefulWidget {
  const AgentChatPane({
    super.key,
    required this.chat,
    this.supportingFiles,
    this.onClose,
    this.onPopOut,
    this.onDock,
  });

  /// Chat state for the current document.
  final ChatController chat;

  /// Files the user has attached for the agent, if attaching is enabled.
  final SupportingFiles? supportingFiles;

  /// When non-null a close button is shown (overlay mode on narrow screens).
  final VoidCallback? onClose;

  /// When non-null a "pop out" button is shown in the header (docked mode).
  final VoidCallback? onPopOut;

  /// When non-null a "dock" button is shown in the header (popped-out mode).
  final VoidCallback? onDock;

  @override
  State<AgentChatPane> createState() => _AgentChatPaneState();
}

class _AgentChatPaneState extends State<AgentChatPane> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      children: [
        Container(
          height: 48,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: theme.dividerColor),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Agent Chat',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              if (widget.supportingFiles != null)
                IconButton(
                  onPressed: _attachFiles,
                  icon: const Icon(Icons.attach_file),
                  tooltip: 'Attach supporting files for the agent',
                  visualDensity: VisualDensity.compact,
                ),
              IconButton(
                onPressed: () => widget.chat.reset(),
                icon: const Icon(Icons.delete_sweep_outlined),
                tooltip: 'Reset chat',
                visualDensity: VisualDensity.compact,
              ),
              if (widget.onPopOut != null)
                IconButton(
                  key: const ValueKey('chat-popout'),
                  onPressed: widget.onPopOut,
                  icon: const Icon(Icons.open_in_new),
                  tooltip: 'Pop out chat',
                  visualDensity: VisualDensity.compact,
                ),
              if (widget.onDock != null)
                IconButton(
                  key: const ValueKey('chat-dock'),
                  onPressed: widget.onDock,
                  icon: const Icon(Icons.dock),
                  tooltip: 'Dock chat',
                  visualDensity: VisualDensity.compact,
                ),
              if (widget.onClose != null)
                IconButton(
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close),
                  tooltip: 'Close chat',
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
        ),
        if (widget.supportingFiles case final files?)
          _SupportingFilesBar(files: files),
        Expanded(
          child: ListenableBuilder(
            listenable: widget.chat,
            builder: (context, _) => Column(
              children: [
                // SelectionArea covers the transcript only: wrapping the
                // input field too would fight with the TextField's own
                // drag/selection gestures.
                Expanded(
                  child: SelectionArea(
                    child: widget.chat.messages.isEmpty
                        ? const _ChatEmptyState()
                        : _MessageList(messages: widget.chat.messages),
                  ),
                ),
                if (widget.chat.isResponding) const _RespondingIndicator(),
                _ChatInputBar(
                  chat: widget.chat,
                  responding: widget.chat.isResponding,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _attachFiles() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Attach supporting files',
    );
    final paths = [
      for (final file in files)
        if (file.path case final path?) path,
    ];
    if (paths.isNotEmpty) widget.supportingFiles?.addAll(paths);
  }
}

/// Removable chips for the attached supporting files (hidden when none).
class _SupportingFilesBar extends StatelessWidget {
  const _SupportingFilesBar({required this.files});

  final SupportingFiles files;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ListenableBuilder(
      listenable: files,
      builder: (context, _) {
        if (files.isEmpty) return const SizedBox.shrink();
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final path in files.paths)
                Tooltip(
                  message: path,
                  child: InputChip(
                    avatar: const Icon(Icons.description_outlined, size: 16),
                    label: Text(
                      p.basename(path),
                      overflow: TextOverflow.ellipsis,
                    ),
                    onDeleted: () => files.remove(path),
                    deleteButtonTooltipMessage: 'Remove',
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Placeholder shown when the conversation is empty.
class _ChatEmptyState extends StatelessWidget {
  const _ChatEmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.chat_bubble_outline,
                size: 40, color: theme.disabledColor),
            const SizedBox(height: 12),
            Text(
              'No messages yet',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Type a message below to ask the agent about the document.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.disabledColor),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small "agent is typing" row shown while a reply is streaming.
class _RespondingIndicator extends StatelessWidget {
  const _RespondingIndicator();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'Agent is responding…',
            style: theme.textTheme.labelSmall
                ?.copyWith(color: theme.disabledColor),
          ),
        ],
      ),
    );
  }
}

/// Scrollable list of chat bubbles, newest at the bottom.
///
/// Owns its [ScrollController] and auto-scrolls to the latest message
/// whenever new messages arrive.
class _MessageList extends StatefulWidget {
  const _MessageList({required this.messages});

  final List<ChatMessage> messages;

  @override
  State<_MessageList> createState() => _MessageListState();
}

class _MessageListState extends State<_MessageList> {
  final ScrollController _scroll = ScrollController();
  int _lastCount = -1;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Auto-scroll to the latest message when new ones arrive.
    if (widget.messages.length != _lastCount) {
      _lastCount = widget.messages.length;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }

    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.all(12),
      itemCount: widget.messages.length,
      itemBuilder: (context, index) =>
          _MessageBubble(message: widget.messages[index]),
    );
  }
}

/// A single message bubble: user messages align right in the primary color,
/// agent messages align left in a neutral surface.
class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    if (message.role == ChatRole.tool) return _ToolActivityRow(message: message);
    final isUser = message.role == ChatRole.user;

    return LayoutBuilder(
      // Bubble width is pane-relative, not window-relative: the pane can be
      // narrow (resizable) and popped out into a small floating window.
      builder: (context, constraints) => Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: _BubbleShell(
          isUser: isUser,
          maxWidth: min(constraints.maxWidth * 0.8, 560),
          message: message,
        ),
      ),
    );
  }
}

/// The visible bubble: message text, timestamp, and a copy button that
/// fades in on hover. User messages use the primary container color.
class _BubbleShell extends StatefulWidget {
  const _BubbleShell({
    required this.message,
    required this.isUser,
    required this.maxWidth,
  });

  final ChatMessage message;
  final bool isUser;

  /// Pane-relative maximum bubble width.
  final double maxWidth;

  @override
  State<_BubbleShell> createState() => _BubbleShellState();
}

class _BubbleShellState extends State<_BubbleShell> {
  bool _hovering = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.message.text));
  }

  String _formatTime(DateTime time) {
    final h = time.hour.toString().padLeft(2, '0');
    final m = time.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: widget.isUser
              ? scheme.primaryContainer
              : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.message.text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color:
                        widget.isUser ? scheme.onPrimaryContainer : null,
                  ),
                ),
                const SizedBox(height: 2),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    _formatTime(widget.message.timestamp),
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: theme.disabledColor),
                  ),
                ),
              ],
            ),
            Positioned(
              top: 0,
              right: 0,
              child: IgnorePointer(
                ignoring: !_hovering,
                child: Opacity(
                  opacity: _hovering ? 1 : 0,
                  child: IconButton(
                    key: const ValueKey('copy-message'),
                    onPressed: _copy,
                    icon: Icon(Icons.copy,
                        size: 14, color: theme.colorScheme.onSurfaceVariant),
                    tooltip: 'Copy message',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28),
                    style: IconButton.styleFrom(
                      backgroundColor: scheme.surface.withValues(alpha: 0.6),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A compact transcript row recording an action the agent took.
class _ToolActivityRow extends StatelessWidget {
  const _ToolActivityRow({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
      child: Row(
        children: [
          Icon(Icons.auto_fix_high, size: 14, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message.text,
              style: theme.textTheme.labelSmall?.copyWith(
                color: color,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom input row: a text field plus a send button.
///
/// Enter (or the send button) submits the message to [chat].
class _ChatInputBar extends StatefulWidget {
  const _ChatInputBar({required this.chat, required this.responding});

  final ChatController chat;

  /// Whether an agent reply is in flight; the send button is disabled.
  final bool responding;

  @override
  State<_ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<_ChatInputBar> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.responding) return;
    final text = _controller.text;
    if (text.trim().isEmpty) return;
    _controller.clear();
    widget.chat.send(text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('chat-input'),
              controller: _controller,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                hintText: 'Type a message…',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            key: const ValueKey('chat-send'),
            onPressed: widget.responding ? null : _submit,
            icon: const Icon(Icons.send),
            tooltip: widget.responding
                ? 'Wait for the agent to finish'
                : 'Send message',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
