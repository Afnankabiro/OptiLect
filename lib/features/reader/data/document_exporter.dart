import '../../../core/models/scan_project.dart';

enum DocumentExportFormat { markdown, html, plainText }

/// Exports a [ScanProject] (using structured [LayoutBlock]s when available,
/// falling back to [ScanPage.recognizedText]) to Markdown, HTML, or Plain Text.
class DocumentExporter {
  static String export(
    ScanProject project,
    DocumentExportFormat format, {
    bool skipNoise = true,
  }) {
    switch (format) {
      case DocumentExportFormat.markdown:
        return toMarkdown(project, skipNoise: skipNoise);
      case DocumentExportFormat.html:
        return toHtml(project, skipNoise: skipNoise);
      case DocumentExportFormat.plainText:
        return toPlainText(project, skipNoise: skipNoise);
    }
  }

  static String toPlainText(ScanProject project, {bool skipNoise = true}) {
    final pages = <String>[];
    for (final page in project.pages) {
      final text = pageSpeechText(page, skipNoise: skipNoise);
      if (text.isNotEmpty) pages.add(text);
    }
    return pages.join('\n\n');
  }

  /// Extracts clean reading text from [page], skipping noise blocks if requested.
  static String pageSpeechText(ScanPage page, {bool skipNoise = true}) {
    if (page.layoutBlocks.isEmpty) {
      return page.recognizedText.trim();
    }
    final sorted = [...page.layoutBlocks]
      ..sort((a, b) => a.readingOrder.compareTo(b.readingOrder));
    final parts = <String>[];
    for (final block in sorted) {
      if (skipNoise && block.isSkippableNoise) continue;
      final t = block.text.trim();
      if (t.isNotEmpty) parts.add(t);
    }
    return parts.isEmpty ? page.recognizedText.trim() : parts.join('\n\n');
  }

  static String toMarkdown(ScanProject project, {bool skipNoise = true}) {
    final buf = StringBuffer('# ${project.title}\n\n');
    for (var i = 0; i < project.pages.length; i++) {
      final page = project.pages[i];
      if (project.pages.length > 1) {
        buf.writeln('<!-- Page ${i + 1} -->');
      }
      if (page.layoutBlocks.isEmpty) {
        if (page.recognizedText.trim().isNotEmpty) {
          buf.writeln(page.recognizedText.trim());
          buf.writeln();
        }
        continue;
      }
      final sorted = [...page.layoutBlocks]
        ..sort((a, b) => a.readingOrder.compareTo(b.readingOrder));
      for (final block in sorted) {
        if (skipNoise && block.isSkippableNoise) continue;
        if (_isTitleType(block.type)) {
          buf.writeln('## ${block.text.trim()}\n');
        } else if (block.type == 'formula' &&
            block.latex != null &&
            block.latex!.trim().isNotEmpty) {
          buf.writeln('\$\$\n${block.latex!.trim()}\n\$\$\n');
        } else if (block.type == 'table' &&
            block.html != null &&
            block.html!.trim().isNotEmpty) {
          buf.writeln('${block.html!.trim()}\n');
        } else if (block.text.trim().isNotEmpty) {
          buf.writeln('${block.text.trim()}\n');
        }
      }
    }
    return buf.toString().trimRight();
  }

  static String toHtml(ScanProject project, {bool skipNoise = true}) {
    final buf = StringBuffer()
      ..writeln('<!DOCTYPE html>')
      ..writeln('<html><head><meta charset="utf-8">')
      ..writeln('<title>${_escapeHtml(project.title)}</title></head><body>')
      ..writeln('<h1>${_escapeHtml(project.title)}</h1>');

    for (var i = 0; i < project.pages.length; i++) {
      final page = project.pages[i];
      buf.writeln('<section data-page="${i + 1}">');
      if (page.layoutBlocks.isEmpty) {
        for (final para in page.recognizedText.trim().split('\n\n')) {
          if (para.trim().isNotEmpty) {
            buf.writeln('<p>${_escapeHtml(para.trim())}</p>');
          }
        }
      } else {
        final sorted = [...page.layoutBlocks]
          ..sort((a, b) => a.readingOrder.compareTo(b.readingOrder));
        for (final block in sorted) {
          if (skipNoise && block.isSkippableNoise) continue;
          if (_isTitleType(block.type)) {
            buf.writeln('<h2>${_escapeHtml(block.text.trim())}</h2>');
          } else if (block.type == 'table' &&
              block.html != null &&
              block.html!.trim().isNotEmpty) {
            buf.writeln(block.html!.trim());
          } else if (block.type == 'formula' &&
              block.latex != null &&
              block.latex!.trim().isNotEmpty) {
            buf.writeln('<pre class="math">${_escapeHtml(block.latex!.trim())}</pre>');
          } else if (block.text.trim().isNotEmpty) {
            buf.writeln('<p>${_escapeHtml(block.text.trim())}</p>');
          }
        }
      }
      buf.writeln('</section>');
    }
    buf.writeln('</body></html>');
    return buf.toString();
  }

  /// PP-DocLayout title classes (`doc_title`, `paragraph_title`); plain
  /// `title` is accepted for hand-built/legacy blocks.
  static bool _isTitleType(String type) =>
      type == 'title' || type == 'doc_title' || type == 'paragraph_title';

  static String _escapeHtml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}
