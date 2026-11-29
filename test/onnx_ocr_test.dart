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
  });
}
