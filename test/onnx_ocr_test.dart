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
    expect(result.layoutBlocks.length, 3);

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
    expect(body.text, 'First body line\nSecond body line');

    // Line outside every layout block becomes its own text block.
    final orphan = result.layoutBlocks[2];
    expect(orphan.type, 'text');
    expect(orphan.readingOrder, 2);
    expect(orphan.text, 'Orphan line');
  });
}
