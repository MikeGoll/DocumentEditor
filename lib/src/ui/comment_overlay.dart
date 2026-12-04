import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../comments/document_comment.dart';

/// Floating comment input shown where a text selection was made.
///
/// Wraps itself in [CallbackShortcuts] so Ctrl/Cmd+Enter submits and Escape
/// cancels without leaving the keyboard. The text field is focused
/// immediately; the owner restores editor focus after [onSubmit]/[onCancel].
class CommentComposer extends StatefulWidget {
  const CommentComposer({
    super.key,
    required this.excerpt,
    required this.onSubmit,
    required this.onCancel,
  });

  /// The commented selection, shown as a quote above the input; may be null.
  final String? excerpt;

  /// Called with the typed comment when the user submits. Never called with
  /// blank text.
  final ValueChanged<String> onSubmit;

  /// Called when the user dismisses the composer without commenting.
  final VoidCallback onCancel;

  @override
  State<CommentComposer> createState() => _CommentComposerState();
}

class _CommentComposerState extends State<CommentComposer> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    widget.onSubmit(text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): _submit,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): _submit,
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
      },
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'New comment',
                  style: theme.textTheme.titleSmall,
                ),
                if (widget.excerpt != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '"${widget.excerpt}"',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: _text,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    hintText: 'Write a comment… (Ctrl/Cmd+Enter to post)',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: widget.onCancel,
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _submit,
                      child: const Text('Comment'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The small icon that marks a commented range in the document.
///
/// Hovering shows a tooltip with the comment; tapping opens a dialog with
/// the full comment and a delete action.
class CommentMarker extends StatelessWidget {
  const CommentMarker({
    super.key,
    required this.comment,
    required this.documentText,
    required this.onDelete,
  });

  final DocumentComment comment;

  /// The current document text, used to quote the commented range.
  final String documentText;

  /// Removes the comment (after confirmation in the details dialog).
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final excerpt = comment.excerptOf(documentText);
    return Tooltip(
      waitDuration: const Duration(milliseconds: 300),
      message: _tooltipText(excerpt),
      child: GestureDetector(
        onTap: () => _showDetails(context),
        child: Icon(
          Icons.comment,
          size: 20,
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }

  Future<void> _showDetails(BuildContext context) async {
    final theme = Theme.of(context);
    final excerpt = comment.excerptOf(documentText);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Comment'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (excerpt != null) ...[
              Text(
                '"${_oneLine(excerpt)}"',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Text(comment.text),
            const SizedBox(height: 8),
            Text(
              '${comment.author} · ${_formatTime(comment.createdAt)}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Close'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) onDelete();
  }

  String _tooltipText(String? excerpt) {
    final buffer = StringBuffer();
    if (excerpt != null) buffer.writeln('"${_oneLine(excerpt)}"');
    buffer.writeln(comment.text);
    buffer.write('${comment.author} · ${_formatTime(comment.createdAt)}');
    return buffer.toString();
  }

  static String _oneLine(String text) => text.replaceAll('\n', ' ');

  static String _formatTime(DateTime time) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}