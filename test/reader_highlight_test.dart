import 'package:flutter_test/flutter_test.dart';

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
}
