import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

final ocrServiceProvider = Provider<OcrService>((ref) => OcrService());

/// Runs offline Tesseract OCR on processed page images.
class OcrService {
  Future<String> extractText(
    String imagePath, {
    required String language,
  }) async {
    final text = await TesseractOcr.extractText(
      imagePath,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
      ),
    );
    return text.trim();
  }
}
