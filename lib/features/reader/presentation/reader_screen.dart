import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/models/scan_project.dart';
import '../../../core/services/preferences_service.dart';
import '../../../core/services/scan_storage_service.dart';
import '../../../core/services/tts_service.dart';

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

  @override
  void initState() {
    super.initState();
    _speed = ref.read(preferencesServiceProvider).ttsSpeed;
    ref.read(ttsServiceProvider).setSpeed(_speed);
    _loadProject();
  }

  Future<void> _loadProject() async {
    final project =
        await ref.read(scanStorageServiceProvider).loadProject(widget.scanId);
    if (!mounted) return;
    setState(() {
      _project = project;
      _loading = false;
    });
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
    final text = page.recognizedText.trim();
    if (text.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No recognized text on this page.')),
        );
      }
      return;
    }
    final ttsLang = ocrLanguage.startsWith('ben') ? 'bn-BD' : 'en-US';
    setState(() => _isPlaying = true);
    await tts.speak(text, language: ttsLang);
    if (mounted) setState(() => _isPlaying = false);
  }

  Future<void> _stopAudio() async {
    await ref.read(ttsServiceProvider).stop();
    if (mounted) setState(() => _isPlaying = false);
  }

  void _selectPage(int index) {
    if (index == _currentIndex) return;
    _stopAudio();
    setState(() => _currentIndex = index);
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
        title: Text('${_currentIndex + 1}/${project.pages.length}'),
        actions: [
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
            child: Stack(
              children: [
                if (_textOnly)
                  SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 72),
                    child: SelectableText(
                      page.recognizedText.isEmpty
                          ? 'No text recognized on this page.'
                          : page.recognizedText,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            height: 1.6,
                          ),
                    ),
                  )
                else
                  InteractiveViewer(
                    child: Center(
                      child: File(displayImage).existsSync()
                          ? Image.file(File(displayImage))
                          : const Icon(Icons.image_not_supported, size: 48),
                    ),
                  ),
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: IconButton.filledTonal(
                    icon: Icon(_textOnly ? Icons.image : Icons.text_fields),
                    tooltip:
                        _textOnly ? l10n.readerImageView : l10n.readerTextView,
                    onPressed: () => setState(() => _textOnly = !_textOnly),
                  ),
                ),
              ],
            ),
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
                IconButton(
                  icon: const Icon(Icons.stop),
                  onPressed: _stopAudio,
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
