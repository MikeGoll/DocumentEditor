import 'package:flutter/material.dart';

/// Accept/Deny controls shown next to an AI edit suggestion in the document.
///
/// Rendered as a small floating pill (Material with a subtle border) so it
/// stays legible over text: a check button applies the suggestion, a cross
/// button denies it.
class AiEditControls extends StatelessWidget {
  const AiEditControls({
    super.key,
    required this.onAccept,
    required this.onDeny,
  });

  /// Keeps the new text and removes the struck-through original.
  final VoidCallback onAccept;

  /// Removes the proposed text and restores the original.
  final VoidCallback onDeny;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.dividerColor),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: 'Accept suggestion',
              child: IconButton(
                key: const ValueKey('accept-suggestion'),
                onPressed: onAccept,
                icon: Icon(
                  Icons.check_circle_outline,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
              ),
            ),
            const SizedBox(width: 2),
            Tooltip(
              message: 'Deny suggestion',
              child: IconButton(
                key: const ValueKey('deny-suggestion'),
                onPressed: onDeny,
                icon: Icon(
                  Icons.cancel_outlined,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}