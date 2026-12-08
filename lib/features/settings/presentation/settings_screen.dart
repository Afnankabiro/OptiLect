import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/services/app_info_service.dart';
import '../../../core/services/preferences_service.dart';
import '../../../core/services/tts_service.dart';
import '../../ocr/data/ocr_model_manager.dart';
import '../../ocr/data/ocr_pack_manifest.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const _ocrOptions = <String, String>{
    'ben+eng': 'Bangla + English (ben+eng)',
    'ben': 'Bangla (ben)',
    'eng': 'English (eng)',
    'hin': 'Hindi (hin)',
    'ara': 'Arabic (ara)',
    'urd': 'Urdu (urd)',
    'tam': 'Tamil (tam)',
    'fra': 'French (fra)',
    'spa': 'Spanish (spa)',
    'deu': 'German (deu)',
  };

  late String _ocrLang;
  late bool _useBestModel;
  late bool _useOnnxGpu;
  late bool _skipLayoutNoise;
  late double _ttsSpeed;
  String? _selectedOnnxPackId;
  String? _selectedOnnxDetPackId;

  Map<String, bool> _downloadedModels = {};
  final Map<String, double?> _downloadProgress = {};
  final Map<String, bool> _packReady = {};
  final Map<String, double?> _packProgress = {};
  AppVersionInfo _versionInfo = const AppVersionInfo(
    versionName: '1.0.0',
    gitCommit: 'dev',
    isRelease: false,
  );

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(preferencesServiceProvider);
    _ocrLang = prefs.ocrLanguage;
    _useBestModel = prefs.useBestOcrModel;
    _useOnnxGpu = prefs.useOnnxGpuOcr;
    _skipLayoutNoise = prefs.skipLayoutNoise;
    _ttsSpeed = prefs.ttsSpeed;
    _selectedOnnxPackId = prefs.selectedOnnxPackId;
    _selectedOnnxDetPackId = prefs.selectedOnnxDetPackId;
    _refreshModelStatus();
  }

  Future<void> _refreshModelStatus() async {
    final manager = ref.read(ocrModelManagerProvider);
    final versionInfo = await ref.read(appInfoServiceProvider).getVersionInfo();
    final status = await manager.getDownloadedStatus();
    final packStatus = <String, bool>{};
    for (final entry in OcrModelManager.builtInCatalog) {
      final id = entry.manifest.id;
      packStatus[id] = id == OcrModelManager.defaultBanglaPackId
          ? await manager.isOnnxReady()
          : await manager.isPackReady(id);
    }
    if (mounted) {
      setState(() {
        _versionInfo = versionInfo;
        _downloadedModels = status;
        _packReady
          ..clear()
          ..addAll(packStatus);
      });
    }
  }

  Future<void> _downloadPack(OcrPackCatalogEntry entry) async {
    final id = entry.manifest.id;
    if (_packProgress[id] != null) return;
    setState(() => _packProgress[id] = 0.0);
    try {
      await ref.read(ocrModelManagerProvider).downloadPack(
        entry,
        onProgress: (p) {
          if (mounted) setState(() => _packProgress[id] = p);
        },
      );
      await _refreshModelStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Downloaded ${entry.manifest.name}.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('ONNX pack download failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _packProgress.remove(id));
    }
  }

  Future<void> _deletePack(String id) async {
    final manager = ref.read(ocrModelManagerProvider);
    if (id == OcrModelManager.defaultBanglaPackId) {
      await manager.deleteOnnxModels();
    } else {
      await manager.deletePack(id);
    }
    if (_selectedOnnxPackId == id) {
      await ref
          .read(preferencesServiceProvider)
          .setSelectedOnnxPackId(null);
      if (mounted) setState(() => _selectedOnnxPackId = null);
    }
    if (_selectedOnnxDetPackId == id) {
      await ref
          .read(preferencesServiceProvider)
          .setSelectedOnnxDetPackId(null);
      if (mounted) setState(() => _selectedOnnxDetPackId = null);
    }
    await _refreshModelStatus();
  }

  /// Detector pack currently in effect: the user's selection when that pack
  /// is downloaded, otherwise the highest-version downloaded detector pack.
  String? get _effectiveDetPackId {
    final selected = _selectedOnnxDetPackId;
    if (selected != null && (_packReady[selected] ?? false)) return selected;
    String? bestId;
    String? bestVersion;
    for (final entry in OcrModelManager.builtInCatalog) {
      if (entry.manifest.detFile == null) continue;
      if (!(_packReady[entry.manifest.id] ?? false)) continue;
      final version = entry.manifest.version;
      if (bestVersion == null || version.compareTo(bestVersion) > 0) {
        bestVersion = version;
        bestId = entry.manifest.id;
      }
    }
    return bestId;
  }

  Future<void> _selectOnnxDetPack(String id) async {
    await ref
        .read(preferencesServiceProvider)
        .setSelectedOnnxDetPackId(id);
    if (mounted) setState(() => _selectedOnnxDetPackId = id);
  }

  Future<void> _selectOnnxPack(String id) async {
    await ref
        .read(preferencesServiceProvider)
        .setSelectedOnnxPackId(id);
    if (mounted) setState(() => _selectedOnnxPackId = id);
  }

  Future<void> _downloadModel(String code) async {
    if (_downloadProgress[code] != null) return;
    setState(() => _downloadProgress[code] = 0.0);

    try {
      await ref.read(ocrModelManagerProvider).downloadModel(
        code,
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress[code] = p);
        },
      );
      await _refreshModelStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Downloaded high-accuracy $code model.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to download $code model: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadProgress.remove(code));
    }
  }

  Future<void> _deleteModel(String code) async {
    await ref.read(ocrModelManagerProvider).deleteModel(code);
    await _refreshModelStatus();
  }

  Future<void> _pickOcrLanguage() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(AppLocalizations.of(ctx)!.settingsOcrLanguages),
        children: _ocrOptions.entries
            .map(
              (e) => RadioListTile<String>(
                value: e.key,
                groupValue: _ocrLang,
                title: Text(e.value),
                onChanged: (val) => Navigator.of(ctx).pop(val),
              ),
            )
            .toList(),
      ),
    );
    if (selected != null) {
      await ref.read(preferencesServiceProvider).setOcrLanguage(selected);
      if (mounted) setState(() => _ocrLang = selected);
    }
  }

  Future<void> _showTtsSettings() async {
    final tts = ref.read(ttsServiceProvider);
    List<dynamic> langs = const [];
    try {
      langs = await tts.getAvailableLanguages();
    } catch (_) {}

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(AppLocalizations.of(ctx)!.settingsTts),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Default Speed: ${_ttsSpeed.toStringAsFixed(2)}x'),
              Slider(
                value: _ttsSpeed,
                min: 0.5,
                max: 2.0,
                divisions: 6,
                label: '${_ttsSpeed.toStringAsFixed(2)}x',
                onChanged: (v) async {
                  final stepped = await tts.setSpeed(v);
                  await ref
                      .read(preferencesServiceProvider)
                      .setTtsSpeed(stepped);
                  setDialogState(() => _ttsSpeed = stepped);
                  if (mounted) setState(() => _ttsSpeed = stepped);
                },
              ),
              const SizedBox(height: 8),
              Text(
                'System TTS voices detected: ${langs.length}',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsTitle)),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.translate),
            title: Text(l10n.settingsOcrLanguages),
            subtitle: Text(_ocrOptions[_ocrLang] ?? _ocrLang),
            onTap: _pickOcrLanguage,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.auto_awesome),
            title: const Text('Use High-Accuracy Models (tessdata_best)'),
            subtitle: const Text(
              'Uses downloaded models when available; falls back to fast bundled models.',
            ),
            value: _useBestModel,
            onChanged: (val) async {
              await ref
                  .read(preferencesServiceProvider)
                  .setUseBestOcrModel(val);
              if (mounted) setState(() => _useBestModel = val);
            },
          ),
          ...OcrModelManager.supportedModels.entries.map((entry) {
            final code = entry.key;
            final label = entry.value;
            final downloaded = _downloadedModels[code] ?? false;
            final progress = _downloadProgress[code];

            return ListTile(
              contentPadding: const EdgeInsets.only(left: 56, right: 16),
              title: Text(label),
              subtitle: progress != null
                  ? LinearProgressIndicator(value: progress > 0 ? progress : null)
                  : Text(downloaded ? 'Downloaded' : 'Not downloaded (~15 MB)'),
              trailing: progress != null
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : downloaded
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Remove downloaded model',
                          onPressed: () => _deleteModel(code),
                        )
                      : IconButton(
                          icon: const Icon(Icons.download),
                          tooltip: 'Download high-accuracy model',
                          onPressed: () => _downloadModel(code),
                        ),
            );
          }),
          const Divider(),
          SwitchListTile(
            secondary: const Icon(Icons.memory),
            title: const Text('GPU / NNAPI OCR (ONNX Runtime)'),
            subtitle: const Text(
              'Uses hardware-accelerated ONNX models when downloaded; falls back to Tesseract.',
            ),
            value: _useOnnxGpu,
            onChanged: (val) async {
              await ref
                  .read(preferencesServiceProvider)
                  .setUseOnnxGpuOcr(val);
              if (mounted) setState(() => _useOnnxGpu = val);
            },
          ),
          ...OcrModelManager.builtInCatalog.map((entry) {
            final id = entry.manifest.id;
            final ready = _packReady[id] ?? false;
            final progress = _packProgress[id];
            // Only packs that ship a recognizer can be the active recognizer;
            // detector-only packs (layout_v1) are resolved separately.
            final isRecPack = entry.manifest.recFile != null;
            final effectiveSelectedId = _selectedOnnxPackId ??
                (_packReady[OcrModelManager.defaultBanglaPackId] == true
                    ? OcrModelManager.defaultBanglaPackId
                    : null);
            final isSelected = isRecPack && ready && id == effectiveSelectedId;

            return ListTile(
              selected: isSelected,
              leading: isRecPack
                  ? Icon(
                      isSelected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    )
                  : null,
              onTap: (isRecPack && ready && progress == null)
                  ? () => _selectOnnxPack(id)
                  : null,
              contentPadding: const EdgeInsets.only(left: 56, right: 16),
              title: Text(entry.manifest.name),
              subtitle: progress != null
                  ? LinearProgressIndicator(
                      value: progress > 0 ? progress : null,
                    )
                  : Text(
                      ready
                          ? 'Downloaded (v${entry.manifest.version})'
                              '${isSelected ? ' • Active recognizer' : ''}'
                          : 'Not downloaded',
                    ),
              trailing: progress != null
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : ready
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _deletePack(id),
                        )
                      : IconButton(
                          icon: const Icon(Icons.download),
                          onPressed: () => _downloadPack(entry),
                        ),
            );
          }),
          const Divider(),
          const ListTile(
            title: Text('Detector (text-line detection)'),
            subtitle: Text(
              'Auto-selects the highest downloaded version; tap to override.',
            ),
          ),
          ...OcrModelManager.builtInCatalog
              .where((entry) => entry.manifest.detFile != null)
              .map((entry) {
            final id = entry.manifest.id;
            final ready = _packReady[id] ?? false;
            final progress = _packProgress[id];
            final isSelected = ready && id == _effectiveDetPackId;

            return ListTile(
              selected: isSelected,
              leading: Icon(
                isSelected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              onTap: (ready && progress == null)
                  ? () => _selectOnnxDetPack(id)
                  : null,
              contentPadding: const EdgeInsets.only(left: 56, right: 16),
              title: Text(entry.manifest.name),
              subtitle: progress != null
                  ? LinearProgressIndicator(
                      value: progress > 0 ? progress : null,
                    )
                  : Text(
                      ready
                          ? 'Downloaded (v${entry.manifest.version})'
                              '${isSelected ? ' • Active detector' : ''}'
                          : 'Not downloaded',
                    ),
              trailing: progress != null
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : ready
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _deletePack(id),
                        )
                      : IconButton(
                          icon: const Icon(Icons.download),
                          onPressed: () => _downloadPack(entry),
                        ),
            );
          }),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.record_voice_over),
            title: Text(l10n.settingsTts),
            subtitle: Text('${_ttsSpeed.toStringAsFixed(2)}x (System default)'),
            onTap: _showTtsSettings,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.filter_alt_outlined),
            title: const Text('Skip Headers, Footers & Page Numbers'),
            subtitle: const Text(
              'Auto-skips running headers, footers, and page numbers during TTS and export when layout blocks are available.',
            ),
            value: _skipLayoutNoise,
            onChanged: (val) async {
              await ref
                  .read(preferencesServiceProvider)
                  .setSkipLayoutNoise(val);
              if (mounted) setState(() => _skipLayoutNoise = val);
            },
          ),
          ListTile(
            leading: const Icon(Icons.receipt_long_outlined),
            title: const Text('Logging'),
            subtitle: const Text('Inference session logs'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/settings/logging'),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(l10n.settingsAbout),
            subtitle: Text('OptiLect ${_versionInfo.subtitleVersion} • GNU GPLv3'),
            onTap: () => showAboutDialog(
              context: context,
              applicationName: l10n.appTitle,
              applicationVersion: _versionInfo.dialogVersion,
              applicationLegalese: 'Licensed under GNU GPLv3',
            ),
          ),
        ],
      ),
    );
  }
}
