import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/features/ocr/data/ocr_service.dart';
import 'package:optilect/features/reader/presentation/reader_screen.dart';

void main() {
  test('OcrService.buildResultFromOnnxLines maps boxes and offsets', () {
    final result = OcrService.buildResultFromOnnxLines([
      {
        'text': 'প্রথম   লাইন',
        'left': 0.1,
        'top': 0.1,
        'right': 0.9,
        'bottom': 0.2,
      },
      {
        'text': 'Second line',
        'left': 0.1,
        'top': 0.3,
        'right': 0.8,
        'bottom': 0.4,
      },
    ]);

    expect(result.text, 'প্রথম লাইন\nSecond line');
    expect(result.lines.length, 2);
    expect(result.lines[0].box.width, closeTo(0.8, 0.001));

    final active = findActiveOcrLine(
      result.lines,
      result.lines[1].startOffset + 2,
    );
    expect(active?.text, 'Second line');

    // No layout model ran (no blockIndex sent by the native engine).
    expect(result.layoutBlocks, isEmpty);
  });

  test('OcrService.buildResultFromOnnxLines groups lines into layout blocks',
      () {
    final result = OcrService.buildResultFromOnnxLines([
      {
        'text': 'Grammar Textbook',
        'left': 0.3,
        'top': 0.01,
        'right': 0.7,
        'bottom': 0.05,
        'blockIndex': 0,
        'blockType': 'header',
        'blockLeft': 0.25,
        'blockTop': 0.0,
        'blockRight': 0.75,
        'blockBottom': 0.06,
      },
      {
        'text': 'First body line',
        'left': 0.05,
        'top': 0.10,
        'right': 0.45,
        'bottom': 0.16,
        'blockIndex': 1,
        'blockType': 'text',
        'blockLeft': 0.05,
        'blockTop': 0.08,
        'blockRight': 0.47,
        'blockBottom': 0.90,
      },
      {
        'text': 'Second body line',
        'left': 0.05,
        'top': 0.18,
        'right': 0.44,
        'bottom': 0.24,
        'blockIndex': 1,
        'blockType': 'text',
        'blockLeft': 0.05,
        'blockTop': 0.08,
        'blockRight': 0.47,
        'blockBottom': 0.90,
      },
      {
        'text': 'Orphan line',
        'left': 0.05,
        'top': 0.92,
        'right': 0.40,
        'bottom': 0.96,
        'blockIndex': -1,
      },
    ]);

    expect(result.lines.length, 4);
    // Orphan line joins its nearest block (body) instead of becoming a
    // singleton block at the end, so only the two real blocks remain.
    expect(result.layoutBlocks.length, 2);

    final header = result.layoutBlocks[0];
    expect(header.type, 'header');
    expect(header.isSkippableNoise, isTrue);
    expect(header.readingOrder, 0);
    expect(header.text, 'Grammar Textbook');
    expect(header.box.width, closeTo(0.5, 0.001));

    final body = result.layoutBlocks[1];
    expect(body.type, 'text');
    expect(body.isSkippableNoise, isFalse);
    expect(body.readingOrder, 1);
    expect(
      body.text,
      'First body line\nSecond body line\nOrphan line',
    );
  });

  test('interleaved detector lines are reordered by layout block', () {
    // Detector order interleaves two columns row-by-row; blockIndex tells
    // Dart the true column grouping (0 = left column, 1 = right column).
    Map<String, Object> line(
      String text,
      double left,
      double top,
      int blockIndex,
    ) =>
        {
          'text': text,
          'left': left,
          'top': top,
          'right': left + 0.4,
          'bottom': top + 0.04,
          'blockIndex': blockIndex.toDouble(),
          'blockType': 'text',
          'blockLeft': blockIndex == 0 ? 0.05 : 0.52,
          'blockTop': 0.08,
          'blockRight': blockIndex == 0 ? 0.47 : 0.95,
          'blockBottom': 0.90,
        };

    final result = OcrService.buildResultFromOnnxLines([
      line('Right one', 0.52, 0.10, 1),
      line('Left one', 0.05, 0.10, 0),
      line('Right two', 0.52, 0.18, 1),
      line('Left two', 0.05, 0.18, 0),
      {
        'text': 'Stray mark',
        'left': 0.48,
        'top': 0.93,
        'right': 0.52,
        'bottom': 0.96,
        'blockIndex': -1.0,
      },
    ]);

    // Text and lines come out column by column, offsets rebuilt to match.
    expect(
      result.text,
      'Left one\nLeft two\nRight one\nRight two\nStray mark',
    );
    expect(result.lines.length, 5);
    for (final l in result.lines) {
      expect(
        result.text.substring(l.startOffset, l.endOffset),
        l.text,
      );
    }

    // Stray orphan joins the nearest block (right column: center-x 0.50 is
    // closer to its x-range) at its vertical position, not a 3rd block.
    expect(result.layoutBlocks.length, 2);
    expect(result.layoutBlocks[0].readingOrder, 0);
    expect(result.layoutBlocks[0].text, 'Left one\nLeft two');
    expect(result.layoutBlocks[1].readingOrder, 1);
    expect(result.layoutBlocks[1].text, 'Right one\nRight two\nStray mark');
  });

  test('same-row detector fragments join with a space, not a newline', () {
    Map<String, Object> frag(String text, double left) => {
          'text': text,
          'left': left,
          'top': 0.10,
          'right': left + 0.18,
          'bottom': 0.14,
          'blockIndex': 0.0,
          'blockType': 'text',
          'blockLeft': 0.05,
          'blockTop': 0.08,
          'blockRight': 0.47,
          'blockBottom': 0.90,
        };

    final result = OcrService.buildResultFromOnnxLines([
      frag('Books are', 0.06),
      frag('completed without', 0.26),
      {
        'text': 'Next line',
        'left': 0.06,
        'top': 0.20,
        'right': 0.30,
        'bottom': 0.24,
        'blockIndex': 0.0,
        'blockType': 'text',
        'blockLeft': 0.05,
        'blockTop': 0.08,
        'blockRight': 0.47,
        'blockBottom': 0.90,
      },
    ]);

    expect(result.text, 'Books are completed without\nNext line');
    expect(result.layoutBlocks.single.text, result.text);
    for (final l in result.lines) {
      expect(result.text.substring(l.startOffset, l.endOffset), l.text);
    }
  });

  test('layout with no assigned lines keeps order and reports no blocks', () {
    final result = OcrService.buildResultFromOnnxLines([
      {
        'text': 'First',
        'left': 0.1,
        'top': 0.1,
        'right': 0.9,
        'bottom': 0.2,
        'blockIndex': -1.0,
      },
      {
        'text': 'Second',
        'left': 0.1,
        'top': 0.3,
        'right': 0.9,
        'bottom': 0.4,
        'blockIndex': -1.0,
      },
    ]);

    expect(result.text, 'First\nSecond');
    expect(result.layoutBlocks, isEmpty);
  });
}
