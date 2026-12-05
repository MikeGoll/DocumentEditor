import 'package:flutter_quill/quill_delta.dart';
import 'package:markdown/markdown.dart' as md;

import 'table.dart';

/// One piece of text to insert into a Quill document: either literal text
/// or a parsed GFM table (see [splitGfmTables]).
sealed class InsertSegment {
  const InsertSegment();
}

/// Literal text to insert as-is.
final class TextSegment extends InsertSegment {
  const TextSegment(this.text);

  final String text;
}

/// A GitHub-flavored Markdown table to insert as a table block embed.
final class TableSegment extends InsertSegment {
  const TableSegment(this.table);

  final TableData table;
}

/// A GFM delimiter row: cells of one or more dashes, optionally wrapped in
/// colons (`---`, `:---:`, `| :- | -: |`).
final RegExp _delimiterLine = RegExp(
  r'^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$',
);

/// Splits [text] into plain-text and table segments.
///
/// Consecutive lines forming a GitHub-flavored Markdown table (a header row
/// with pipes, a delimiter row and any number of body rows with pipes) are
/// collected into a [TableSegment]; everything else stays a [TextSegment]
/// that reproduces the input byte for byte. Text that contains no table
/// yields a single [TextSegment] with the original text.
List<InsertSegment> splitGfmTables(String text) {
  if (!text.contains('|') || !text.contains('-')) {
    return [TextSegment(text)];
  }
  final lines = text.split('\n');
  final segments = <InsertSegment>[];
  final textBuffer = StringBuffer();

  void flushText() {
    if (textBuffer.isNotEmpty) {
      segments.add(TextSegment(textBuffer.toString()));
      textBuffer.clear();
    }
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final isTableStart = line.contains('|') &&
        i + 1 < lines.length &&
        lines[i + 1].trim().isNotEmpty &&
        _delimiterLine.hasMatch(lines[i + 1]);
    if (isTableStart) {
      var j = i + 2;
      while (j < lines.length &&
          lines[j].trim().isNotEmpty &&
          lines[j].contains('|')) {
        j++;
      }
      final table = parseGfmTable(lines.sublist(i, j).join('\n'));
      if (table != null) {
        flushText();
        segments.add(TableSegment(table));
        i = j;
        continue;
      }
      // Not a real table (e.g. column counts disagree): keep the lines.
    }
    textBuffer.write(line);
    if (i < lines.length - 1) textBuffer.write('\n');
    i++;
  }
  flushText();
  return segments;
}

/// Parses a block of GitHub-flavored Markdown table syntax into [TableData],
/// or returns null when the block does not parse as a table.
TableData? parseGfmTable(String block) {
  final parser = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  for (final node in parser.parse(block)) {
    if (node is md.Element && node.tag == 'table') {
      return tableDataFromElement(node);
    }
  }
  return null;
}

/// Converts a parsed `table` element (table > thead/tbody > tr > th/td) into
/// [TableData]. Header cells (`th`) are stored bold, matching how the format
/// adapters render tables. Returns null when the element has no rows.
TableData? tableDataFromElement(md.Element tableElement) {
  final rows = <List<Delta>>[];

  void collectRows(md.Element element) {
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is! md.Element) continue;
      if (child.tag == 'tr') {
        final cells = <Delta>[];
        for (final cellEl in child.children ?? const <md.Node>[]) {
          if (cellEl is! md.Element) continue;
          if (cellEl.tag != 'td' && cellEl.tag != 'th') continue;
          final isHeader = cellEl.tag == 'th';
          final cell = Delta();
          for (final run in inlineRuns(cellEl.children ?? const [])) {
            final attrs = isHeader
                ? {'bold': true, ...run.$2}
                : run.$2;
            cell.insert(run.$1, attrs.isEmpty ? null : attrs);
          }
          cells.add(cell);
        }
        if (cells.isNotEmpty) rows.add(cells);
      } else {
        collectRows(child);
      }
    }
  }

  collectRows(tableElement);
  return rows.isEmpty ? null : TableData(rows);
}

/// Collects the inline content of Markdown nodes as `(text, attributes)`
/// runs, tracking bold (`strong`), italic (`em`), strikethrough (`del`) and
/// underline (the HTML `<u>` markers the Markdown parser passes through).
List<(String, Map<String, dynamic>)> inlineRuns(List<md.Node> nodes) {
  final segments = <(String, Map<String, dynamic>)>[];
  void collect(List<md.Node> children, Map<String, dynamic> attrs) {
    for (final node in children) {
      if (node is md.Text) {
        segments.add((node.text, attrs));
      } else if (node is md.Element && node.children != null) {
        final childAttrs = Map<String, dynamic>.from(attrs);
        switch (node.tag) {
          case 'strong':
            childAttrs['bold'] = true;
          case 'em':
            childAttrs['italic'] = true;
          case 'del':
            childAttrs['strike'] = true;
        }
        collect(node.children!, childAttrs);
      }
    }
  }

  collect(nodes, const {});

  // Resolve `<u>` / `</u>` markers into underline attributes.
  final runs = <(String, Map<String, dynamic>)>[];
  var underline = false;
  void addRun(String text, Map<String, dynamic> attrs) {
    if (text.isEmpty) return;
    final merged = underline ? {...attrs, 'underline': true} : attrs;
    if (runs.isNotEmpty) {
      final last = runs.last;
      if (_sameAttrs(last.$2, merged)) {
        runs[runs.length - 1] = (last.$1 + text, merged);
        return;
      }
    }
    runs.add((text, merged));
  }

  for (final (text, attrs) in segments) {
    var rest = text;
    while (true) {
      final open = rest.indexOf('<u>');
      final close = rest.indexOf('</u>');
      if (close != -1 && (open == -1 || close < open)) {
        addRun(rest.substring(0, close), attrs);
        rest = rest.substring(close + 4);
        underline = false;
        continue;
      }
      if (open != -1) {
        addRun(rest.substring(0, open), attrs);
        rest = rest.substring(open + 3);
        underline = true;
        continue;
      }
      break;
    }
    addRun(rest, attrs);
  }
  return runs;
}

bool _sameAttrs(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (a.length != b.length) return false;
  for (final key in a.keys) {
    if (a[key] != b[key]) return false;
  }
  return true;
}