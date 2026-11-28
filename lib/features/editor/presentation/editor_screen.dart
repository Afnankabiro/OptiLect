import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/models/scan_project.dart';
import '../../../core/services/scan_storage_service.dart';
import '../../library/presentation/scan_library_controller.dart';
import '../../ocr/data/ocr_service.dart';
import '../data/image_processor.dart';

enum _EditorTool { crop, brush, erase }

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({super.key, required this.scanId});

  final String scanId;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen> {
  ScanProject? _project;
  List<ScanPage> _pages = [];
  int _currentIndex = 0;
  _EditorTool _tool = _EditorTool.crop;
  bool _loading = true;
  bool _processing = false;
  String _statusText = '';

  @override
  void initState() {
    super.initState();
    _loadProject();
  }

  Future<void> _loadProject() async {
    final project =
        await ref.read(scanStorageServiceProvider).loadProject(widget.scanId);
    if (!mounted) return;
    setState(() {
      _project = project;
      _pages = project?.pages ?? [];
      _loading = false;
    });
  }

  void _updateCurrentPage(ScanPage Function(ScanPage page) transform) {
    setState(() {
      _pages[_currentIndex] = transform(_pages[_currentIndex]);
    });
  }

  Future<void> _confirmAndRunOcr() async {
    final project = _project;
    if (project == null || _pages.isEmpty || _processing) return;

    setState(() {
      _processing = true;
      _statusText = 'Preparing...';
    });

    try {
      final storage = ref.read(scanStorageServiceProvider);
      final ocr = ref.read(ocrServiceProvider);
      final dir = await storage.projectDir(project.id);

      final processedPages = <ScanPage>[];
      for (var i = 0; i < _pages.length; i++) {
        if (mounted) {
          setState(() {
            _statusText = 'Processing page ${i + 1} of ${_pages.length}...';
          });
        }
        final page = _pages[i];
        final procPath = '${dir.path}/page_${i}_proc.png';
        await ImageProcessor.processPage(page: page, outputPath: procPath);
        final ocrResult = await ocr.extractWithLines(
          procPath,
          language: project.ocrLanguage,
        );
        processedPages.add(
          page.copyWith(
            processedImagePath: procPath,
            recognizedText: ocrResult.text,
            ocrLines: ocrResult.lines,
          ),
        );
      }

      final updated = project.copyWith(
        updatedAt: DateTime.now(),
        pages: processedPages,
      );
      await ref.read(scanLibraryProvider.notifier).saveProject(updated);

      if (mounted) {
        context.go('/reader/${project.id}');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('OCR failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_project == null || _pages.isEmpty) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Scan not found.')),
      );
    }

    final currentPage = _pages[_currentIndex];

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.home),
          onPressed: _processing ? null : () => context.go('/home'),
        ),
        title: Text('${_currentIndex + 1}/${_pages.length}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.check),
            tooltip: l10n.editorConfirm,
            onPressed: _processing ? null : _confirmAndRunOcr,
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: _CropAndBlackoutCanvas(
                    key: ValueKey(currentPage.id),
                    page: currentPage,
                    tool: _tool,
                    onCropChanged: (rect) => _updateCurrentPage(
                      (p) => p.copyWith(cropRect: rect),
                    ),
                    onBlackoutsChanged: (strokes) => _updateCurrentPage(
                      (p) => p.copyWith(blackouts: strokes),
                    ),
                  ),
                ),
              ),
              _buildToolBar(l10n),
              _buildThumbnailStrip(),
            ],
          ),
          if (_processing)
            ColoredBox(
              color: Colors.black54,
              child: Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(_statusText),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolBar(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          TextButton(
            onPressed: () {
              _updateCurrentPage(
                (p) => p.copyWith(cropRect: NormalizedRect.full),
              );
              setState(() => _tool = _EditorTool.crop);
            },
            child: Text(l10n.editorSelectAll),
          ),
          Row(
            children: [
              IconButton.filledTonal(
                isSelected: _tool == _EditorTool.brush,
                icon: const Icon(Icons.brush),
                tooltip: l10n.editorBrush,
                onPressed: () => setState(() {
                  _tool = _tool == _EditorTool.brush
                      ? _EditorTool.crop
                      : _EditorTool.brush;
                }),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                isSelected: _tool == _EditorTool.erase,
                icon: const Icon(Icons.cleaning_services_outlined),
                tooltip: l10n.editorErase,
                onPressed: () => setState(() {
                  _tool = _tool == _EditorTool.erase
                      ? _EditorTool.crop
                      : _EditorTool.erase;
                }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThumbnailStrip() {
    return SizedBox(
      height: 76,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        itemCount: _pages.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final selected = index == _currentIndex;
          return GestureDetector(
            onTap: () => setState(() => _currentIndex = index),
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
              child: Image.file(
                File(_pages[index].originalImagePath),
                fit: BoxFit.cover,
              ),
            ),
          );
        },
      ),
    );
  }
}

enum _CropHandle { topLeft, topRight, bottomLeft, bottomRight }

class _CropAndBlackoutCanvas extends StatefulWidget {
  const _CropAndBlackoutCanvas({
    super.key,
    required this.page,
    required this.tool,
    required this.onCropChanged,
    required this.onBlackoutsChanged,
  });

  final ScanPage page;
  final _EditorTool tool;
  final ValueChanged<NormalizedRect> onCropChanged;
  final ValueChanged<List<BlackoutStroke>> onBlackoutsChanged;

  @override
  State<_CropAndBlackoutCanvas> createState() => _CropAndBlackoutCanvasState();
}

class _CropAndBlackoutCanvasState extends State<_CropAndBlackoutCanvas> {
  Size? _imageSize;
  _CropHandle? _activeHandle;
  List<Offset>? _activeStroke;

  @override
  void initState() {
    super.initState();
    _resolveImageSize();
  }

  Future<void> _resolveImageSize() async {
    final file = File(widget.page.originalImagePath);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    final codec = await decodeImageFromList(bytes);
    if (mounted) {
      setState(() {
        _imageSize = Size(codec.width.toDouble(), codec.height.toDouble());
      });
    }
  }

  Offset _toNormalized(Offset local, Size box) {
    return Offset(
      (local.dx / box.width).clamp(0.0, 1.0),
      (local.dy / box.height).clamp(0.0, 1.0),
    );
  }

  void _onPanStart(DragStartDetails details, Size box) {
    final norm = _toNormalized(details.localPosition, box);
    if (widget.tool == _EditorTool.brush) {
      setState(() => _activeStroke = [norm]);
      return;
    }
    if (widget.tool == _EditorTool.erase) {
      _eraseNear(norm);
      return;
    }
    _activeHandle = _hitTestHandle(details.localPosition, box);
  }

  void _onPanUpdate(DragUpdateDetails details, Size box) {
    final norm = _toNormalized(details.localPosition, box);
    if (widget.tool == _EditorTool.brush && _activeStroke != null) {
      setState(() => _activeStroke = [..._activeStroke!, norm]);
      return;
    }
    if (widget.tool == _EditorTool.erase) {
      _eraseNear(norm);
      return;
    }
    final handle = _activeHandle;
    if (handle == null) return;

    const minSize = 0.08;
    final r = widget.page.cropRect;
    var left = r.left;
    var top = r.top;
    var right = r.left + r.width;
    var bottom = r.top + r.height;

    switch (handle) {
      case _CropHandle.topLeft:
        left = norm.dx.clamp(0.0, right - minSize);
        top = norm.dy.clamp(0.0, bottom - minSize);
      case _CropHandle.topRight:
        right = norm.dx.clamp(left + minSize, 1.0);
        top = norm.dy.clamp(0.0, bottom - minSize);
      case _CropHandle.bottomLeft:
        left = norm.dx.clamp(0.0, right - minSize);
        bottom = norm.dy.clamp(top + minSize, 1.0);
      case _CropHandle.bottomRight:
        right = norm.dx.clamp(left + minSize, 1.0);
        bottom = norm.dy.clamp(top + minSize, 1.0);
    }

    widget.onCropChanged(
      NormalizedRect(
        left: left,
        top: top,
        width: right - left,
        height: bottom - top,
      ),
    );
  }

  void _onPanEnd(DragEndDetails details) {
    if (widget.tool == _EditorTool.brush && _activeStroke != null) {
      widget.onBlackoutsChanged([
        ...widget.page.blackouts,
        BlackoutStroke(points: _activeStroke!),
      ]);
      setState(() => _activeStroke = null);
    }
    _activeHandle = null;
  }

  void _eraseNear(Offset norm) {
    const threshold = 0.04;
    final remaining = widget.page.blackouts.where((stroke) {
      return !stroke.points.any((p) => (p - norm).distance <= threshold);
    }).toList();
    if (remaining.length != widget.page.blackouts.length) {
      widget.onBlackoutsChanged(remaining);
    }
  }

  _CropHandle? _hitTestHandle(Offset local, Size box) {
    final r = widget.page.cropRect;
    final corners = {
      _CropHandle.topLeft: Offset(r.left * box.width, r.top * box.height),
      _CropHandle.topRight:
          Offset((r.left + r.width) * box.width, r.top * box.height),
      _CropHandle.bottomLeft:
          Offset(r.left * box.width, (r.top + r.height) * box.height),
      _CropHandle.bottomRight: Offset(
        (r.left + r.width) * box.width,
        (r.top + r.height) * box.height,
      ),
    };
    for (final entry in corners.entries) {
      if ((entry.value - local).distance <= 32) {
        return entry.key;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final imgSize = _imageSize;
    if (imgSize == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return Center(
      child: AspectRatio(
        aspectRatio: imgSize.width / imgSize.height,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final box = Size(constraints.maxWidth, constraints.maxHeight);
            return GestureDetector(
              onPanStart: (d) => _onPanStart(d, box),
              onPanUpdate: (d) => _onPanUpdate(d, box),
              onPanEnd: _onPanEnd,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.file(
                    File(widget.page.originalImagePath),
                    fit: BoxFit.fill,
                  ),
                  CustomPaint(
                    painter: _OverlayPainter(
                      cropRect: widget.page.cropRect,
                      strokes: widget.page.blackouts,
                      activeStroke: _activeStroke,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _OverlayPainter extends CustomPainter {
  const _OverlayPainter({
    required this.cropRect,
    required this.strokes,
    required this.activeStroke,
  });

  final NormalizedRect cropRect;
  final List<BlackoutStroke> strokes;
  final List<Offset>? activeStroke;

  @override
  void paint(Canvas canvas, Size size) {
    final minDim = math.min(size.width, size.height);

    // 1. Draw blackout strokes.
    final strokePaint = Paint()
      ..color = Colors.black
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    void drawStroke(List<Offset> pts, double widthRatio) {
      if (pts.isEmpty) return;
      strokePaint.strokeWidth = math.max(4.0, widthRatio * minDim);
      if (pts.length == 1) {
        final p = Offset(pts.first.dx * size.width, pts.first.dy * size.height);
        canvas.drawCircle(
          p,
          strokePaint.strokeWidth / 2,
          Paint()..color = Colors.black,
        );
        return;
      }
      final path = Path()
        ..moveTo(pts.first.dx * size.width, pts.first.dy * size.height);
      for (var i = 1; i < pts.length; i++) {
        path.lineTo(pts[i].dx * size.width, pts[i].dy * size.height);
      }
      canvas.drawPath(path, strokePaint);
    }

    for (final s in strokes) {
      drawStroke(s.points, s.strokeWidth);
    }
    if (activeStroke != null) {
      drawStroke(activeStroke!, 0.04);
    }

    // 2. Dim outside crop region and draw crop border + handles.
    final rect = Rect.fromLTWH(
      cropRect.left * size.width,
      cropRect.top * size.height,
      cropRect.width * size.width,
      cropRect.height * size.height,
    );

    final dimPath = Path()
      ..addRect(Offset.zero & size)
      ..addRect(rect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(dimPath, Paint()..color = Colors.black45);

    canvas.drawRect(
      rect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );

    final handlePaint = Paint()..color = Colors.white;
    for (final corner in [
      rect.topLeft,
      rect.topRight,
      rect.bottomLeft,
      rect.bottomRight,
    ]) {
      canvas.drawCircle(corner, 9, handlePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter oldDelegate) =>
      oldDelegate.cropRect != cropRect ||
      oldDelegate.strokes != strokes ||
      oldDelegate.activeStroke != activeStroke;
}
