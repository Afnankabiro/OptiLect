import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/features/ocr/data/ocr_service.dart';

void main() {
  test('OcrTextPostProcessor unwraps lines, joins hyphens, and strips noise',
      () {
    const raw = 'First line-\nsecond part of word.\n'
        '|\n'
        'Continues   same\tparagraph.\n\n'
        'Second paragraph.\n'
        '•';

    final cleaned = OcrTextPostProcessor.clean(raw);
    expect(
      cleaned,
      'First linesecond part of word. Continues same paragraph.\n\n'
      'Second paragraph.',
    );
  });
}
