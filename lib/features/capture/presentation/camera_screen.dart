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
  const CameraScreen({super.key});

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
        ResolutionPreset.high,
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
      final scanId = uuid.v4();
      final storage = ref.read(scanStorageServiceProvider);
      final dir = await storage.projectDir(scanId);
      final ocrLang = ref.read(preferencesServiceProvider).ocrLanguage;

      final pages = <ScanPage>[];
      for (var i = 0; i < _capturedPhotos.length; i++) {
        final pageId = uuid.v4();
        final destPath = '${dir.path}/page_${i}_orig.jpg';
        await File(_capturedPhotos[i].path).copy(destPath);
        pages.add(
          ScanPage(
            id: pageId,
            pageIndex: i,
            originalImagePath: destPath,
          ),
        );
      }

      final now = DateTime.now();
      final project = ScanProject(
        id: scanId,
        title: 'Scan ${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}',
        createdAt: now,
        updatedAt: now,
        ocrLanguage: ocrLang,
        pages: pages,
      );

      await ref.read(scanLibraryProvider.notifier).saveProject(project);
      if (mounted) {
        context.go('/editor/$scanId');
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
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.home),
          onPressed: _saving ? null : () => context.go('/home'),
        ),
        actions: [
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.check),
              tooltip: l10n.cameraDone,
              onPressed: _capturedPhotos.isEmpty ? null : _finishSession,
            ),
        ],
      ),
      body: _buildViewfinder(controller),
      bottomNavigationBar: SafeArea(
        child: Container(
          color: Colors.black,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _ThumbnailCounter(photos: _capturedPhotos),
              FloatingActionButton(
                onPressed: (_initializing || _error != null || _capturing)
                    ? null
                    : _takePicture,
                child: _capturing
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.camera_alt),
              ),
              Row(
                children: [
                  IconButton(
                    color: Colors.white,
                    icon: Icon(
                      _flashMode == FlashMode.off
                          ? Icons.flash_off
                          : Icons.flash_on,
                    ),
                    onPressed: _toggleFlash,
                  ),
                  IconButton(
                    color: Colors.white,
                    icon: const Icon(Icons.settings),
                    onPressed: () => context.push('/settings'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildViewfinder(CameraController? controller) {
    if (_initializing) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null || controller == null || !controller.value.isInitialized) {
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
    return Center(child: CameraPreview(controller));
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
          color: Colors.white12,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white38),
        ),
        clipBehavior: Clip.antiAlias,
        child: last != null
            ? Image.file(File(last.path), fit: BoxFit.cover)
            : const Icon(Icons.photo_library_outlined, color: Colors.white70),
      ),
    );
  }
}
