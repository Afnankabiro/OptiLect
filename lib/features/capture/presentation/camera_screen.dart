import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/models/scan_project.dart';
import '../../../core/services/preferences_service.dart';
import '../../../core/services/scan_storage_service.dart';
import '../../library/presentation/scan_library_controller.dart';

class CameraScreen extends ConsumerStatefulWidget {
  const CameraScreen({super.key, this.existingScanId});

  final String? existingScanId;

  @override
  ConsumerState<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends ConsumerState<CameraScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  bool _initializing = true;
  String? _error;
  FlashMode _flashMode = FlashMode.off;
  bool _capturing = false;
  bool _saving = false;
  final List<XFile> _capturedPhotos = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      controller.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  Future<void> _initCamera() async {
    setState(() {
      _initializing = true;
      _error = null;
    });

    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() {
          _error = 'No camera found on this device.';
          _initializing = false;
        });
        return;
      }

      final backCamera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      final controller = CameraController(
        backCamera,
        ResolutionPreset.max,
        enableAudio: false,
      );
      await controller.initialize();
      await controller.setFlashMode(_flashMode);

      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _initializing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Camera unavailable: $e';
        _initializing = false;
      });
    }
  }

  Future<void> _toggleFlash() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = _flashMode == FlashMode.off ? FlashMode.torch : FlashMode.off;
    try {
      await controller.setFlashMode(next);
      if (mounted) setState(() => _flashMode = next);
    } catch (_) {}
  }

  Future<void> _takePicture() async {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _capturing ||
        _saving) {
      return;
    }

    setState(() => _capturing = true);
    try {
      final photo = await controller.takePicture();
      if (mounted) {
        setState(() => _capturedPhotos.add(photo));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to capture photo: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _finishSession() async {
    if (_capturedPhotos.isEmpty || _saving) return;
    setState(() => _saving = true);

    try {
      const uuid = Uuid();
      final storage = ref.read(scanStorageServiceProvider);
      final existingId = widget.existingScanId;
      final existingProject =
          existingId != null ? await storage.loadProject(existingId) : null;

      final scanId = existingProject?.id ?? uuid.v4();
      final dir = await storage.projectDir(scanId);
      final ocrLang = existingProject?.ocrLanguage ??
          ref.read(preferencesServiceProvider).ocrLanguage;
      final startIndex = existingProject?.pages.length ?? 0;

      final newPages = <ScanPage>[];
      for (var i = 0; i < _capturedPhotos.length; i++) {
        final pageId = uuid.v4();
        final destPath = '${dir.path}/page_${pageId}_orig.jpg';
        await File(_capturedPhotos[i].path).copy(destPath);
        newPages.add(
          ScanPage(
            id: pageId,
            pageIndex: startIndex + i,
            originalImagePath: destPath,
          ),
        );
      }

      final now = DateTime.now();
      final project = existingProject != null
          ? existingProject.copyWith(
              updatedAt: now,
              pages: [...existingProject.pages, ...newPages],
            )
          : ScanProject(
              id: scanId,
              title:
                  'Scan ${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}',
              createdAt: now,
              updatedAt: now,
              ocrLanguage: ocrLang,
              pages: newPages,
            );

      await ref.read(scanLibraryProvider.notifier).saveProject(project);
      if (mounted) {
        context.go('/editor/$scanId?page=$startIndex');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save scan: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final controller = _controller;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _buildFullScreenViewfinder(controller),
          // Floating top bar
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _OverlayIconButton(
                      icon: widget.existingScanId != null
                          ? Icons.arrow_back
                          : Icons.home,
                      onPressed: _saving
                          ? null
                          : () => widget.existingScanId != null
                              ? context.go('/editor/${widget.existingScanId}')
                              : context.go('/home'),
                    ),
                    if (_saving)
                      const CircleAvatar(
                        backgroundColor: Colors.black54,
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        ),
                      )
                    else
                      _OverlayIconButton(
                        icon: Icons.check,
                        tooltip: l10n.cameraDone,
                        onPressed:
                            _capturedPhotos.isEmpty ? null : _finishSession,
                      ),
                  ],
                ),
              ),
            ),
          ),
          // Floating bottom controls
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Colors.black87, Colors.transparent],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: GestureDetector(
                          onTap: _saving
                              ? null
                              : () {
                                  if (_capturedPhotos.isNotEmpty) {
                                    _finishSession();
                                  } else if (widget.existingScanId != null) {
                                    context.go(
                                      '/editor/${widget.existingScanId}',
                                    );
                                  }
                                },
                          child: _ThumbnailCounter(photos: _capturedPhotos),
                        ),
                      ),
                      FloatingActionButton(
                        onPressed:
                            (_initializing || _error != null || _capturing)
                                ? null
                                : _takePicture,
                        child: _capturing
                            ? const SizedBox(
                                width: 24,
                                height: 24,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.camera_alt),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _OverlayIconButton(
                              icon: _flashMode == FlashMode.off
                                  ? Icons.flash_off
                                  : Icons.flash_on,
                              onPressed: _toggleFlash,
                            ),
                            const SizedBox(width: 8),
                            _OverlayIconButton(
                              icon: Icons.settings,
                              onPressed: () => context.push('/settings'),
                            ),
                          ],
                        ),
                      ),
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

  Widget _buildFullScreenViewfinder(CameraController? controller) {
    if (_initializing) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null ||
        controller == null ||
        !controller.value.isInitialized) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam_off, color: Colors.white54, size: 48),
              const SizedBox(height: 12),
              Text(
                _error ?? 'Camera not ready',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _initCamera,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final previewSize = controller.value.previewSize;
    if (previewSize == null) {
      return CameraPreview(controller);
    }

    final isPortrait =
        MediaQuery.of(context).orientation == Orientation.portrait;
    final boxWidth = isPortrait ? previewSize.height : previewSize.width;
    final boxHeight = isPortrait ? previewSize.width : previewSize.height;

    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: boxWidth,
          height: boxHeight,
          child: CameraPreview(controller),
        ),
      ),
    );
  }
}

class _OverlayIconButton extends StatelessWidget {
  const _OverlayIconButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black54,
      shape: const CircleBorder(),
      child: IconButton(
        icon: Icon(
          icon,
          color: onPressed == null ? Colors.white38 : Colors.white,
        ),
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    );
  }
}

class _ThumbnailCounter extends StatelessWidget {
  const _ThumbnailCounter({required this.photos});

  final List<XFile> photos;

  @override
  Widget build(BuildContext context) {
    final last = photos.isNotEmpty ? photos.last : null;
    return Badge(
      label: Text('${photos.length}'),
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white54),
        ),
        clipBehavior: Clip.antiAlias,
        child: last != null
            ? Image.file(File(last.path), fit: BoxFit.cover)
            : const Icon(Icons.photo_library_outlined, color: Colors.white70),
      ),
    );
  }
}
