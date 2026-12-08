import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/core/models/scan_project.dart';

void main() {
  test('ScanProject round-trips to and from JSON', () {
    final now = DateTime.utc(2026, 11, 29, 2, 0, 0);
    final original = ScanProject(
      id: 'scan-1',
      title: 'Bangla Book',
      createdAt: now,
      updatedAt: now,
      ocrLanguage: 'ben+eng',
      pages: [
        ScanPage(
          id: 'page-1',
          pageIndex: 0,
          originalImagePath: '/tmp/orig.jpg',
          cropRect: NormalizedRect(left: 0.1, top: 0.2, width: 0.8, height: 0.6),
          blackouts: [
            BlackoutStroke(
              points: [Offset(0.2, 0.3), Offset(0.5, 0.3)],
              strokeWidth: 0.05,
            ),
          ],
          processedImagePath: '/tmp/proc.png',
          recognizedText: 'হ্যালো বিশ্ব',
        ),
      ],
    );

    final decoded = ScanProject.fromJson(original.toJson());
    expect(decoded.id, original.id);
    expect(decoded.title, original.title);
    expect(decoded.ocrLanguage, 'ben+eng');
    expect(decoded.pages.length, 1);

    final page = decoded.pages.first;
    expect(page.cropRect.left, 0.1);
    expect(page.cropRect.width, 0.8);
    expect(page.blackouts.length, 1);
    expect(page.blackouts.first.points.length, 2);
    expect(page.blackouts.first.strokeWidth, 0.05);
    expect(page.recognizedText, 'হ্যালো বিশ্ব');
    expect(page.layoutBlocks, isEmpty);
  });

  test('ScanPage round-trips LayoutBlock entries', () {
    final page = ScanPage(
      id: 'page-2',
      pageIndex: 0,
      originalImagePath: '/tmp/orig.jpg',
      layoutBlocks: const [
        LayoutBlock(
          type: 'header',
          readingOrder: 0,
          box: NormalizedRect(left: 0.1, top: 0.02, width: 0.8, height: 0.05),
          text: 'Chapter 1',
        ),
        LayoutBlock(
          type: 'table',
          readingOrder: 1,
          box: NormalizedRect(left: 0.1, top: 0.2, width: 0.8, height: 0.4),
          html: '<table><tr><td>50</td></tr></table>',
        ),
      ],
    );

    final decoded = ScanPage.fromJson(page.toJson());
    expect(decoded.layoutBlocks.length, 2);
    expect(decoded.layoutBlocks[0].isSkippableNoise, isTrue);
    expect(decoded.layoutBlocks[1].type, 'table');
    expect(decoded.layoutBlocks[1].html, '<table><tr><td>50</td></tr></table>');
    expect(decoded.layoutBlocks[1].isSkippableNoise, isFalse);
  });
}
