import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/core/models/scan_project.dart';
import 'package:optilect/features/reader/presentation/reader_screen.dart';

void main() {
  test('findActiveLineRange highlights English and Bangla sentences', () {
    const text = 'First sentence. দ্বিতীয় বাক্য। Third line\nFourth line';

    final r1 = findActiveLineRange(text, 4)!;
    expect(text.substring(r1.start, r1.end), 'First sentence.');

    final banglaStart = text.indexOf('দ্বিতীয়');
    final r2 = findActiveLineRange(text, banglaStart + 3)!;
    expect(text.substring(r2.start, r2.end), 'দ্বিতীয় বাক্য।');

    final thirdStart = text.indexOf('Third');
    final r3 = findActiveLineRange(text, thirdStart + 2)!;
    expect(text.substring(r3.start, r3.end), 'Third line');
  });

  test('layoutBlockRectsFor contains assigned DBNet line boxes', () {
    const size = Size(1000, 2000);
    OcrLine line(String text, double l, double t, double w, double h) =>
        OcrLine(
          text: text,
          startOffset: 0,
          endOffset: text.length,
          box: NormalizedRect(left: l, top: t, width: w, height: h),
        );

    // Left-column block; second line's DBNet box pokes 0.01 past the
    // block's right edge, so the drawn rect must grow to contain it.
    const block = LayoutBlock(
      type: 'text',
      readingOrder: 0,
      box: NormalizedRect(left: 0.05, top: 0.10, width: 0.42, height: 0.30),
      text: 'Left one\nLeft two',
    );
    // Orphan line stored as its own singleton block (box == line box).
    final orphanLine = line('Stray', 0.90, 0.90, 0.05, 0.03);
    const orphanBlock = LayoutBlock(
      type: 'text',
      readingOrder: 1,
      box: NormalizedRect(left: 0.90, top: 0.90, width: 0.05, height: 0.03),
      text: 'Stray',
    );

    final lines = [
      line('Left one', 0.06, 0.12, 0.40, 0.04),
      line('Left two', 0.06, 0.20, 0.42, 0.04), // right edge 0.48 > block 0.47
      orphanLine,
    ];

    final rects = layoutBlockRectsFor(
      blocks: const [block, orphanBlock],
      lines: lines,
      size: size,
    );

    // Only the real block is drawn; the orphan singleton is skipped.
    expect(rects.length, 1);
    final rect = rects.single;

    // Contains both assigned DBNet boxes (incl. their 2px painter inflate)
    // with margin on every side.
    for (final l in lines.take(2)) {
      final lb = lineBoundsPx(l, size);
      expect(rect.contains(lb.topLeft), isTrue, reason: l.text);
      expect(rect.contains(lb.bottomRight), isTrue, reason: l.text);
      expect(rect.left, lessThan(lb.left), reason: '${l.text} left margin');
      expect(rect.right, greaterThan(lb.right), reason: '${l.text} right');
      expect(rect.top, lessThan(lb.top), reason: '${l.text} top margin');
      expect(
        rect.bottom,
        greaterThan(lb.bottom),
        reason: '${l.text} bottom',
      );
    }
  });
}
