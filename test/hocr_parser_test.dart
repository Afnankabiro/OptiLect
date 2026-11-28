import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/features/ocr/data/ocr_service.dart';
import 'package:optilect/features/reader/presentation/reader_screen.dart';

void main() {
  test('HocrParser extracts line bounding boxes and offsets', () {
    const sampleHocr = '''
<div class='ocr_page' id='page_1' title='image "proc.png"; bbox 0 0 1000 500; ppageno 0'>
  <p class='ocr_par'>
    <span class='ocr_line' id='line_1_1' title='bbox 100 50 900 100; baseline 0 0'>
      <span class='ocrx_word' title='bbox 100 50 400 100'>প্রথম</span>
      <span class='ocrx_word' title='bbox 420 50 900 100'>লাইন</span>
    </span>
    <span class='ocr_line' id='line_1_2' title='bbox 100 150 800 200; baseline 0 0'>
      <span class='ocrx_word' title='bbox 100 150 800 200'>Second &amp; final</span>
    </span>
  </p>
</div>
''';

    final result = HocrParser.parse(sampleHocr);
    expect(result.text, 'প্রথম লাইন\nSecond & final');
    expect(result.lines.length, 2);

    final first = result.lines[0];
    expect(first.box.left, closeTo(0.1, 0.001));
    expect(first.box.top, closeTo(0.1, 0.001));
    expect(first.box.width, closeTo(0.8, 0.001));
    expect(first.box.height, closeTo(0.1, 0.001));

    final matched = findActiveOcrLine(result.lines, first.startOffset + 2);
    expect(matched?.text, 'প্রথম লাইন');
  });
}
