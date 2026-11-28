import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/services/preferences_service.dart';
import '../../../core/services/tts_service.dart';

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
  };

  late String _ocrLang;
  late double _ttsSpeed;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(preferencesServiceProvider);
    _ocrLang = prefs.ocrLanguage;
    _ttsSpeed = prefs.ttsSpeed;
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
          ListTile(
            leading: const Icon(Icons.record_voice_over),
            title: Text(l10n.settingsTts),
            subtitle: Text('${_ttsSpeed.toStringAsFixed(2)}x (System default)'),
            onTap: _showTtsSettings,
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(l10n.settingsAbout),
            subtitle: const Text('OptiLect v0.1.0 • GNU GPLv3'),
            onTap: () => showAboutDialog(
              context: context,
              applicationName: l10n.appTitle,
              applicationVersion: '0.1.0',
              applicationLegalese: 'Licensed under GNU GPLv3',
            ),
          ),
        ],
      ),
    );
  }
}
