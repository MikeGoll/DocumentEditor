import 'dart:convert';

import 'package:flutter_quill/quill_delta.dart';
import 'package:markdown/markdown.dart' as md;

import '../document_format.dart';
import '../markdown_tables.dart';
import '../table.dart';
import 'delta_lines.dart';
import 'document_adapter.dart';

/// Markdown (`.md`) adapter.
///
/// Parsing is delegated to the `markdown` package (GitHub-flavored); the
/// result is flattened into Quill lines carrying the inline attributes
/// bold, italic, underline and strike, and the block attributes header,
/// list (bullet/ordered), blockquote and code block.
///
/// Serialization emits a safe Markdown subset. Text is escaped so that
/// round-trips (md -> delta -> md) are stable:
///  - Markdown special characters are backslash-escaped,
///  - `&`, `<` and `>` are written as HTML entities,
///  - underline (not part of standard Markdown) uses the HTML `<u>` tag.
class MarkdownAdapter implements DocumentAdapter {
  const MarkdownAdapter();

  @override
  final DocumentFormat format = DocumentFormat.markdown;

  static final md.Document _parser = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );

  /// Characters that are backslash-escaped in serialized text.
  static const String _backslashEscaped = r'\*_`[]()#!|~';

  @override
  Delta parse(List<int> bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final lines = <DeltaLine>[];
    for (final node in _parser.parse(text)) {
      _visitBlock(node, lines);
    }
    return linesToDelta(lines);
  }

  @override
  List<int> serialize(Delta delta) {
    final out = StringBuffer();
    var orderedCounter = 0;
    var inCodeFence = false;
    var lastWasTable = false;

    // A blank line separates a table from whatever follows it; without it
    // the next line would be absorbed into the table as a new row.
    void closeTableGap() {
      if (lastWasTable) {
        out.writeln();
        lastWasTable = false;
      }
    }

    for (final line in deltaToLines(delta)) {
      final table = line.table;
      if (table != null) {
        // An open code fence would swallow the table rows; close it first.
        if (inCodeFence) {
          out.writeln('```');
          inCodeFence = false;
        }
        // GitHub-flavored table. The first row becomes the header; cells
        // are flattened to a single line (GFM cells cannot span lines).
        out.writeln();
        for (var i = 0; i < table.rows.length; i++) {
          if (i == 1) {
            out.writeln('| ${List.filled(table.columnCount, '---').join(' | ')} |');
          }
          out.writeln('| ${_tableRow(table.rows[i]).join(' | ')} |');
        }
        lastWasTable = true;
        continue;
      }
      if (line.block['code-block'] == true) {
        if (!inCodeFence) {
          closeTableGap();
          out.writeln('```');
          inCodeFence = true;
        }
        out.writeln(line.text);
        continue;
      }
      if (inCodeFence) {
        out.writeln('```');
        inCodeFence = false;
      }
      closeTableGap();
      orderedCounter = 0;

      final content = _inline(line.runs);
      final headerLevel = line.block['header'];
      final listType = line.block['list'];
      if (headerLevel is int && headerLevel >= 1 && headerLevel <= 6) {
        out.writeln('#' * headerLevel + (content.isEmpty ? '' : ' ') + content);
      } else if (listType == 'bullet') {
        out.writeln('- $content');
      } else if (listType == 'ordered') {
        out.writeln('${++orderedCounter}. $content');
      } else if (line.block['blockquote'] == true) {
        out.writeln('> $content');
      } else {
        out.writeln(_guardLineStart(content));
      }
    }
    if (inCodeFence) {
      out.writeln('```');
    }
    return utf8.encode(out.toString());
  }

  /// Renders one cell delta as inline Markdown: cell lines are joined
  /// with a space because GFM cells cannot contain line breaks. Header
  /// cells were stored with a bold attribute on parse, so [_inline] already
  /// re-emits the boldness.
  String _cell(Delta cell) {
    final lines = deltaToLines(cell);
    return lines.map(_inlineCell).join(' ');
  }

  String _inlineCell(DeltaLine line) {
    if (line.table != null) {
      // Nested tables: flatten to their plain text.
      return line.table!
          .rows
          .map((row) =>
              row.map((c) => c.toPlainText().replaceAll('\n', ' ')).join(' | '))
          .join(' ');
    }
    return _inline(line.runs);
  }

  /// Renders one table row as the list of its Markdown cell strings.
  List<String> _tableRow(List<Delta> row) {
    return [
      for (final cell in row) _cell(cell),
    ];
  }

  /// Renders the styled runs of a line as inline Markdown.
  String _inline(List<StyledText> runs) {
    final out = StringBuffer();
    for (final run in runs) {
      if (run.text.isEmpty) continue;
      var text = _escape(run.text);
      final attrs = run.attributes;
      final bold = attrs['bold'] == true;
      final italic = attrs['italic'] == true;
      final strike = attrs['strike'] == true;
      if (bold && italic) {
        text = '***$text***';
      } else if (bold) {
        text = '**$text**';
      } else if (italic) {
        text = '*$text*';
      }
      if (strike) {
        text = '~~$text~~';
      }
      if (attrs['underline'] == true) {
        text = '<u>$text</u>';
      }
      out.write(text);
    }
    return out.toString();
  }

  /// Escapes a run of text so that it parses back as the same literal text.
  String _escape(String text) {
    final out = StringBuffer();
    for (final char in text.split('')) {
      switch (char) {
        case '&':
          out.write('&amp;');
        case '<':
          out.write('&lt;');
        case '>':
          out.write('&gt;');
        default:
          if (_backslashEscaped.contains(char)) {
            out.write('\\');
          }
          out.write(char);
      }
    }
    return out.toString();
  }

  /// Protects a plain (unprefixed) line from being re-parsed as a list,
  /// blockquote or other block by escaping its leading marker character.
  String _guardLineStart(String content) {
    if (content.isEmpty) return content;
    final first = content[0];
    if (first == '-' || first == '+') {
      return '\\$content';
    }
    if (first == '>') {
      return '&gt;${content.substring(1)}';
    }
    // "1. text" / "1) text" would parse as an ordered list.
    final marker = RegExp(r'^\d{1,9}[.)] ').firstMatch(content);
    if (marker != null) {
      return '${content[0]}\\${content.substring(1)}';
    }
    return content;
  }

  /// Visits one top-level Markdown block and appends its lines.
  void _visitBlock(md.Node node, List<DeltaLine> lines) {
    if (node is! md.Element) return;
    switch (node.tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.parse(node.tag.substring(1));
        _appendLines(
          _inlineToRuns(node.children ?? const []),
          lines,
          block: {'header': level},
        );
      case 'p':
        _appendLines(_inlineToRuns(node.children ?? const []), lines);
      case 'ul':
        _appendListItems(node, lines, 'bullet');
      case 'ol':
        _appendListItems(node, lines, 'ordered');
      case 'blockquote':
        var handled = false;
        for (final child in node.children ?? const <md.Node>[]) {
          if (child is md.Element && child.tag == 'p') {
            // Use the nested paragraph content so quote lines keep their
            // inline formatting.
            _appendLines(
              _inlineToRuns(child.children ?? const []),
              lines,
              block: {'blockquote': true},
            );
            handled = true;
          }
        }
        if (!handled && node.textContent.isNotEmpty) {
          _appendLines(
            [StyledText(node.textContent)],
            lines,
            block: {'blockquote': true},
          );
        }
      case 'pre':
        final code = node.textContent;
        if (code.trim().isNotEmpty) {
          for (final codeLine in code.split('\n')) {
            if (codeLine.isEmpty && codeLine == code.split('\n').last) continue;
            lines.add(
              DeltaLine([StyledText(codeLine)], {'code-block': true}),
            );
          }
        }
      case 'table':
        // GFM tables parse to table > thead/tbody > tr > th/td.
        final table = tableDataFromElement(node);
        if (table != null) {
          lines.add(DeltaLine(const [], const {}, table));
        }
      case 'hr':
        // No Quill equivalent; skip.
      default:
        // Unknown blocks (tables, alerts, ...): keep their text.
        final children = node.children;
        if (children != null && children.isNotEmpty) {
          var visited = false;
          for (final child in children) {
            if (child is md.Element) {
              _visitBlock(child, lines);
              visited = true;
            }
          }
          if (!visited && node.textContent.isNotEmpty) {
            _appendLines([StyledText(node.textContent)], lines);
          }
        }
    }
  }

  void _appendListItems(md.Element list, List<DeltaLine> lines, String type) {
    final children = list.children;
    if (children == null) return;
    for (final child in children) {
      if (child is! md.Element || child.tag != 'li') continue;
      // Flatten the item (including nested lists) to its text.
      lines.add(DeltaLine([StyledText(child.textContent)], {'list': type}));
    }
  }

  /// Converts an inline node list into styled runs, tracking the HTML `<u>`
  /// markers that represent underline.
  List<StyledText> _inlineToRuns(List<md.Node> nodes) {
    return [
      for (final (text, attrs) in inlineRuns(nodes)) StyledText(text, attrs),
    ];
  }

  /// Splits runs on soft line breaks and appends one [DeltaLine] per line.
  void _appendLines(
    List<StyledText> runs,
    List<DeltaLine> lines, {
    Map<String, dynamic> block = const {},
  }) {
    var lineRuns = <StyledText>[];
    void closeLine() {
      lines.add(DeltaLine(List.unmodifiable(lineRuns), block));
      lineRuns = <StyledText>[];
    }

    for (final run in runs) {
      final parts = run.text.split('\n');
      for (var i = 0; i < parts.length; i++) {
        if (parts[i].isNotEmpty) {
          lineRuns.add(StyledText(parts[i], run.attributes));
        }
        if (i < parts.length - 1) closeLine();
      }
    }
    if (lineRuns.isNotEmpty) {
      closeLine();
    } else {
      lines.add(DeltaLine(const [], block));
    }
  }
}
