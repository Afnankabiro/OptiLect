import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/models/scan_project.dart';
import '../../../core/services/preferences_service.dart';
import '../../../core/services/scan_storage_service.dart';
import '../../../core/services/tts_service.dart';
import '../data/document_exporter.dart';

/// Replaces soft line-wrap newlines with spaces (1:1 character length) so Android
/// TTS flows naturally across wrapped lines while preserving sentence pauses and
/// keeping character offsets aligned with [OcrLine] ranges.
String prepareSpeechText(String text) {
  if (!text.contains('\n')) return text;
  final units = text.codeUnits.toList();
  for (var i = 0; i < units.length; i++) {
    if (units[i] != 0x0A) continue;
    var prev = i - 1;
    while (prev >= 0 && units[prev] == 0x20) {
      prev--;
    }
    final isSentenceEnd = prev >= 0 &&
        (units[prev] == 0x2E /* . */ ||
            units[prev] == 0x21 /* ! */ ||
            units[prev] == 0x3F /* ? */ ||
            units[prev] == 0x3A /* : */ ||
            units[prev] == 0x3B /* ; */ ||
            units[prev] == 0x0964 /* । */);
    if (!isSentenceEnd) {
      units[i] = 0x20;
    }
  }
  return String.fromCharCodes(units);
}

/// Finds the sentence/line range in [text] containing [offset] for TTS highlight.
/// Supports English (`.`, `!`, `?`), Bangla Dari (`।`), and newlines.
TextRange? findActiveLineRange(String text, int offset) {
  if (text.isEmpty || offset < 0 || offset >= text.length) return null;

  bool isBoundary(int codeUnit) =>
      codeUnit == 0x0A /* \n */ ||
      codeUnit == 0x2E /* . */ ||
      codeUnit == 0x21 /* ! */ ||
      codeUnit == 0x3F /* ? */ ||
      codeUnit == 0x0964 /* । */;

  var start = offset;
  while (start > 0 && !isBoundary(text.codeUnitAt(start - 1))) {
    start--;
  }
  while (start < text.length && text[start].trim().isEmpty) {
    start++;
  }

  var end = offset;
  while (end < text.length && !isBoundary(text.codeUnitAt(end))) {
    end++;
  }
  if (end < text.length && text.codeUnitAt(end) != 0x0A) {
    end++;
  }

  if (start >= end) return null;
  return TextRange(start: start, end: end.clamp(start, text.length));
}

/// Finds the word range in [text] containing [offset].
TextRange? findWordRange(String text, int offset) {
  if (text.isEmpty || offset < 0 || offset >= text.length) return null;
  if (text[offset].trim().isEmpty) return null;
  var start = offset;
  while (start > 0 && text[start - 1].trim().isNotEmpty) {
    start--;
  }
  var end = offset + 1;
  while (end < text.length && text[end].trim().isNotEmpty) {
    end++;
  }
  return TextRange(start: start, end: end);
}

/// Finds the [OcrLine] matching the current TTS character [offset].
OcrLine? findActiveOcrLine(List<OcrLine> lines, int offset) {
  for (final line in lines) {
    if (offset >= line.startOffset && offset <= line.endOffset) {
      return line;
    }
  }
  return null;
}

class ReaderScreen extends ConsumerStatefulWidget {
  const ReaderScreen({super.key, required this.scanId});

  final String scanId;

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen> {
  ScanProject? _project;
  int _currentIndex = 0;
  bool _loading = true;
  bool _textOnly = false;
  bool _isPlaying = false;
  double _speed = 1.0;
  int _selectedStartOffset = 0;
  int _speechBaseOffset = 0;
  TextRange? _activeRange;
  OcrLine? _activeOcrLine;
  Size? _currentImageSize;
  late final TtsService _tts;

  @override
  void initState() {
    super.initState();
    _speed = ref.read(preferencesServiceProvider).ttsSpeed;
    _tts = ref.read(ttsServiceProvider);
    _tts.setSpeed(_speed);
    _tts.onProgress = (start, end) {
      final project = _project;
      if (!mounted || project == null || project.pages.isEmpty) return;
      final page = project.pages[_currentIndex];
      final absStart = _speechBaseOffset + start;
      final range = findActiveLineRange(page.recognizedText, absStart);
      final ocrLine = findActiveOcrLine(page.ocrLines, absStart);
      if (range != _activeRange || ocrLine != _activeOcrLine) {
        setState(() {
          _activeRange = range;
          _activeOcrLine = ocrLine;
        });
      }
    };
    _tts.onComplete = () {
      if (mounted) {
        setState(() {
          _isPlaying = false;
          _selectedStartOffset = 0;
          _speechBaseOffset = 0;
          _activeRange = null;
          _activeOcrLine = null;
        });
      }
    };
    _loadProject();
  }

  @override
  void dispose() {
    _tts.onProgress = null;
    _tts.onComplete = null;
    super.dispose();
  }

  Future<void> _loadProject() async {
    final project =
        await ref.read(scanStorageServiceProvider).loadProject(widget.scanId);
    if (!mounted) return;
    setState(() {
      _project = project;
      _loading = false;
    });
    _resolveCurrentImageSize();
  }

  Future<void> _resolveCurrentImageSize() async {
    final project = _project;
    if (project == null || project.pages.isEmpty) return;
    final page = project.pages[_currentIndex];
    final path = page.processedImagePath ?? page.originalImagePath;
    final file = File(path);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    final codec = await decodeImageFromList(bytes);
    if (mounted) {
      setState(() {
        _currentImageSize =
            Size(codec.width.toDouble(), codec.height.toDouble());
      });
    }
  }

  Future<void> _adjustSpeed(double deltaY) async {
    final step = deltaY < 0 ? 0.25 : -0.25;
    final next = await ref.read(ttsServiceProvider).setSpeed(_speed + step);
    await ref.read(preferencesServiceProvider).setTtsSpeed(next);
    if (mounted) setState(() => _speed = next);
  }

  Future<void> _togglePlayPause(ScanPage page, String ocrLanguage) async {
    final tts = ref.read(ttsServiceProvider);
    if (_isPlaying) {
      await tts.pause();
      if (mounted) setState(() => _isPlaying = false);
      return;
    }
    final skipNoise = ref.read(preferencesServiceProvider).skipLayoutNoise;
    final text = DocumentExporter.pageSpeechText(page, skipNoise: skipNoise);
    if (text.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No recognized text on this page.')),
        );
      }
      return;
    }
    final startOffset = _selectedStartOffset.clamp(0, text.length);
    final rawSpeak =
        startOffset < text.length ? text.substring(startOffset) : text;
    final speakText = prepareSpeechText(rawSpeak);
    _speechBaseOffset = startOffset < text.length ? startOffset : 0;
    final ttsLang = TtsService.localeForOcrLanguage(ocrLanguage);
    setState(() => _isPlaying = true);
    await tts.speak(speakText, language: ttsLang);
  }

  Future<void> _exportDocument(
    ScanProject project,
    DocumentExportFormat format,
  ) async {
    final skipNoise = ref.read(preferencesServiceProvider).skipLayoutNoise;
    final content = DocumentExporter.export(
      project,
      format,
      skipNoise: skipNoise,
    );
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    final label = switch (format) {
      DocumentExportFormat.markdown => 'Markdown',
      DocumentExportFormat.html => 'HTML',
      DocumentExportFormat.plainText => 'Plain Text',
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Copied $label export to clipboard.')),
    );
  }

  Future<void> _stopAudio() async {
    await ref.read(ttsServiceProvider).stop();
    if (mounted) {
      setState(() {
        _isPlaying = false;
        _selectedStartOffset = 0;
        _speechBaseOffset = 0;
        _activeRange = null;
        _activeOcrLine = null;
      });
    }
  }

  void _selectPage(int index) {
    if (index == _currentIndex) return;
    _stopAudio();
    setState(() {
      _currentIndex = index;
      _selectedStartOffset = 0;
      _speechBaseOffset = 0;
      _activeRange = null;
      _activeOcrLine = null;
      _currentImageSize = null;
    });
    _resolveCurrentImageSize();
  }

  Future<void> _selectWordAtOffset(ScanPage page, int offset) async {
    final wordRange = findWordRange(page.recognizedText, offset);
    if (wordRange == null) return;
    if (_isPlaying) {
      await ref.read(ttsServiceProvider).stop();
    }
    if (!mounted) return;
    setState(() {
      _isPlaying = false;
      _selectedStartOffset = wordRange.start;
      _speechBaseOffset = wordRange.start;
      _activeRange = wordRange;
      _activeOcrLine = findActiveOcrLine(page.ocrLines, wordRange.start);
    });
  }

  Future<void> _handleImageTap(
    TapUpDetails details,
    Size renderSize,
    ScanPage page,
  ) async {
    if (page.ocrLines.isEmpty ||
        renderSize.width <= 0 ||
        renderSize.height <= 0) {
      return;
    }
    final nx = (details.localPosition.dx / renderSize.width).clamp(0.0, 1.0);
    final ny = (details.localPosition.dy / renderSize.height).clamp(0.0, 1.0);

    OcrLine? hit;
    for (final line in page.ocrLines) {
      final b = line.box;
      if (nx >= b.left &&
          nx <= b.left + b.width &&
          ny >= b.top &&
          ny <= b.top + b.height) {
        hit = line;
        break;
      }
    }
    if (hit == null) return;

    final lineText = hit.text;
    if (lineText.isEmpty) return;
    final frac = hit.box.width > 0
        ? ((nx - hit.box.left) / hit.box.width).clamp(0.0, 1.0)
        : 0.0;

    final matches = RegExp(r'\S+').allMatches(lineText).toList();
    var localStart = 0;
    if (matches.isNotEmpty) {
      var bestDist = double.infinity;
      for (final m in matches) {
        final midFrac = ((m.start + m.end) * 0.5) / lineText.length;
        final dist = (midFrac - frac).abs();
        if (dist < bestDist) {
          bestDist = dist;
          localStart = m.start;
        }
      }
    }
    await _selectWordAtOffset(page, hit.startOffset + localStart);
  }

  Widget _buildHighlightedText(BuildContext context, ScanPage page) {
    final text = page.recognizedText;
    final baseStyle = Theme.of(context).textTheme.bodyLarge?.copyWith(
          height: 1.6,
        );
    final range = _activeRange;
    final hasRange = range != null &&
        range.start >= 0 &&
        range.end <= text.length &&
        range.start < range.end;

    return SelectableText.rich(
      TextSpan(
        style: baseStyle,
        children: hasRange
            ? [
                if (range.start > 0)
                  TextSpan(text: text.substring(0, range.start)),
                TextSpan(
                  text: text.substring(range.start, range.end),
                  style: TextStyle(
                    backgroundColor: Colors.blue.withValues(alpha: 0.3),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (range.end < text.length)
                  TextSpan(text: text.substring(range.end)),
              ]
            : [TextSpan(text: text)],
      ),
      onSelectionChanged: (selection, cause) {
        if (cause == SelectionChangedCause.tap &&
            selection.isCollapsed &&
            selection.baseOffset >= 0 &&
            selection.baseOffset < text.length) {
          _selectWordAtOffset(page, selection.baseOffset);
        }
      },
    );
  }

  Widget _buildImageWithHighlight(String displayImage, ScanPage page) {
    if (!File(displayImage).existsSync()) {
      return const Center(child: Icon(Icons.image_not_supported, size: 48));
    }
    final imgSize = _currentImageSize;
    if (imgSize == null) {
      return Center(child: Image.file(File(displayImage)));
    }

    return InteractiveViewer(
      child: Center(
        child: AspectRatio(
          aspectRatio: imgSize.width / imgSize.height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final renderSize = constraints.biggest;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) =>
                    _handleImageTap(details, renderSize, page),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.file(File(displayImage), fit: BoxFit.fill),
                    if (page.ocrLines.isNotEmpty ||
                        page.layoutBlocks.isNotEmpty ||
                        _activeOcrLine != null)
                      CustomPaint(
                        painter: _LineHighlightPainter(
                          allLines: page.ocrLines,
                          activeLine: _activeOcrLine,
                          layoutBlocks: page.layoutBlocks,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final project = _project;
    if (project == null || project.pages.isEmpty) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Scan not found.')),
      );
    }

    final page = project.pages[_currentIndex];
    final displayImage = page.processedImagePath ?? page.originalImagePath;

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.home),
          onPressed: () {
            _stopAudio();
            context.go('/home');
          },
        ),
        title: Text('${_currentIndex + 1}/${project.pages.length}'),
        actions: [
          PopupMenuButton<DocumentExportFormat>(
            icon: const Icon(Icons.ios_share),
            tooltip: 'Export document',
            onSelected: (fmt) => _exportDocument(project, fmt),
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: DocumentExportFormat.markdown,
                child: Text('Copy as Markdown'),
              ),
              PopupMenuItem(
                value: DocumentExportFormat.html,
                child: Text('Copy as HTML'),
              ),
              PopupMenuItem(
                value: DocumentExportFormat.plainText,
                child: Text('Copy as Plain Text'),
              ),
            ],
          ),
          TextButton(
            onPressed: () {
              _stopAudio();
              context.go('/editor/${widget.scanId}');
            },
            child: Text(l10n.readerEdit),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _textOnly
                ? SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: page.recognizedText.isEmpty
                        ? Text(
                            'No text recognized on this page.',
                            style: Theme.of(context).textTheme.bodyLarge,
                          )
                        : _buildHighlightedText(context, page),
                  )
                : _buildImageWithHighlight(displayImage, page),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                GestureDetector(
                  onVerticalDragEnd: (details) {
                    final v = details.primaryVelocity ?? 0;
                    if (v.abs() > 40) _adjustSpeed(v);
                  },
                  onTap: () => _adjustSpeed(_speed >= 2.0 ? 1.0 : -1.0),
                  child: Chip(
                    label: Text('${_speed.toStringAsFixed(2)}x'),
                  ),
                ),
                IconButton.filledTonal(
                  icon: Icon(_textOnly ? Icons.image : Icons.text_fields),
                  tooltip:
                      _textOnly ? l10n.readerImageView : l10n.readerTextView,
                  onPressed: () => setState(() => _textOnly = !_textOnly),
                ),
                IconButton.filled(
                  icon: Icon(_isPlaying ? Icons.pause : Icons.play_arrow),
                  onPressed: () =>
                      _togglePlayPause(page, project.ocrLanguage),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              itemCount: project.pages.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final p = project.pages[index];
                final thumb = p.processedImagePath ?? p.originalImagePath;
                final selected = index == _currentIndex;
                return GestureDetector(
                  onTap: () => _selectPage(index),
                  child: Container(
                    width: 54,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: selected
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey.shade400,
                        width: selected ? 2.5 : 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: File(thumb).existsSync()
                        ? Image.file(File(thumb), fit: BoxFit.cover)
                        : const Icon(Icons.image_outlined),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Pixel-space bounds of [line] as drawn by [_LineHighlightPainter]
/// (polygon bounds, or the box inflated by the painter's 2px).
Rect lineBoundsPx(OcrLine line, Size size) {
  final poly = line.polygon;
  if (poly != null && poly.length >= 3) {
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final p in poly) {
      minX = p.dx * size.width < minX ? p.dx * size.width : minX;
      minY = p.dy * size.height < minY ? p.dy * size.height : minY;
      maxX = p.dx * size.width > maxX ? p.dx * size.width : maxX;
      maxY = p.dy * size.height > maxY ? p.dy * size.height : maxY;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }
  final box = line.box;
  return Rect.fromLTWH(
    box.left * size.width,
    box.top * size.height,
    box.width * size.width,
    box.height * size.height,
  ).inflate(2);
}

/// Drawn rects for [blocks] at canvas [size]: each block's own box unioned
/// with the bounds of its assigned DBNet line boxes (smallest block
/// containing the line center, else >=50% overlap), with expansion beyond
/// the model box capped (1.5% of width / 0.8% of height per side) so one
/// merged cross-gutter line cannot drag the block into its neighbour, then
/// inflated by 5px. Singleton blocks whose box is exactly a line box
/// (orphan lines stored as their own block) are skipped — they would just
/// duplicate the line outline.
List<Rect> layoutBlockRectsFor({
  required List<LayoutBlock> blocks,
  required List<OcrLine> lines,
  required Size size,
}) {
  if (blocks.isEmpty) return const [];

  final blockRects = [for (final b in blocks) b.box.toRect()];

  // Assign each line to one block (mirrors the native assignment rules).
  final assigned = List.generate(blocks.length, (_) => <OcrLine>[]);
  for (final line in lines) {
    final lb = line.box.toRect();
    final cx = (lb.left + lb.right) / 2;
    final cy = (lb.top + lb.bottom) / 2;
    var best = -1;
    var bestArea = double.infinity;
    for (var i = 0; i < blockRects.length; i++) {
      final br = blockRects[i];
      if (cx >= br.left && cx <= br.right && cy >= br.top && cy <= br.bottom) {
        final area = br.width * br.height;
        if (area < bestArea) {
          bestArea = area;
          best = i;
        }
      }
    }
    if (best < 0) {
      var bestRatio = 0.5;
      for (var i = 0; i < blockRects.length; i++) {
        final inter = blockRects[i].intersect(lb);
        final ratio = inter.isEmpty || lb.width == 0 || lb.height == 0
            ? 0.0
            : (inter.width * inter.height) / (lb.width * lb.height);
        if (ratio >= bestRatio) {
          bestRatio = ratio;
          best = i;
        }
      }
    }
    if (best >= 0) assigned[best].add(line);
  }

  Rect toPx(Rect r) => Rect.fromLTRB(
        r.left * size.width,
        r.top * size.height,
        r.right * size.width,
        r.bottom * size.height,
      );

  final rects = <Rect>[];
  for (var i = 0; i < blocks.length; i++) {
    final blockBox = blocks[i].box;
    final isOrphanSingleton = lines.any(
      (l) =>
          l.box.left == blockBox.left &&
          l.box.top == blockBox.top &&
          l.box.width == blockBox.width &&
          l.box.height == blockBox.height,
    );
    if (isOrphanSingleton) continue;

    var union = toPx(blockRects[i]);
    for (final line in assigned[i]) {
      union = union.expandToInclude(lineBoundsPx(line, size));
    }
    // Cap expansion beyond the model block so one merged cross-gutter
    // DBNet box cannot drag this block deep into its neighbour; normal
    // lines (which sit inside the model box or just past its edge) are
    // still contained by the union + margin.
    final blockPx = toPx(blockRects[i]);
    final maxExpandX = size.width * 0.015;
    final maxExpandY = size.height * 0.008;
    final capped = Rect.fromLTRB(
      union.left > blockPx.left - maxExpandX
          ? union.left
          : blockPx.left - maxExpandX,
      union.top > blockPx.top - maxExpandY
          ? union.top
          : blockPx.top - maxExpandY,
      union.right < blockPx.right + maxExpandX
          ? union.right
          : blockPx.right + maxExpandX,
      union.bottom < blockPx.bottom + maxExpandY
          ? union.bottom
          : blockPx.bottom + maxExpandY,
    );
    rects.add(capped.inflate(5));
  }
  return rects;
}

class _LineHighlightPainter extends CustomPainter {
  const _LineHighlightPainter({
    required this.allLines,
    this.activeLine,
    this.layoutBlocks = const [],
  });

  final List<OcrLine> allLines;
  final OcrLine? activeLine;
  final List<LayoutBlock> layoutBlocks;

  void _drawLine(
    Canvas canvas,
    Size size,
    OcrLine line,
    Paint fillPaint, [
    Paint? strokePaint,
  ]) {
    final poly = line.polygon;
    if (poly != null && poly.length >= 3) {
      final path = Path()
        ..moveTo(poly.first.dx * size.width, poly.first.dy * size.height);
      for (int i = 1; i < poly.length; i++) {
        path.lineTo(poly[i].dx * size.width, poly[i].dy * size.height);
      }
      path.close();
      canvas.drawPath(path, fillPaint);
      if (strokePaint != null) {
        canvas.drawPath(path, strokePaint);
      }
      return;
    }

    final box = line.box;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        box.left * size.width,
        box.top * size.height,
        box.width * size.width,
        box.height * size.height,
      ).inflate(2),
      const Radius.circular(4),
    );
    canvas.drawRRect(rect, fillPaint);
    if (strokePaint != null) {
      canvas.drawRRect(rect, strokePaint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Layout blocks first (thin green outline, no fill) so DBNet line boxes
    // draw on top, inside their block margins.
    if (layoutBlocks.isNotEmpty) {
      final layoutPaint = Paint()
        ..color = const Color(0xFF2E7D32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2;
      for (final rect in layoutBlockRectsFor(
        blocks: layoutBlocks,
        lines: allLines,
        size: size,
      )) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(6)),
          layoutPaint,
        );
      }
    }

    final baseFill = Paint()..color = const Color(0x18000000);
    final baseStroke = Paint()
      ..color = const Color(0x45000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    for (final line in allLines) {
      if (line == activeLine) continue;
      _drawLine(canvas, size, line, baseFill, baseStroke);
    }

    final active = activeLine;
    if (active != null) {
      _drawLine(
        canvas,
        size,
        active,
        Paint()..color = const Color(0x552196F3),
        Paint()
          ..color = const Color(0x991976D2)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LineHighlightPainter oldDelegate) =>
      oldDelegate.allLines != allLines ||
      oldDelegate.activeLine != activeLine ||
      oldDelegate.layoutBlocks != layoutBlocks;
}
