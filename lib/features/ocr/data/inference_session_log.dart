import '../../../core/models/scan_project.dart';
import 'ocr_model_manager.dart';
import 'ocr_service.dart';

/// Plain view of an [OcrResult] for log rendering.
class OcrResultLogData {
  OcrResultLogData.fromResult(OcrResult result, this.summary)
      : text = result.text,
        lines = result.lines,
        layoutBlocks = result.layoutBlocks;

  final String text;
  final List<OcrLine> lines;
  final List<LayoutBlock> layoutBlocks;
  final String summary;
}

/// Builds the plain-text content of one inference-session log (the
/// `summary=` line surfaces in the Logging screen list).
String buildInferenceSessionLog({
  required DateTime startedAt,
  required int durationMs,
  required String imagePath,
  required String language,
  required String engine,
  required OcrResultLogData result,
  String? error,
  ResolvedOnnxPack? pack,
  String? fallbackReason,
}) {
  final buf = StringBuffer()
    ..writeln('optilect-inference-log v1')
    ..writeln('started=${startedAt.toIso8601String()}')
    ..writeln('duration_ms=$durationMs')
    ..writeln('image=$imagePath')
    ..writeln('language=$language')
    ..writeln('engine=$engine')
    ..writeln(
      'summary=${_oneLine(result.summary)} '
      '(engine=$engine, ${result.lines.length} lines, '
      '${result.layoutBlocks.length} blocks)',
    );

  if (error != null && error.isNotEmpty) {
    buf.writeln('error=${_oneLine(error)}');
  }
  if (fallbackReason != null && fallbackReason.isNotEmpty) {
    buf.writeln('fallback=${_oneLine(fallbackReason)}');
  }
  if (pack != null) {
    buf
      ..writeln('det_pack=${pack.detPackId ?? 'legacy'} dir=${pack.detDir}')
      ..writeln('rec_pack=${pack.recPackId ?? 'legacy'} dir=${pack.recDir}')
      ..writeln(
        'layout_pack=${pack.layoutPackId ?? 'none'} dir=${pack.layoutDir ?? 'none'}',
      );
  }

  buf
    ..writeln()
    ..writeln('--- layout blocks (${result.layoutBlocks.length}) ---');
  var order = 0;
  for (final block in result.layoutBlocks) {
    final b = block.box;
    buf.writeln(
      '[#$order type=${block.type} order=${block.readingOrder} '
      'noise=${block.isSkippableNoise} '
      'box=(${_f(b.left)},${_f(b.top)},'
      '${_f(b.left + b.width)},${_f(b.top + b.height)})] '
      '${_oneLine(block.text)}',
    );
    order++;
  }

  buf
    ..writeln()
    ..writeln('--- lines (${result.lines.length}) ---');
  for (final line in result.lines) {
    final b = line.box;
    buf.writeln(
      '(${_f(b.left)},${_f(b.top)},'
      '${_f(b.left + b.width)},${_f(b.top + b.height)}) '
      '${_oneLine(line.text)}',
    );
  }

  buf
    ..writeln()
    ..writeln('--- text (${result.text.length} chars) ---')
    ..writeln(result.text);

  return buf.toString();
}

String _oneLine(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

String _f(double v) => v.toStringAsFixed(3);
