import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:document_editor/src/comments/comment_controller.dart';
import 'package:document_editor/src/comments/document_comment.dart';
import 'package:document_editor/src/documents/adapters/document_adapter.dart';
import 'package:document_editor/src/documents/document_format.dart';
import 'package:document_editor/src/documents/document_state.dart';
import 'package:document_editor/src/documents/edit_suggestions.dart';
import 'package:document_editor/src/ui/ai_edit_controls.dart';
import 'package:document_editor/src/ui/comment_overlay.dart';
import 'package:document_editor/src/ui/pane_placeholder.dart';
import 'package:document_editor/src/ui/settings/settings_screen.dart';
import 'package:document_editor/src/ui/table_embed_builder.dart';
import 'package:path/path.dart' as p;

/// Zoom levels (as multipliers of the editor's default text size) that the
/// document pane supports, from smallest to largest.
const List<double> kDocumentZoomLevels = <double>[
  0.25,
  0.5,
  0.75,
  0.8,
  0.9,
  1.0,
  1.25,
  1.5,
];

/// Formats [zoom] the way the toolbar shows it, e.g. `100%`.
String zoomLabel(double zoom) => '${(zoom * 100).round()}%';

/// Exposes the [DocumentState] to the widget subtree.
///
/// Deliberately a plain [InheritedWidget] (not an [InheritedNotifier]) so
/// that editor keystrokes do not rebuild the whole subtree; widgets that
/// need live updates wrap the relevant part in a [ListenableBuilder].
class DocumentScope extends InheritedWidget {
  const DocumentScope({
    super.key,
    required this.document,
    required super.child,
  });

  final DocumentState document;

  static DocumentState of(BuildContext context) =>
      (context
                  .getElementForInheritedWidgetOfExactType<DocumentScope>()
                  ?.widget as DocumentScope)
          .document;

  @override
  bool updateShouldNotify(DocumentScope oldWidget) =>
      document != oldWidget.document;
}

/// Exposes the [CommentController] to the widget subtree.
///
/// The app normally owns the controller (so the agent tools can resolve
/// comments); when no scope is present — e.g. in isolated widget tests —
/// [DocumentViewPane] creates and owns its own.
class CommentScope extends InheritedWidget {
  const CommentScope({super.key, required this.comments, required super.child});

  final CommentController comments;

  static CommentController of(BuildContext context) =>
      (context
                  .getElementForInheritedWidgetOfExactType<CommentScope>()
                  ?.widget as CommentScope)
          .comments;

  static CommentController? maybeOf(BuildContext context) {
    final scope = context
        .getElementForInheritedWidgetOfExactType<CommentScope>()
        ?.widget;
    return scope is CommentScope ? scope.comments : null;
  }

  @override
  bool updateShouldNotify(CommentScope oldWidget) => comments != oldWidget.comments;
}

/// Exposes the [EditSuggestionController] to the widget subtree.
///
/// See [CommentScope] for the ownership fallback.
class EditSuggestionScope extends InheritedWidget {
  const EditSuggestionScope({
    super.key,
    required this.suggestions,
    required super.child,
  });

  final EditSuggestionController suggestions;

  static EditSuggestionController of(BuildContext context) =>
      (context
                  .getElementForInheritedWidgetOfExactType<
                      EditSuggestionScope>()
                  ?.widget as EditSuggestionScope)
          .suggestions;

  static EditSuggestionController? maybeOf(BuildContext context) {
    final scope = context
        .getElementForInheritedWidgetOfExactType<EditSuggestionScope>()
        ?.widget;
    return scope is EditSuggestionScope ? scope.suggestions : null;
  }

  @override
  bool updateShouldNotify(EditSuggestionScope oldWidget) =>
      suggestions != oldWidget.suggestions;
}

/// The document viewer pane: an editing toolbar plus the text editor.
///
/// Hosts a [QuillEditor] bound to the [DocumentState]. When no file is
/// open a placeholder invites the user to open a `.txt` file.
class DocumentViewPane extends StatefulWidget {
  const DocumentViewPane({super.key});

  @override
  State<DocumentViewPane> createState() => _DocumentViewPaneState();
}

class _DocumentViewPaneState extends State<DocumentViewPane> {
  late final DocumentState _doc = DocumentScope.of(context);

  /// Shared with the agent tools when provided by the app; otherwise this
  /// pane owns them (isolated widget tests).
  late final CommentController _comments;
  late final EditSuggestionController _suggestions;
  bool _ownsComments = false;
  bool _ownsSuggestions = false;

  final GlobalKey<EditorState> _editorKey = GlobalKey<EditorState>();
  final FocusNode _editorFocus = FocusNode();
  final ScrollController _editorScroll = ScrollController();

  /// The selection the comment composer is open for, or null when closed.
  TextSelection? _pendingComment;
  String? _lastPath;

  /// Current zoom multiplier applied to the editor's text size.
  double _zoom = 1.0;

  int get _zoomIndex => kDocumentZoomLevels.indexOf(_zoom);

  void _setZoom(double zoom) {
    if (zoom == _zoom || !kDocumentZoomLevels.contains(zoom)) return;
    setState(() => _zoom = zoom);
  }

  /// Steps the zoom one level in [direction] (-1 out, +1 in), clamped to
  /// the supported range.
  void _stepZoom(int direction) {
    final index =
        (_zoomIndex + direction).clamp(0, kDocumentZoomLevels.length - 1);
    _setZoom(kDocumentZoomLevels[index]);
  }

  /// Whether a post-frame reposition of the overlays is already pending
  /// (see [_scheduleReposition]).
  bool _repositionScheduled = false;

  @override
  void initState() {
    super.initState();
    _lastPath = _doc.filePath;
    final scopedComments = CommentScope.maybeOf(context);
    if (scopedComments != null) {
      _comments = scopedComments;
    } else {
      _comments = CommentController(document: _doc);
      _ownsComments = true;
    }
    final scopedSuggestions = EditSuggestionScope.maybeOf(context);
    if (scopedSuggestions != null) {
      _suggestions = scopedSuggestions;
    } else {
      _suggestions = EditSuggestionController(_doc);
      _ownsSuggestions = true;
    }
    _doc.addListener(_handleDocumentChange);
  }

  @override
  void dispose() {
    _doc.removeListener(_handleDocumentChange);
    _editorFocus.dispose();
    _editorScroll.dispose();
    if (_ownsComments) _comments.dispose();
    if (_ownsSuggestions) _suggestions.dispose();
    super.dispose();
  }

  void _handleDocumentChange() {
    if (_doc.filePath == _lastPath) return;
    _lastPath = _doc.filePath;
    _nextSuggestionIndex = 0;
    // The selection the composer was anchored to no longer exists.
    if (_pendingComment != null) {
      setState(() => _pendingComment = null);
    }
  }

  /// Opens the floating comment composer for the current selection.
  ///
  /// A no-op when no document is open, the selection is collapsed, or a
  /// composer is already open.
  void _beginComment() {
    final selection = _doc.quill.selection;
    if (!_doc.hasDocument ||
        _pendingComment != null ||
        selection.isCollapsed ||
        selection.baseOffset < 0) {
      return;
    }
    setState(() => _pendingComment = selection);
  }

  void _submitComment(String text) {
    final selection = _pendingComment;
    if (selection == null) return;
    setState(() => _pendingComment = null);
    unawaited(_comments.addComment(
      start: selection.baseOffset,
      end: selection.extentOffset,
      text: text,
    ));
    _editorFocus.requestFocus();
  }

  void _cancelComment() {
    if (_pendingComment == null) return;
    setState(() => _pendingComment = null);
    _editorFocus.requestFocus();
  }

  /// The caret rectangle for [offset] in editor-viewport coordinates, or
  /// [Rect.zero] when the editor is not mounted yet.
  Rect _rectForOffset(int offset) {
    final editorState = _editorKey.currentState;
    if (editorState == null) return Rect.zero;
    final text = _doc.quill.document.toPlainText();
    if (text.isEmpty) return Rect.zero;
    final clamped = offset.clamp(0, text.length - 1);
    final Rect rect;
    try {
      rect = editorState.renderEditor
          .getLocalRectForCaret(TextPosition(offset: clamped));
    } on AssertionError {
      // The overlays are positioned during layout, i.e. before the editor
      // subtree has been laid out. When the document changed in the same
      // frame (e.g. the agent just proposed edits), the render tree still
      // holds the previous text and the anchor offset is not in any laid
      // out text node. Fall back to zero and reposition once the editor
      // has caught up.
      _scheduleReposition();
      return Rect.zero;
    }
    final scroll = _editorScroll.hasClients ? _editorScroll.offset : 0.0;
    return rect.shift(Offset(0, -scroll));
  }

  /// The document-space (unscrolled) top of the line containing [offset],
  /// or null when the editor cannot answer (not mounted yet).
  double? _contentTopForOffset(int offset) {
    final editorState = _editorKey.currentState;
    if (editorState == null) return null;
    final text = _doc.quill.document.toPlainText();
    if (text.isEmpty) return null;
    final clamped = offset.clamp(0, text.length - 1);
    try {
      // The caret rect is in the editor's content coordinates, so its top
      // is directly usable as a scroll offset.
      return editorState.renderEditor
          .getLocalRectForCaret(TextPosition(offset: clamped))
          .top;
    } on AssertionError {
      _scheduleReposition();
      return null;
    }
  }

  /// Which suggestion the next "Scroll to change" tap scrolls to.
  int _nextSuggestionIndex = 0;

  /// Scrolls the editor to the next pending AI suggestion, bringing its
  /// anchor to the top of the viewport. Each tap moves to the following
  /// suggestion; past the last one it wraps around to the first.
  void _scrollToNextSuggestion() {
    if (!_editorScroll.hasClients) return;
    final suggestions = _suggestions.suggestions;
    if (suggestions.isEmpty) return;
    final index = _nextSuggestionIndex % suggestions.length;
    _nextSuggestionIndex = index + 1;
    final suggestion = suggestions[index];
    // The start of the struck-through original; for appends, the start of
    // the proposed text.
    final anchor =
        suggestion.isAppend ? suggestion.newStart : suggestion.oldStart;
    final top = _contentTopForOffset(anchor);
    if (top == null) return;
    _editorScroll.animateTo(
      // A little breathing room above the change.
      (top - 16).clamp(0.0, _editorScroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  /// Recomputes the overlay positions after the current frame, when the
  /// editor's render tree is guaranteed to match the document.
  void _scheduleReposition() {
    if (_repositionScheduled) return;
    _repositionScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _repositionScheduled = false;
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final doc = _doc;

    return CallbackShortcuts(
      // Save and redo shortcuts that are not handled by the editor's own
      // shortcut map. B/I/U, select-all, copy and undo (Ctrl/Cmd+Z) are
      // provided by flutter_quill / Flutter's default shortcuts.
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true):
            () => doc.save(),
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
            () => doc.save(),
        const SingleActivator(
                LogicalKeyboardKey.keyZ, control: true, shift: true):
            () => doc.quill.redo(),
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
            () => doc.quill.redo(),
        // Alt (not Shift): Ctrl/Cmd+Shift+M is flutter_quill's unindent.
        const SingleActivator(
                LogicalKeyboardKey.keyM, control: true, alt: true):
            _beginComment,
        const SingleActivator(
                LogicalKeyboardKey.keyM, meta: true, alt: true):
            _beginComment,
        // Zoom shortcuts; the editor does not bind these itself. Note there
        // is deliberately no Ctrl/Cmd+0 reset: flutter_quill binds that
        // combination to the "normal text" header style and consumes it.
        const SingleActivator(LogicalKeyboardKey.minus, control: true):
            () => _stepZoom(-1),
        const SingleActivator(LogicalKeyboardKey.minus, meta: true):
            () => _stepZoom(-1),
        const SingleActivator(LogicalKeyboardKey.equal, control: true):
            () => _stepZoom(1),
        const SingleActivator(LogicalKeyboardKey.equal, meta: true):
            () => _stepZoom(1),
      },
      child: Column(
        children: [
          _DocumentToolbar(
            onAddComment: _beginComment,
            zoom: _zoom,
            onZoomChanged: _setZoom,
          ),
          Expanded(
            child: _DocumentBody(
              zoom: _zoom,
              editorKey: _editorKey,
              editorFocus: _editorFocus,
              editorScroll: _editorScroll,
              comments: _comments,
              suggestions: _suggestions,
              onScrollToNextChange: _scrollToNextSuggestion,
              pendingComment: _pendingComment,
              onSubmitComment: _submitComment,
              onCancelComment: _cancelComment,
              rectForOffset: _rectForOffset,
            ),
          ),
        ],
      ),
    );
  }
}

/// Toolbar with file actions and formatting controls.
///
/// Rebuilds on any document-state or editor change so button enabled/active
/// states stay in sync (dirty flag, selection styles, undo/redo history).
class _DocumentToolbar extends StatelessWidget {
  const _DocumentToolbar({
    required this.onAddComment,
    required this.zoom,
    required this.onZoomChanged,
  });

  /// Opens the comment composer for the current selection.
  final VoidCallback onAddComment;

  /// Current zoom multiplier applied to the editor's text size.
  final double zoom;

  /// Applies a supported zoom level from [kDocumentZoomLevels].
  final ValueChanged<double> onZoomChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final doc = DocumentScope.of(context);
    final quill = doc.quill;

    return Container(
      height: 48,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([doc, quill]),
        builder: (context, _) => Row(
          children: [
            _ToolbarButton(
              icon: Icons.folder_open,
              tooltip: 'Open .txt, .md or .docx file',
              onPressed: () => _pickFile(doc, context),
            ),
            const SizedBox(width: 12),
            _ToolbarButton(
              icon: Icons.format_bold,
              tooltip: 'Bold (Ctrl/Cmd+B)',
              active: _hasStyle(quill, Attribute.bold),
              onPressed: () => quill.formatSelection(Attribute.bold),
            ),
            _ToolbarButton(
              icon: Icons.format_italic,
              tooltip: 'Italic (Ctrl/Cmd+I)',
              active: _hasStyle(quill, Attribute.italic),
              onPressed: () => quill.formatSelection(Attribute.italic),
            ),
            _ToolbarButton(
              icon: Icons.format_underlined,
              tooltip: 'Underline (Ctrl/Cmd+U)',
              active: _hasStyle(quill, Attribute.underline),
              onPressed: () => quill.formatSelection(Attribute.underline),
            ),
            const SizedBox(width: 12),
            _ToolbarButton(
              icon: Icons.mode_comment_outlined,
              tooltip: 'Comment on selection (Ctrl/Cmd+Alt+M)',
              onPressed: doc.hasDocument && !quill.selection.isCollapsed
                  ? onAddComment
                  : null,
            ),
            const SizedBox(width: 12),
            _ToolbarButton(
              icon: Icons.undo,
              tooltip: 'Undo (Ctrl/Cmd+Z)',
              onPressed: quill.hasUndo ? quill.undo : null,
            ),
            _ToolbarButton(
              icon: Icons.redo,
              tooltip: 'Redo (Ctrl/Cmd+Shift+Z)',
              onPressed: quill.hasRedo ? quill.redo : null,
            ),
            const SizedBox(width: 12),
            // A single compact control (rather than zoom in/out buttons
            // plus a label) to keep the toolbar narrow enough for the
            // minimum document pane width.
            _ZoomMenu(zoom: zoom, onZoomChanged: onZoomChanged),
            const Spacer(),
            // Flexible (not Expanded) so short titles keep their intrinsic
            // width while long ones are constrained and elide instead of
            // overflowing the Row.
            if (doc.fileName != null)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    doc.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ),
            _ToolbarButton(
              icon: Icons.save_as_outlined,
              tooltip: 'Save as… (change format)',
              onPressed: doc.hasDocument ? () => _saveAs(doc, context) : null,
            ),
            _ToolbarButton(
              icon: Icons.save_outlined,
              tooltip: 'Save (Ctrl/Cmd+S)',
              onPressed: doc.dirty ? () => _save(doc) : null,
            ),
            _ToolbarButton(
              icon: Icons.settings_outlined,
              tooltip: 'Agent settings',
              onPressed: () => showSettingsDialog(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickFile(DocumentState doc, BuildContext context) async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['txt', 'md', 'markdown', 'docx'],
    );
    final path = files.isEmpty ? null : files.first.path;
    if (path == null || !context.mounted) return;
    try {
      await doc.openFile(path);
    } on FileSystemException catch (e) {
      doc.reportError('Could not open file: ${e.message}');
    } on IOException catch (e) {
      doc.reportError('Could not open file: $e');
    } on FormatException catch (e) {
      doc.reportError('Could not open file: ${e.message}');
    }
  }

  Future<void> _save(DocumentState doc) async {
    try {
      await doc.save();
    } on FileSystemException catch (e) {
      doc.reportError('Could not save file: ${e.message}');
    } on IOException catch (e) {
      doc.reportError('Could not save file: $e');
    } on FormatException catch (e) {
      doc.reportError('Could not save file: ${e.message}');
    }
  }

  Future<void> _saveAs(DocumentState doc, BuildContext context) async {
    DocumentFormat selected = doc.format;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: const Text('Save as…'),
            content: RadioGroup<DocumentFormat>(
              groupValue: selected,
              onChanged: (format) {
                if (format != null) {
                  setState(() => selected = format);
                }
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final format in DocumentFormat.values)
                    RadioListTile<DocumentFormat>(
                      value: format,
                      title: Text(
                        '${format.label} (.${format.fileExtension})',
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Save'),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !context.mounted) return;
    final format = selected;
    // Serialize in the target format; the picker dialog writes these bytes
    // to the location the user chooses.
    final bytes =
        DocumentAdapter.forFormat(format).serialize(doc.quill.document.toDelta());
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Save as ${format.label}',
      fileName:
          '${p.basenameWithoutExtension(doc.fileName ?? 'document')}.${format.fileExtension}',
      bytes: Uint8List.fromList(bytes),
    );
    if (uri == null || !context.mounted) return;
    try {
      await doc.saveAsWritten(uri.toFilePath(), format);
    } on FileSystemException catch (e) {
      doc.reportError('Could not save file: ${e.message}');
    } on IOException catch (e) {
      doc.reportError('Could not save file: $e');
    } on FormatException catch (e) {
      doc.reportError('Could not save file: ${e.message}');
    }
  }

  bool _hasStyle(QuillController quill, Attribute attribute) {
    return quill
        .getAllSelectionStyles()
        .any((style) => style.values.any((a) => a.key == attribute.key));
  }
}

/// Compact toolbar control showing the current zoom percentage; tapping it
/// opens a menu of the supported levels from [kDocumentZoomLevels].
class _ZoomMenu extends StatelessWidget {
  const _ZoomMenu({required this.zoom, required this.onZoomChanged});

  final double zoom;
  final ValueChanged<double> onZoomChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: 'Zoom (Ctrl/Cmd+= in, Ctrl/Cmd+- out)',
      // PopupMenuButton's InkWell needs a Material ancestor; the pane is
      // not always mounted under a Scaffold (isolated widget tests).
      child: Material(
        type: MaterialType.transparency,
        child: PopupMenuButton<double>(
          // Recreated when the zoom changes so the menu reflects the
          // current level (initialValue is only read on first build).
          key: ValueKey('zoom-menu-$zoom'),
          initialValue: zoom,
          onSelected: onZoomChanged,
          itemBuilder: (context) => [
            for (final level in kDocumentZoomLevels)
              PopupMenuItem<double>(
                value: level,
                child: Text(zoomLabel(level)),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  zoomLabel(zoom),
                  style: theme.textTheme.bodyMedium,
                ),
                const Icon(Icons.arrow_drop_down, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Body of the document pane: editor when a file is open, placeholder
/// otherwise. Overlays comment markers and the comment composer on top of
/// the editor.
class _DocumentBody extends StatefulWidget {
  const _DocumentBody({
    required this.zoom,
    required this.editorKey,
    required this.editorFocus,
    required this.editorScroll,
    required this.comments,
    required this.suggestions,
    required this.onScrollToNextChange,
    this.pendingComment,
    required this.onSubmitComment,
    required this.onCancelComment,
    required this.rectForOffset,
  });

  /// Zoom multiplier applied to the editor's text size (see
  /// [kDocumentZoomLevels]).
  final double zoom;

  final GlobalKey<EditorState> editorKey;
  final FocusNode editorFocus;
  final ScrollController editorScroll;

  /// Owns the comments of the open document.
  final CommentController comments;

  /// Owns the pending AI edit suggestions of the open document.
  final EditSuggestionController suggestions;

  /// Scrolls the editor to the next pending suggestion.
  final VoidCallback onScrollToNextChange;

  /// Selection the composer is open for, or null when it is closed.
  final TextSelection? pendingComment;

  final ValueChanged<String> onSubmitComment;
  final VoidCallback onCancelComment;

  /// Caret rectangle for a document offset, in editor-viewport coordinates.
  final Rect Function(int offset) rectForOffset;

  @override
  State<_DocumentBody> createState() => _DocumentBodyState();
}

class _DocumentBodyState extends State<_DocumentBody> {
  /// Width reserved for a marker at the end of a line.
  static const double _markerSize = 20;

  @override
  Widget build(BuildContext context) {
    final doc = DocumentScope.of(context);
    final quill = doc.quill;

    // Surface open/save errors as a transient snackbar.
    final error = doc.errorMessage;
    if (error != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(error)));
        doc.clearError();
      });
    }

    // Rebuild when the document, the editor, the comments, the suggestions
    // or the scroll position changes: markers track anchors and scroll
    // with the content.
    return ListenableBuilder(
      listenable: Listenable.merge(
          [doc, quill, widget.comments, widget.suggestions, widget.editorScroll]),
      builder: (context, _) {
        if (!doc.hasDocument) {
          return const PanePlaceholder(
            icon: Icons.description_outlined,
            label: 'No document open',
            hint: 'Open a .txt, .md or .docx file to start editing.',
          );
        }
        return Column(
          children: [
            if (widget.suggestions.hasSuggestions)
              _SuggestionBanner(
                count: widget.suggestions.suggestions.length,
                onAcceptAll: widget.suggestions.acceptAll,
                onScrollToNextChange: widget.onScrollToNextChange,
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final text = quill.document.toPlainText();
                  return Stack(
                    children: [
                      Positioned.fill(
                        // flutter_quill renders through MediaQuery's text
                        // scaler, so overriding it scales the document
                        // text (and its layout, caret and hit testing)
                        // without transforming the widget tree.
                        child: MediaQuery(
                          data: MediaQuery.of(context).copyWith(
                            textScaler: TextScaler.linear(widget.zoom),
                          ),
                          child: QuillEditor(
                            controller: quill,
                            focusNode: widget.editorFocus,
                            scrollController: widget.editorScroll,
                            config: QuillEditorConfig(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 12, 16, 16),
                              embedBuilders: const [TableEmbedBuilder()],
                              editorKey: widget.editorKey,
                              customStyleBuilder: (attribute) =>
                                  _suggestionStyle(attribute,
                                      Theme.of(context)),
                            ),
                          ),
                        ),
                      ),
                      for (final comment in widget.comments.comments)
                        _buildMarker(comment, text, constraints),
                      for (final suggestion in widget.suggestions.suggestions)
                        _buildSuggestionControls(
                            suggestion, text, constraints),
                      if (widget.pendingComment != null)
                        _buildComposer(constraints),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildMarker(
      DocumentComment comment, String text, BoxConstraints constraints) {
    final rect = widget.rectForOffset(comment.start);
    final left = (rect.right + 2)
        .clamp(0.0, max(0.0, constraints.maxWidth - _markerSize - 4))
        .toDouble();
    final top = (rect.top - 2)
        .clamp(0.0, max(0.0, constraints.maxHeight - _markerSize - 4))
        .toDouble();
    return Positioned(
      left: left,
      top: top,
      child: CommentMarker(
        comment: comment,
        documentText: text,
        onDelete: () => widget.comments.deleteComment(comment.id),
      ),
    );
  }

  /// Styles for the AI suggestion marker attributes in the editor:
  /// struck-through, dimmed original text and highlighted proposed text.
  static TextStyle _suggestionStyle(Attribute attribute, ThemeData theme) {
    switch (attribute.key) {
      case kAiDeleteKey:
        return TextStyle(
          decoration: TextDecoration.lineThrough,
          decorationColor: theme.colorScheme.error,
          color: theme.colorScheme.onSurfaceVariant,
        );
      case kAiInsertKey:
        return TextStyle(
          backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.14),
        );
      default:
        return const TextStyle();
    }
  }

  Widget _buildSuggestionControls(AiEditSuggestion suggestion, String text,
      BoxConstraints constraints) {
    // Anchor the controls just past the proposed text; for appends that is
    // the end of the inserted text, for replacements the end of the new
    // wording. Clamped into the viewport like comment markers.
    const controlsWidth = 76.0;
    const controlsHeight = 30.0;
    final anchorOffset = suggestion.newEnd > 0
        ? suggestion.newEnd - 1
        : suggestion.oldEnd - 1;
    final rect = widget.rectForOffset(anchorOffset.clamp(0, max(0, text.length - 1)));
    var left = (rect.right + 4)
        .clamp(0.0, max(0.0, constraints.maxWidth - controlsWidth - 4))
        .toDouble();
    var top = (rect.top - 4)
        .clamp(0.0, max(0.0, constraints.maxHeight - controlsHeight - 4))
        .toDouble();
    // Flip to the line above when the controls would cover the proposal.
    if (suggestion.newStart >= suggestion.oldEnd &&
        top + controlsHeight > rect.bottom) {
      top = (rect.top - controlsHeight - 2)
          .clamp(0.0, max(0.0, constraints.maxHeight - controlsHeight - 4))
          .toDouble();
    }
    return Positioned(
      left: left,
      top: top,
      child: AiEditControls(
        onAccept: () => widget.suggestions.accept(suggestion.id),
        onDeny: () => widget.suggestions.reject(suggestion.id),
      ),
    );
  }

  Widget _buildComposer(BoxConstraints constraints) {
    final selection = widget.pendingComment!;
    final text = DocumentScope.of(context).quill.document.toPlainText();
    final start = selection.baseOffset.clamp(0, text.length);
    final end = selection.extentOffset.clamp(start, text.length);
    final excerpt = text.substring(start, end).trim();

    // Position the composer just below the selection, clamped into the
    // viewport; flip above the selection when there is no room below.
    final anchor = widget.rectForOffset(selection.baseOffset);
    const composerWidth = 320.0;
    const estimatedHeight = 170.0;
    const gap = 6.0;
    var left = anchor.left;
    var top = anchor.bottom + gap;
    if (left + composerWidth > constraints.maxWidth - 8) {
      left = constraints.maxWidth - composerWidth - 8;
    }
    if (left < 8) left = 8;
    if (top + estimatedHeight > constraints.maxHeight) {
      top = anchor.top - estimatedHeight - gap;
      if (top < 0) top = 0;
    }

    return Positioned(
      left: left,
      top: top,
      child: CommentComposer(
        excerpt: excerpt.isEmpty ? null : excerpt,
        onSubmit: widget.onSubmitComment,
        onCancel: widget.onCancelComment,
      ),
    );
  }
}

/// Banner shown above the editor while AI edit suggestions are pending:
/// reports how many proposals the agent made and offers a single
/// "Accept all changes" action for sweeping edits.
class _SuggestionBanner extends StatelessWidget {
  const _SuggestionBanner({
    required this.count,
    required this.onAcceptAll,
    required this.onScrollToNextChange,
  });

  /// Number of pending suggestions.
  final int count;

  /// Accepts every pending suggestion at once.
  final VoidCallback onAcceptAll;

  /// Scrolls the editor to the next pending suggestion.
  final VoidCallback onScrollToNextChange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Icon(Icons.auto_awesome, size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                count == 1
                    ? 'The agent proposed 1 edit.'
                    : 'The agent proposed $count edits.',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              key: const ValueKey('scroll-to-change'),
              onPressed: onScrollToNextChange,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_downward, size: 16),
                  SizedBox(width: 4),
                  Text('Scroll to change'),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              key: const ValueKey('accept-all-suggestions'),
              onPressed: onAcceptAll,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: const Text('Accept all changes'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small square toolbar button with an optional "active" highlight.
class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(icon, color: active ? theme.colorScheme.primary : null),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}