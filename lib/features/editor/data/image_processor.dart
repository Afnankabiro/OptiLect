import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../../../core/models/scan_project.dart';

class _ProcessRequest {
  const _ProcessRequest({
    required this.originalPath,
    required this.outputPath,
    required this.cropQuad,
    required this.blackouts,
  });

  final String originalPath;
  final String outputPath;
  final CropQuad cropQuad;
  final List<BlackoutStroke> blackouts;
}

/// Applies blackout redactions, 4-point perspective crop, resolution cap,
/// and grayscale contrast enhancement. Uses native Android Bitmap/Skia when
/// available, with a pure-Dart isolate fallback for tests and other platforms.
class ImageProcessor {
  static const int maxOutputDimension = 1400;
  static const MethodChannel _channel =
      MethodChannel('com.optilect/image_processor');

  static Future<String> processPage({
    required ScanPage page,
    required String outputPath,
  }) async {
    if (Platform.isAndroid) {
      try {
        final result = await _channel.invokeMethod<String>('processPage', {
          'originalPath': page.originalImagePath,
          'outputPath': outputPath,
          'cropQuad': page.cropQuad.toJson(),
          'blackouts': page.blackouts.map((b) => b.toJson()).toList(),
          'maxDimension': maxOutputDimension,
        });
        if (result != null) return result;
      } on MissingPluginException {
        // Fall back to Dart isolate in unit tests.
      }
    }

    return compute(
      _processInIsolate,
      _ProcessRequest(
        originalPath: page.originalImagePath,
        outputPath: outputPath,
        cropQuad: page.cropQuad,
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

  final image = img.bakeOrientation(decoded);
  final w = image.width;
  final h = image.height;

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

  img.Point toPx(Offset norm) => img.Point(
        (norm.dx * (w - 1)).clamp(0, w - 1),
        (norm.dy * (h - 1)).clamp(0, h - 1),
      );

  final tl = toPx(req.cropQuad.topLeft);
  final tr = toPx(req.cropQuad.topRight);
  final br = toPx(req.cropQuad.bottomRight);
  final bl = toPx(req.cropQuad.bottomLeft);

  double dist(img.Point a, img.Point b) =>
      math.sqrt(math.pow(b.x - a.x, 2) + math.pow(b.y - a.y, 2));

  var outW = math.max(dist(tl, tr), dist(bl, br)).round().clamp(1, w);
  var outH = math.max(dist(tl, bl), dist(tr, br)).round().clamp(1, h);

  final maxEdge = math.max(outW, outH);
  if (maxEdge > ImageProcessor.maxOutputDimension) {
    final scale = ImageProcessor.maxOutputDimension / maxEdge;
    outW = math.max(1, (outW * scale).round());
    outH = math.max(1, (outH * scale).round());
  }

  final rectified = img.copyRectify(
    image,
    topLeft: tl,
    topRight: tr,
    bottomLeft: bl,
    bottomRight: br,
    toImage: img.Image(width: outW, height: outH),
    interpolation: img.Interpolation.linear,
  );

  final gray = img.grayscale(rectified);
  final normalized = img.normalize(gray, min: 0, max: 255);
  final enhanced = img.contrast(normalized, contrast: 115);

  await File(req.outputPath).writeAsBytes(img.encodePng(enhanced, level: 1));
  return req.outputPath;
}
