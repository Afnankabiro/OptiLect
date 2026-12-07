import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/models/scan_project.dart';
import '../../../core/services/scan_storage_service.dart';
import '../../library/presentation/scan_library_controller.dart';
import '../../ocr/data/ocr_service.dart';
import '../data/image_processor.dart';

enum _EditorTool { crop, brush, erase }

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({
    super.key,
    required this.scanId,
    this.initialPage = 0,
  });

  final String scanId;
  final int initialPage;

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
    final pages = project?.pages ?? [];
    setState(() {
      _project = project;
      _pages = pages;
      _currentIndex = pages.isEmpty
          ? 0
          : widget.initialPage.clamp(0, pages.length - 1);
      _loading = false;
    });
  }

  static const _safChannel = MethodChannel('com.optilect/saf_picker');

  Future<void> _addMorePages() async {
    final project = _project;
    if (project == null || _processing) return;

    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Add images from Files (SAF)'),
              onTap: () => Navigator.pop(ctx, 'saf'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;

    if (choice == 'camera') {
      // Persist any in-progress crop/blackout edits before opening camera.
      final updated = project.copyWith(
        updatedAt: DateTime.now(),
        pages: _pages,
      );
      await ref.read(scanLibraryProvider.notifier).saveProject(updated);
      if (mounted) {
        context.go('/camera?scanId=${project.id}');
      }
    } else if (choice == 'saf') {
      await _addImagesFromSaf(project);
    }
  }

  Future<void> _addImagesFromSaf(ScanProject project) async {
    try {
      final picked = await _safChannel.invokeMethod<List<dynamic>>('pickImages');
      if (!mounted || picked == null || picked.isEmpty) return;

      const uuid = Uuid();
      final storage = ref.read(scanStorageServiceProvider);
      final dir = await storage.projectDir(project.id);
      final newPages = <ScanPage>[];
      final startIdx = _pages.length;

      for (var i = 0; i < picked.length; i++) {
        final srcPath = picked[i] as String?;
        if (srcPath == null) continue;
        final srcFile = File(srcPath);
        if (!await srcFile.exists()) continue;

        final pageId = uuid.v4();
        final dstPath = '${dir.path}/page_${pageId}_orig.jpg';
        await srcFile.copy(dstPath);
        try {
          await srcFile.delete();
        } catch (_) {}

        newPages.add(
          ScanPage(
            id: pageId,
            pageIndex: startIdx + newPages.length,
            originalImagePath: dstPath,
            cropRect: NormalizedRect.full,
          ),
        );
      }

      if (newPages.isEmpty) return;
      final merged = [..._pages, ...newPages];
      final updated = project.copyWith(
        updatedAt: DateTime.now(),
        pages: merged,
      );
      await ref.read(scanLibraryProvider.notifier).saveProject(updated);
      if (mounted) {
        setState(() {
          _project = updated;
          _pages = merged;
          _currentIndex = startIdx;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to import images: $e')),
        );
      }
    }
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
        final procPath = '${dir.path}/page_${page.id}_proc.png';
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
                    onQuadChanged: (quad) => _updateCurrentPage(
                      (p) => p.copyWith(cropQuad: quad),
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
                (p) => p.copyWith(
                  cropRect: NormalizedRect.full,
                  cropQuad: CropQuad.full,
                ),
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
        itemCount: _pages.length + 1,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          if (index == _pages.length) {
            return GestureDetector(
              onTap: _processing ? null : _addMorePages,
              child: Container(
                width: 54,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 1.5,
                  ),
                  color: Theme.of(context)
                      .colorScheme
                      .primaryContainer
                      .withValues(alpha: 0.4),
                ),
                child: Icon(
                  Icons.add_a_photo_outlined,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            );
          }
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

enum _QuadHandle {
  topLeft,
  topRight,
  bottomRight,
  bottomLeft,
  topEdge,
  rightEdge,
  bottomEdge,
  leftEdge,
}

class _CropAndBlackoutCanvas extends StatefulWidget {
  const _CropAndBlackoutCanvas({
    super.key,
    required this.page,
    required this.tool,
    required this.onQuadChanged,
    required this.onBlackoutsChanged,
  });

  final ScanPage page;
  final _EditorTool tool;
  final ValueChanged<CropQuad> onQuadChanged;
  final ValueChanged<List<BlackoutStroke>> onBlackoutsChanged;

  @override
  State<_CropAndBlackoutCanvas> createState() => _CropAndBlackoutCanvasState();
}

class _CropAndBlackoutCanvasState extends State<_CropAndBlackoutCanvas> {
  Size? _imageSize;
  _QuadHandle? _activeHandle;
  Offset? _lastNormDrag;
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

  Offset _clampPt(Offset pt) =>
      Offset(pt.dx.clamp(0.0, 1.0), pt.dy.clamp(0.0, 1.0));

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
    _lastNormDrag = norm;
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

    final prev = _lastNormDrag ?? norm;
    final delta = norm - prev;
    _lastNormDrag = norm;

    final q = widget.page.cropQuad;
    switch (handle) {
      case _QuadHandle.topLeft:
        widget.onQuadChanged(q.copyWith(topLeft: norm));
      case _QuadHandle.topRight:
        widget.onQuadChanged(q.copyWith(topRight: norm));
      case _QuadHandle.bottomRight:
        widget.onQuadChanged(q.copyWith(bottomRight: norm));
      case _QuadHandle.bottomLeft:
        widget.onQuadChanged(q.copyWith(bottomLeft: norm));
      case _QuadHandle.topEdge:
        widget.onQuadChanged(
          q.copyWith(
            topLeft: _clampPt(q.topLeft + Offset(0, delta.dy)),
            topRight: _clampPt(q.topRight + Offset(0, delta.dy)),
          ),
        );
      case _QuadHandle.bottomEdge:
        widget.onQuadChanged(
          q.copyWith(
            bottomLeft: _clampPt(q.bottomLeft + Offset(0, delta.dy)),
            bottomRight: _clampPt(q.bottomRight + Offset(0, delta.dy)),
          ),
        );
      case _QuadHandle.leftEdge:
        widget.onQuadChanged(
          q.copyWith(
            topLeft: _clampPt(q.topLeft + Offset(delta.dx, 0)),
            bottomLeft: _clampPt(q.bottomLeft + Offset(delta.dx, 0)),
          ),
        );
      case _QuadHandle.rightEdge:
        widget.onQuadChanged(
          q.copyWith(
            topRight: _clampPt(q.topRight + Offset(delta.dx, 0)),
            bottomRight: _clampPt(q.bottomRight + Offset(delta.dx, 0)),
          ),
        );
    }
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
    _lastNormDrag = null;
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

  _QuadHandle? _hitTestHandle(Offset local, Size box) {
    Offset toPx(Offset n) => Offset(n.dx * box.width, n.dy * box.height);
    final q = widget.page.cropQuad;
    final tl = toPx(q.topLeft);
    final tr = toPx(q.topRight);
    final br = toPx(q.bottomRight);
    final bl = toPx(q.bottomLeft);

    final handles = <_QuadHandle, Offset>{
      _QuadHandle.topLeft: tl,
      _QuadHandle.topRight: tr,
      _QuadHandle.bottomRight: br,
      _QuadHandle.bottomLeft: bl,
      _QuadHandle.topEdge: (tl + tr) / 2,
      _QuadHandle.rightEdge: (tr + br) / 2,
      _QuadHandle.bottomEdge: (bl + br) / 2,
      _QuadHandle.leftEdge: (tl + bl) / 2,
    };

    _QuadHandle? closest;
    var bestDist = 34.0;
    for (final entry in handles.entries) {
      final d = (entry.value - local).distance;
      if (d <= bestDist) {
        bestDist = d;
        closest = entry.key;
      }
    }
    return closest;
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
                      cropQuad: widget.page.cropQuad,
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
    required this.cropQuad,
    required this.strokes,
    required this.activeStroke,
  });

  final CropQuad cropQuad;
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

    // 2. Dim outside 4-point quad and draw cyan border + corner & edge handles.
    Offset toPx(Offset n) => Offset(n.dx * size.width, n.dy * size.height);
    final tl = toPx(cropQuad.topLeft);
    final tr = toPx(cropQuad.topRight);
    final br = toPx(cropQuad.bottomRight);
    final bl = toPx(cropQuad.bottomLeft);

    final quadPath = Path()
      ..moveTo(tl.dx, tl.dy)
      ..lineTo(tr.dx, tr.dy)
      ..lineTo(br.dx, br.dy)
      ..lineTo(bl.dx, bl.dy)
      ..close();

    final dimPath = Path()
      ..addRect(Offset.zero & size)
      ..addPath(quadPath, Offset.zero)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(dimPath, Paint()..color = Colors.black45);

    const accent = Color(0xFF26C6DA);
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );

    final fillPaint = Paint()..color = Colors.white;
    final borderPaint = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    for (final corner in [tl, tr, br, bl]) {
      canvas.drawCircle(corner, 9, fillPaint);
      canvas.drawCircle(corner, 9, borderPaint);
    }

    void drawEdgePill(Offset a, Offset b) {
      final mid = (a + b) / 2;
      final angle = math.atan2(b.dy - a.dy, b.dx - a.dx);
      canvas.save();
      canvas.translate(mid.dx, mid.dy);
      canvas.rotate(angle);
      final pill = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 26, height: 8),
        const Radius.circular(4),
      );
      canvas.drawRRect(pill, fillPaint);
      canvas.drawRRect(pill, borderPaint);
      canvas.restore();
    }

    drawEdgePill(tl, tr);
    drawEdgePill(tr, br);
    drawEdgePill(bl, br);
    drawEdgePill(tl, bl);
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter oldDelegate) =>
      oldDelegate.cropQuad != cropQuad ||
      oldDelegate.strokes != strokes ||
      oldDelegate.activeStroke != activeStroke;
}
