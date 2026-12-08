import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/core/models/scan_project.dart';
import 'package:optilect/core/services/tts_service.dart';
import 'package:optilect/features/reader/data/document_exporter.dart';

void main() {
  test('TtsService.localeForOcrLanguage maps supported OCR languages', () {
    expect(TtsService.localeForOcrLanguage('ben+eng'), 'bn-BD');
    expect(TtsService.localeForOcrLanguage('hin'), 'hi-IN');
    expect(TtsService.localeForOcrLanguage('ara'), 'ar-SA');
    expect(TtsService.localeForOcrLanguage('urd'), 'ur-PK');
    expect(TtsService.localeForOcrLanguage('fra'), 'fr-FR');
  });

  test('DocumentExporter exports Markdown, HTML, and Plain Text with noise skip',
      () {
    final now = DateTime.utc(2026, 12, 8);
    final project = ScanProject(
      id: 'p1',
      title: 'Physics Notes',
      createdAt: now,
      updatedAt: now,
      ocrLanguage: 'eng',
      pages: [
        ScanPage(
          id: 'pg1',
          pageIndex: 0,
          originalImagePath: '/tmp/a.jpg',
          recognizedText: 'Header\nChapter 1\nBody text\n1',
          layoutBlocks: const [
            LayoutBlock(
              type: 'header',
              readingOrder: 0,
              box: NormalizedRect(left: 0, top: 0, width: 1, height: 0.05),
              text: 'Header',
            ),
            LayoutBlock(
              type: 'title',
              readingOrder: 1,
              box: NormalizedRect(left: 0, top: 0.1, width: 1, height: 0.1),
              text: 'Chapter 1',
            ),
            LayoutBlock(
              type: 'table',
              readingOrder: 2,
              box: NormalizedRect(left: 0, top: 0.3, width: 1, height: 0.3),
              text: '50',
              html: '<table><tr><td>50</td></tr></table>',
            ),
            LayoutBlock(
              type: 'formula',
              readingOrder: 3,
              box: NormalizedRect(left: 0, top: 0.7, width: 1, height: 0.1),
              text: 'E = mc^2',
              latex: 'E = mc^2',
            ),
            LayoutBlock(
              type: 'page_number',
              readingOrder: 4,
              box: NormalizedRect(left: 0.4, top: 0.95, width: 0.2, height: 0.04),
              text: '1',
            ),
          ],
        ),
      ],
    );

    final md = DocumentExporter.toMarkdown(project, skipNoise: true);
    expect(md, contains('# Physics Notes'));
    expect(md, contains('## Chapter 1'));
    expect(md, contains('<table><tr><td>50</td></tr></table>'));
    expect(md, contains('E = mc^2'));
    expect(md, isNot(contains('Header')));

    final html = DocumentExporter.toHtml(project, skipNoise: true);
    expect(html, contains('<h2>Chapter 1</h2>'));
    expect(html, contains('<pre class="math">E = mc^2</pre>'));

    final speech = DocumentExporter.pageSpeechText(project.pages.first);
    expect(speech, isNot(contains('Header')));
    expect(speech, contains('Chapter 1'));
  });
}
