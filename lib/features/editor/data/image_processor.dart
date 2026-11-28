import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../../../core/models/scan_project.dart';

class _ProcessRequest {
  const _ProcessRequest({
    required this.originalPath,
    required this.outputPath,
    required this.cropRect,
    required this.blackouts,
  });

  final String originalPath;
  final String outputPath;
  final NormalizedRect cropRect;
  final List<BlackoutStroke> blackouts;
}

/// Applies blackout redactions and cropping in a background isolate.
class ImageProcessor {
  static Future<String> processPage({
    required ScanPage page,
    required String outputPath,
  }) {
    return compute(
      _processInIsolate,
      _ProcessRequest(
        originalPath: page.originalImagePath,
        outputPath: outputPath,
        cropRect: page.cropRect,
        blackouts: page.blackouts,
      ),
    );
  }
}

Future<String> _processInIsolate(_ProcessRequest req) async {
  final bytes = await File(req.originalPath).readAsBytes();
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw StateError('Unable to decode image: ${req.originalPath}');
  }

  // Normalize EXIF orientation so coordinates match what the user saw.
  final image = img.bakeOrientation(decoded);
  final w = image.width;
  final h = image.height;

  // 1. Burn solid black strokes onto the image so Tesseract ignores masked text.
  final black = img.ColorRgb8(0, 0, 0);
  final minDim = math.min(w, h).toDouble();
  for (final stroke in req.blackouts) {
    if (stroke.points.isEmpty) continue;
    final radius = math.max(2, (stroke.strokeWidth * minDim * 0.5).round());
    for (var i = 0; i < stroke.points.length; i++) {
      final p1 = stroke.points[i];
      final x1 = (p1.dx * w).round().clamp(0, w - 1);
      final y1 = (p1.dy * h).round().clamp(0, h - 1);
      img.fillCircle(image, x: x1, y: y1, radius: radius, color: black);
      if (i + 1 < stroke.points.length) {
        final p2 = stroke.points[i + 1];
        final x2 = (p2.dx * w).round().clamp(0, w - 1);
        final y2 = (p2.dy * h).round().clamp(0, h - 1);
        img.drawLine(
          image,
          x1: x1,
          y1: y1,
          x2: x2,
          y2: y2,
          color: black,
          thickness: radius * 2,
        );
      }
    }
  }

  // 2. Crop to the normalized rectangle.
  final cropX = (req.cropRect.left * w).round().clamp(0, w - 1);
  final cropY = (req.cropRect.top * h).round().clamp(0, h - 1);
  final cropW = (req.cropRect.width * w).round().clamp(1, w - cropX);
  final cropH = (req.cropRect.height * h).round().clamp(1, h - cropY);
  final cropped = img.copyCrop(
    image,
    x: cropX,
    y: cropY,
    width: cropW,
    height: cropH,
  );

  // 3. Preprocess for OCR: grayscale + normalize dynamic range + slight contrast boost.
  final gray = img.grayscale(cropped);
  final normalized = img.normalize(gray, min: 0, max: 255);
  final enhanced = img.contrast(normalized, contrast: 115);

  await File(req.outputPath).writeAsBytes(img.encodePng(enhanced));
  return req.outputPath;
}
