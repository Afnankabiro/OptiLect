import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

import '../../../core/services/preferences_service.dart';

final ocrServiceProvider = Provider<OcrService>((ref) {
  return OcrService(ref.read(preferencesServiceProvider));
});

/// Cleans raw Tesseract OCR output for smoother reading and TTS playback.
class OcrTextPostProcessor {
  static final _multiNewline = RegExp(r'\n{2,}');
  static final _hyphenBreak = RegExp(r'-\n(?=\S)');
  static final _singleNewline = RegExp(r'\n');
  static final _multiSpace = RegExp(r'[ \t]+');
  static final _noiseLine = RegExp(r'^[\s\|_~`•·.,;:\-=+*]{1,3}$');

  static String clean(String raw) {
    if (raw.trim().isEmpty) return '';

    // Normalize line endings.
    var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    // Drop isolated OCR noise lines (stray punctuation/bars).
    final filteredLines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isEmpty || !_noiseLine.hasMatch(l))
        .toList();
    text = filteredLines.join('\n');

    // Join hyphenated word breaks at line ends.
    text = text.replaceAll(_hyphenBreak, '');

    // Preserve paragraph breaks, but unwrap single line-breaks inside paragraphs.
    final paragraphs = text.split(_multiNewline).map((para) {
      return para
          .replaceAll(_singleNewline, ' ')
          .replaceAll(_multiSpace, ' ')
          .trim();
    }).where((p) => p.isNotEmpty);

    return paragraphs.join('\n\n').trim();
  }
}

/// Runs offline Tesseract OCR on processed page images.
class OcrService {
  OcrService(this._prefs);

  final PreferencesService _prefs;

  Future<String?> _resolveBestTessDataParent(String language) async {
    if (!_prefs.useBestOcrModel) return null;
    final docs = await getApplicationDocumentsDirectory();
    final parentPath = '${docs.path}/tessdata_best_root';
    final langs = language.split('+').where((l) => l.isNotEmpty);
    for (final lang in langs) {
      if (!await File('$parentPath/tessdata/$lang.traineddata').exists()) {
        return null;
      }
    }
    return parentPath;
  }

  Future<String> extractText(
    String imagePath, {
    required String language,
  }) async {
    final bestParent = await _resolveBestTessDataParent(language);
    final raw = await TesseractOcr.extractText(
      imagePath,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
        tessDataPath: bestParent,
      ),
    );
    return OcrTextPostProcessor.clean(raw);
  }
}
