import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/src/io_helper.dart' as io_helper;
import 'package:tesseract_ocr/tesseract_ocr.dart';

import '../../../core/models/scan_project.dart';
import '../../../core/services/preferences_service.dart';
import 'ocr_model_manager.dart';

final ocrServiceProvider = Provider<OcrService>((ref) {
  return OcrService(
    ref.read(preferencesServiceProvider),
    modelManager: ref.read(ocrModelManagerProvider),
  );
});

class OcrResult {
  const OcrResult({
    required this.text,
    required this.lines,
    this.layoutBlocks = const [],
  });

  final String text;
  final List<OcrLine> lines;

  /// Document layout blocks (PP-DocLayout) with OCR lines already grouped
  /// into them; empty when no layout model ran.
  final List<LayoutBlock> layoutBlocks;
}

/// One parsed ONNX line before layout-based reordering.
class _OnnxLineEntry {
  const _OnnxLineEntry({
    required this.text,
    required this.box,
    this.polygon,
    this.blockIndex,
    this.blockType,
    this.blockBox,
  });

  final String text;
  final NormalizedRect box;
  final List<Offset>? polygon;

  /// Native layout block index, -1 for orphan lines, null when no layout
  /// model ran.
  final int? blockIndex;
  final String? blockType;
  final NormalizedRect? blockBox;
}

/// Cleans raw Tesseract OCR output for smoother reading and TTS playback.
class OcrTextPostProcessor {
  static final _multiNewline = RegExp(r'\n{2,}');
  static final _hyphenBreak = RegExp(r'-\n(?=\S)');
  static final _singleNewline = RegExp(r'\n');
  static final _multiSpace = RegExp(r'[ \t]+');
  static final _noiseLine = RegExp(r'^[\s\|_~`•·.,;:\-=+*]{1,3}$');

  static String clean(String raw) {
    if (raw.trim().isEmpty) return '';

    var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final filteredLines = text
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isEmpty || !_noiseLine.hasMatch(l))
        .toList();
    text = filteredLines.join('\n');

    text = text.replaceAll(_hyphenBreak, '');

    final paragraphs = text.split(_multiNewline).map((para) {
      return para
          .replaceAll(_singleNewline, ' ')
          .replaceAll(_multiSpace, ' ')
          .trim();
    }).where((p) => p.isNotEmpty);

    return paragraphs.join('\n\n').trim();
  }
}

/// Parses Tesseract hOCR XML into normalized [OcrLine] boxes and clean text.
class HocrParser {
  static final _pageBboxRe = RegExp(
    r"class=['\x22]ocr_page['\x22][^>]*bbox\s+\d+\s+\d+\s+(\d+)\s+(\d+)",
  );
  static final _lineStartRe = RegExp(
    r"<span\s+class=['\x22]ocr_line['\x22][^>]*title=['\x22][^'\x22]*bbox\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)[^'\x22]*['\x22][^>]*>",
  );
  static final _wordSpanRe = RegExp(
    r"<span\s+class=['\x22]ocrx_word['\x22][^>]*>([\s\S]*?)</span>",
  );
  static final _tagRe = RegExp(r'<[^>]+>');
  static final _spaceRe = RegExp(r'\s+');

  static String _decodeEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
  }

  static OcrResult parse(String hocr) {
    final pageMatch = _pageBboxRe.firstMatch(hocr);
    if (pageMatch == null) {
      return OcrResult(text: OcrTextPostProcessor.clean(hocr), lines: const []);
    }

    final pageW = double.tryParse(pageMatch.group(1)!) ?? 0;
    final pageH = double.tryParse(pageMatch.group(2)!) ?? 0;
    if (pageW <= 0 || pageH <= 0) {
      return const OcrResult(text: '', lines: []);
    }

    final lines = <OcrLine>[];
    final buffer = StringBuffer();
    final lineMatches = _lineStartRe.allMatches(hocr).toList();

    for (var i = 0; i < lineMatches.length; i++) {
      final match = lineMatches[i];
      final x1 = double.parse(match.group(1)!);
      final y1 = double.parse(match.group(2)!);
      final x2 = double.parse(match.group(3)!);
      final y2 = double.parse(match.group(4)!);
      final nextStart =
          i + 1 < lineMatches.length ? lineMatches[i + 1].start : hocr.length;
      final inner = hocr.substring(match.end, nextStart);

      final words = _wordSpanRe
          .allMatches(inner)
          .map((m) => _decodeEntities(m.group(1)!.replaceAll(_tagRe, '')).trim())
          .where((w) => w.isNotEmpty)
          .toList();

      final lineText = words.isNotEmpty
          ? words.join(' ')
          : _decodeEntities(inner.replaceAll(_tagRe, ''))
              .replaceAll(_spaceRe, ' ')
              .trim();

      final cleaned = OcrTextPostProcessor.clean(lineText);
      if (cleaned.isEmpty) continue;

      if (buffer.isNotEmpty) {
        buffer.write('\n');
      }
      final start = buffer.length;
      buffer.write(cleaned);
      final end = buffer.length;

      final left = (x1 / pageW).clamp(0.0, 1.0);
      final top = (y1 / pageH).clamp(0.0, 1.0);
      final right = (x2 / pageW).clamp(left, 1.0);
      final bottom = (y2 / pageH).clamp(top, 1.0);

      lines.add(
        OcrLine(
          text: cleaned,
          startOffset: start,
          endOffset: end,
          box: NormalizedRect(
            left: left,
            top: top,
            width: right - left,
            height: bottom - top,
          ),
        ),
      );
    }

    return OcrResult(text: buffer.toString(), lines: lines);
  }
}

/// Runs offline OCR on processed page images (ONNX Runtime NNAPI when enabled,
/// falling back to Tesseract).
class OcrService {
  OcrService(this._prefs, {OcrModelManager? modelManager})
      : _modelManager = modelManager ?? OcrModelManager();

  static const MethodChannel _channel = MethodChannel('tesseract_ocr');
  static const MethodChannel _onnxChannel =
      MethodChannel('com.optilect/onnx_ocr');
  final PreferencesService _prefs;
  final OcrModelManager _modelManager;

  static OcrResult buildResultFromOnnxLines(List<dynamic> rawLines) {
    // Parse every line first so layout blocks can reorder them. The native
    // engine sends blockIndex = index into its XY-cut-sorted layout boxes;
    // detector order alone interleaves columns on multi-column pages, so
    // when a layout model ran, lines are emitted block by block (native
    // block order, original line order within a block) and offsets/text
    // are rebuilt in that order. Orphan lines (blockIndex -1) keep their
    // relative order after the assigned blocks. Without any assigned
    // block, the incoming order is preserved and no blocks are reported.
    final entries = <_OnnxLineEntry>[];

    for (final item in rawLines) {
      if (item is! Map) continue;
      final cleaned = OcrTextPostProcessor.clean((item['text'] as String?) ?? '');
      if (cleaned.isEmpty) continue;

      final left = ((item['left'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0);
      final top = ((item['top'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0);
      final right =
          ((item['right'] as num?)?.toDouble() ?? 1).clamp(left, 1.0);
      final bottom =
          ((item['bottom'] as num?)?.toDouble() ?? 1).clamp(top, 1.0);
      List<Offset>? polygon;
      final rawPoly = item['polygon'];
      if (rawPoly is List && rawPoly.length >= 6 && rawPoly.length.isEven) {
        polygon = [
          for (int p = 0; p < rawPoly.length; p += 2)
            Offset(
              ((rawPoly[p] as num).toDouble()).clamp(0.0, 1.0),
              ((rawPoly[p + 1] as num).toDouble()).clamp(0.0, 1.0),
            ),
        ];
      }

      final lineBox = NormalizedRect(
        left: left,
        top: top,
        width: right - left,
        height: bottom - top,
      );

      int? blockIndex;
      String? blockType;
      NormalizedRect? blockBox;
      if (item.containsKey('blockIndex')) {
        final idx = (item['blockIndex'] as num?)?.toInt() ?? -1;
        final bLeft = (item['blockLeft'] as num?)?.toDouble();
        if (idx >= 0 && bLeft != null) {
          final clampedLeft = bLeft.clamp(0.0, 1.0);
          final bTop = ((item['blockTop'] as num?)?.toDouble() ?? top)
              .clamp(0.0, 1.0);
          final bRight =
              ((item['blockRight'] as num?)?.toDouble() ?? right)
                  .clamp(clampedLeft, 1.0);
          final bBottom =
              ((item['blockBottom'] as num?)?.toDouble() ?? bottom)
                  .clamp(bTop, 1.0);
          blockIndex = idx;
          blockType = (item['blockType'] as String?) ?? 'text';
          blockBox = NormalizedRect(
            left: clampedLeft,
            top: bTop,
            width: bRight - clampedLeft,
            height: bBottom - bTop,
          );
        } else {
          blockIndex = -1;
        }
      }

      entries.add(
        _OnnxLineEntry(
          text: cleaned,
          box: lineBox,
          polygon: polygon,
          blockIndex: blockIndex,
          blockType: blockType,
          blockBox: blockBox,
        ),
      );
    }

    final layoutBlocks = <LayoutBlock>[];
    final List<_OnnxLineEntry> ordered;
    final assignedIndices = <int>{
      for (final e in entries)
        if (e.blockIndex != null && e.blockIndex! >= 0) e.blockIndex!,
    };

    if (assignedIndices.isEmpty) {
      ordered = entries;
    } else {
      final sortedBlockIndices = assignedIndices.toList()..sort();
      ordered = [
        for (final idx in sortedBlockIndices)
          ...entries.where((e) => e.blockIndex == idx),
        ...entries.where((e) => e.blockIndex == null || e.blockIndex! < 0),
      ];

      for (final idx in sortedBlockIndices) {
        final group = entries.where((e) => e.blockIndex == idx).toList();
        final first = group.first;
        layoutBlocks.add(
          LayoutBlock(
            type: first.blockType ?? 'text',
            readingOrder: layoutBlocks.length,
            box: first.blockBox ?? first.box,
            text: group.map((e) => e.text).join('\n'),
          ),
        );
      }
      // Orphans become singleton text blocks after the assigned blocks so
      // their text is never lost from export/TTS.
      for (final e in entries.where(
        (e) => e.blockIndex == null || e.blockIndex! < 0,
      )) {
        layoutBlocks.add(
          LayoutBlock(
            type: 'text',
            readingOrder: layoutBlocks.length,
            box: e.box,
            text: e.text,
          ),
        );
      }
    }

    final lines = <OcrLine>[];
    final buffer = StringBuffer();
    for (final e in ordered) {
      if (buffer.isNotEmpty) buffer.write('\n');
      final start = buffer.length;
      buffer.write(e.text);
      final end = buffer.length;
      lines.add(
        OcrLine(
          text: e.text,
          startOffset: start,
          endOffset: end,
          box: e.box,
          polygon: e.polygon,
        ),
      );
    }

    return OcrResult(
      text: buffer.toString(),
      lines: lines,
      layoutBlocks: layoutBlocks,
    );
  }

  Future<ResolvedOnnxPack?> _resolveOnnxPack(String language) async {
    if (!_prefs.useOnnxGpuOcr || !Platform.isAndroid) return null;
    return _modelManager.resolveOnnxPackDirs(
      language,
      preferredRecPackId: _prefs.selectedOnnxPackId,
      preferredDetPackId: _prefs.selectedOnnxDetPackId,
    );
  }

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

  Future<OcrResult> extractWithLines(
    String imagePath, {
    required String language,
  }) async {
    final onnxPack = await _resolveOnnxPack(language);
    if (onnxPack != null) {
      try {
        final rawLines = await _onnxChannel.invokeMethod<List<dynamic>>(
          'recognize',
          {
            'imagePath': imagePath,
            'modelDir': onnxPack.recDir,
            'detModelDir': onnxPack.detDir,
            if (onnxPack.layoutDir != null)
              'layoutModelDir': onnxPack.layoutDir,
          },
        );
        if (rawLines != null && rawLines.isNotEmpty) {
          final result = buildResultFromOnnxLines(rawLines);
          if (result.text.isNotEmpty) return result;
        }
      } catch (_) {
        // Fall back to Tesseract if ONNX fails on an unsupported op.
      }
    }
    final bestParent = await _resolveBestTessDataParent(language);
    final tessDataPath = bestParent ??
        await io_helper.loadTessDataToAppDocuments(
          TesseractOcr.TESS_DATA_CONFIG,
          TesseractOcr.TESS_DATA_PATH,
        );

    final hocr = await _channel.invokeMethod<String>('extractHocr', {
      'imagePath': imagePath,
      'tessData': tessDataPath,
      'language': language,
      'engine': 'tesseract',
    });

    if (hocr != null && hocr.contains('ocr_page')) {
      final parsed = HocrParser.parse(hocr);
      if (parsed.text.isNotEmpty) return parsed;
    }

    final raw = await TesseractOcr.extractText(
      imagePath,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
        tessDataPath: bestParent,
      ),
    );
    return OcrResult(text: OcrTextPostProcessor.clean(raw), lines: const []);
  }
}
