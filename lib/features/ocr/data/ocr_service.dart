import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/src/io_helper.dart' as io_helper;
import 'package:tesseract_ocr/tesseract_ocr.dart';

import '../../../core/models/scan_project.dart';
import '../../../core/services/inference_log_service.dart';
import '../../../core/services/preferences_service.dart';
import 'inference_session_log.dart';
import 'ocr_model_manager.dart';

final ocrServiceProvider = Provider<OcrService>((ref) {
  return OcrService(
    ref.read(preferencesServiceProvider),
    modelManager: ref.read(ocrModelManagerProvider),
    logService: ref.read(inferenceLogServiceProvider),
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
  OcrService(
    this._prefs, {
    OcrModelManager? modelManager,
    InferenceLogService? logService,
  })  : _modelManager = modelManager ?? OcrModelManager(),
        _logService = logService;

  static const MethodChannel _channel = MethodChannel('tesseract_ocr');
  static const MethodChannel _onnxChannel =
      MethodChannel('com.optilect/onnx_ocr');
  final PreferencesService _prefs;
  final OcrModelManager _modelManager;
  final InferenceLogService? _logService;

  static OcrResult buildResultFromOnnxLines(List<dynamic> rawLines) {
    // Parse every line first so layout blocks can reorder them. The native
    // engine sends blockIndex = index into its XY-cut-sorted layout boxes;
    // detector order alone interleaves columns on multi-column pages, so
    // when a layout model ran, lines are emitted block by block (native
    // block order, original line order within a block) and offsets/text
    // are rebuilt in that order. Orphan lines (blockIndex -1) are inserted
    // into their nearest block at their vertical position. Without any
    // assigned block, the incoming order is preserved and no blocks are
    // reported.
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
    // Groups of entries in final reading order. Without assigned blocks
    // there is a single group in detector order; with layout, one group
    // per native block (orphan lines inserted into their nearest block).
    final List<List<_OnnxLineEntry>> groups;
    final assignedIndices = <int>{
      for (final e in entries)
        if (e.blockIndex != null && e.blockIndex! >= 0) e.blockIndex!,
    };

    if (assignedIndices.isEmpty) {
      groups = [entries];
    } else {
      final sortedBlockIndices = assignedIndices.toList()..sort();
      final byIndex = <int, List<_OnnxLineEntry>>{
        for (final idx in sortedBlockIndices)
          idx: entries.where((e) => e.blockIndex == idx).toList(),
      };
      final boxByIndex = <int, NormalizedRect>{
        for (final idx in sortedBlockIndices)
          idx: byIndex[idx]!.first.blockBox ?? byIndex[idx]!.first.box,
      };

      // Orphans (layout ran but the line fell outside every block) join
      // their nearest block (horizontal distance from line center to the
      // block's x-range, then vertical) at their vertical position, instead
      // of being dumped after all blocks in detector order.
      for (final orphan in entries.where(
        (e) => e.blockIndex == null || e.blockIndex! < 0,
      )) {
        final target = _nearestBlockIndex(orphan, sortedBlockIndices, boxByIndex);
        final group = byIndex[target]!;
        var insertAt = group.length;
        final orphanKey = _readingKey(orphan);
        for (var i = 0; i < group.length; i++) {
          final key = _readingKey(group[i]);
          if (key.$1 > orphanKey.$1 ||
              (key.$1 == orphanKey.$1 && key.$2 > orphanKey.$2)) {
            insertAt = i;
            break;
          }
        }
        group.insert(insertAt, orphan);
      }

      groups = [for (final idx in sortedBlockIndices) byIndex[idx]!];
      for (var i = 0; i < sortedBlockIndices.length; i++) {
        final idx = sortedBlockIndices[i];
        layoutBlocks.add(
          LayoutBlock(
            type: byIndex[idx]!.firstWhere(
              (e) => e.blockIndex == idx,
              orElse: () => byIndex[idx]!.first,
            ).blockType ??
                'text',
            readingOrder: layoutBlocks.length,
            box: boxByIndex[idx]!,
            text: _joinGroupText(groups[i]),
          ),
        );
      }
    }

    final lines = <OcrLine>[];
    final buffer = StringBuffer();
    for (var g = 0; g < groups.length; g++) {
      final group = groups[g];
      for (var i = 0; i < group.length; i++) {
        final e = group[i];
        if (buffer.isNotEmpty) {
          // Same-row detector fragments (split at word gaps / dotted
          // leaders) rejoin with a space; everything else is a new line.
          buffer.write(i > 0 && _sameRow(group[i - 1], e) ? ' ' : '\n');
        }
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
    }

    return OcrResult(
      text: buffer.toString(),
      lines: lines,
      layoutBlocks: layoutBlocks,
    );
  }

  /// Vertical reading key matching the native leaf sort
  /// (quantized top row, then left edge).
  static (int, double) _readingKey(_OnnxLineEntry e) =>
      ((e.box.top * 50).round(), e.box.left);

  /// True when [b] sits on the same text row as [a] (vertical overlap over
  /// half the shorter line) — i.e. [b] is likely a detector fragment of the
  /// same physical line rather than the next line.
  static bool _sameRow(_OnnxLineEntry a, _OnnxLineEntry b) {
    final overlap = (a.box.top + a.box.height < b.box.top + b.box.height
            ? a.box.top + a.box.height
            : b.box.top + b.box.height) -
        (a.box.top > b.box.top ? a.box.top : b.box.top);
    final minHeight =
        a.box.height < b.box.height ? a.box.height : b.box.height;
    return minHeight > 0 && overlap > 0.5 * minHeight;
  }

  /// Joins one block's entries the same way the page text is built
  /// (space between same-row fragments, newline otherwise).
  static String _joinGroupText(List<_OnnxLineEntry> group) {
    final buf = StringBuffer();
    for (var i = 0; i < group.length; i++) {
      if (i > 0) buf.write(_sameRow(group[i - 1], group[i]) ? ' ' : '\n');
      buf.write(group[i].text);
    }
    return buf.toString();
  }

  /// Block whose x-range is nearest to [orphan]'s center-x (vertical
  /// distance breaks ties) — the column the orphan most likely belongs to.
  static int _nearestBlockIndex(
    _OnnxLineEntry orphan,
    List<int> sortedBlockIndices,
    Map<int, NormalizedRect> boxByIndex,
  ) {
    final cx = orphan.box.left + orphan.box.width / 2;
    final cy = orphan.box.top + orphan.box.height / 2;
    var best = sortedBlockIndices.first;
    var bestDx = double.infinity;
    var bestDy = double.infinity;
    for (final idx in sortedBlockIndices) {
      final b = boxByIndex[idx]!;
      final dx = cx < b.left
          ? b.left - cx
          : (cx > b.left + b.width ? cx - (b.left + b.width) : 0.0);
      final dy = cy < b.top
          ? b.top - cy
          : (cy > b.top + b.height ? cy - (b.top + b.height) : 0.0);
      if (dx < bestDx || (dx == bestDx && dy < bestDy)) {
        bestDx = dx;
        bestDy = dy;
        best = idx;
      }
    }
    return best;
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
    final startedAt = DateTime.now();
    final stopwatch = Stopwatch()..start();
    String? onnxError;
    String? fallbackReason;
    ResolvedOnnxPack? pack;

    Future<OcrResult> logged(OcrResult result, String engine) async {
      await _writeSessionLog(
        startedAt: startedAt,
        durationMs: stopwatch.elapsedMilliseconds,
        imagePath: imagePath,
        language: language,
        engine: engine,
        result: result,
        pack: pack,
        error: onnxError,
        fallbackReason: fallbackReason,
      );
      return result;
    }

    pack = await _resolveOnnxPack(language);
    if (pack != null) {
      try {
        final rawLines = await _onnxChannel.invokeMethod<List<dynamic>>(
          'recognize',
          {
            'imagePath': imagePath,
            'modelDir': pack.recDir,
            'detModelDir': pack.detDir,
            if (pack.layoutDir != null) 'layoutModelDir': pack.layoutDir,
          },
        );
        if (rawLines != null && rawLines.isNotEmpty) {
          final result = buildResultFromOnnxLines(rawLines);
          if (result.text.isNotEmpty) return await logged(result, 'onnx');
          fallbackReason = 'ONNX returned no text';
        } else {
          fallbackReason = 'ONNX returned no lines';
        }
      } catch (e) {
        // Fall back to Tesseract if ONNX fails on an unsupported op.
        onnxError = e.toString();
        fallbackReason = 'ONNX RPC failed; fell back to Tesseract';
      }
    } else if (_prefs.useOnnxGpuOcr) {
      fallbackReason = 'No ONNX pack resolved for $language';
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
      if (parsed.text.isNotEmpty) return logged(parsed, 'tesseract');
    }

    final raw = await TesseractOcr.extractText(
      imagePath,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
        tessDataPath: bestParent,
      ),
    );
    return logged(
      OcrResult(text: OcrTextPostProcessor.clean(raw), lines: const []),
      'tesseract',
    );
  }

  /// Writes one plain-text inference-session log when logging is enabled
  /// (no-op otherwise, and database/log failures never break OCR).
  Future<void> _writeSessionLog({
    required DateTime startedAt,
    required int durationMs,
    required String imagePath,
    required String language,
    required String engine,
    required OcrResult result,
    ResolvedOnnxPack? pack,
    String? error,
    String? fallbackReason,
  }) async {
    final logService = _logService;
    if (logService == null || !logService.enabled) return;
    try {
      final summary = engine == 'onnx' && pack != null
          ? 'ONNX det=${pack.detPackId ?? 'legacy'} '
              'rec=${pack.recPackId ?? 'legacy'} '
              'layout=${pack.layoutPackId ?? 'none'}'
          : 'Tesseract $language';
      await logService.writeEntry(
        buildInferenceSessionLog(
          startedAt: startedAt,
          durationMs: durationMs,
          imagePath: imagePath,
          language: language,
          engine: engine,
          result: OcrResultLogData.fromResult(result, summary),
          pack: pack,
          error: error,
          fallbackReason: fallbackReason,
        ),
        summary: summary,
        startedAt: startedAt,
      );
    } catch (_) {
      // Logging must never break OCR.
    }
  }
}
