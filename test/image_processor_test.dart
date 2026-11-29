import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:optilect/core/models/scan_project.dart';
import 'package:optilect/features/editor/data/image_processor.dart';

void main() {
  test('ImageProcessor crops and burns blackout strokes into pixels', () async {
    final tempDir = await Directory.systemTemp.createTemp('optilect_test_');
    try {
      final origPath = '${tempDir.path}/orig.png';
      final outPath = '${tempDir.path}/proc.png';

      // Create a 100x100 solid white image.
      final blank = img.Image(width: 100, height: 100);
      img.fill(blank, color: img.ColorRgb8(255, 255, 255));
      await File(origPath).writeAsBytes(img.encodePng(blank));

      final page = ScanPage(
        id: 'p1',
        pageIndex: 0,
        originalImagePath: origPath,
        cropRect: const NormalizedRect(
          left: 0.2,
          top: 0.2,
          width: 0.5,
          height: 0.5,
        ),
        blackouts: const [
          BlackoutStroke(
            points: [Offset(0.45, 0.45)],
            strokeWidth: 0.1,
          ),
        ],
      );

      await ImageProcessor.processPage(page: page, outputPath: outPath);

      final resultBytes = await File(outPath).readAsBytes();
      final result = img.decodeImage(resultBytes)!;

      // Cropped to 50% of 100x100 -> 50x50.
      expect(result.width, 50);
      expect(result.height, 50);

      // (0.45, 0.45) in original image maps to (25, 25) in cropped 50x50 image.
      final maskedPixel = result.getPixel(25, 25);
      expect(maskedPixel.r, 0);
      expect(maskedPixel.g, 0);
      expect(maskedPixel.b, 0);

      // Top-left of cropped region (0, 0) was not masked and remains white.
      final unmaskedPixel = result.getPixel(0, 0);
      expect(unmaskedPixel.r, 255);
      expect(unmaskedPixel.g, 255);
      expect(unmaskedPixel.b, 255);
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  test('ImageProcessor caps output resolution to maxOutputDimension', () async {
    final tempDir = await Directory.systemTemp.createTemp('optilect_cap_');
    try {
      final origPath = '${tempDir.path}/huge.png';
      final outPath = '${tempDir.path}/proc.png';

      final huge = img.Image(width: 3600, height: 2400);
      img.fill(huge, color: img.ColorRgb8(255, 255, 255));
      await File(origPath).writeAsBytes(img.encodePng(huge, level: 1));

      final page = ScanPage(
        id: 'p2',
        pageIndex: 0,
        originalImagePath: origPath,
        cropQuad: const CropQuad(
          topLeft: Offset(0.05, 0.05),
          topRight: Offset(0.95, 0.1),
          bottomRight: Offset(0.95, 0.95),
          bottomLeft: Offset(0.05, 0.9),
        ),
      );

      await ImageProcessor.processPage(page: page, outputPath: outPath);
      final result = img.decodeImage(await File(outPath).readAsBytes())!;
      expect(result.width, lessThanOrEqualTo(ImageProcessor.maxOutputDimension));
      expect(result.height, lessThanOrEqualTo(ImageProcessor.maxOutputDimension));
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}
