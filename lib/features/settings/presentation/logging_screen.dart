import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/inference_log_service.dart';
import '../../../core/services/preferences_service.dart';

class LoggingScreen extends ConsumerStatefulWidget {
  const LoggingScreen({super.key});

  @override
  ConsumerState<LoggingScreen> createState() => _LoggingScreenState();
}

class _LoggingScreenState extends ConsumerState<LoggingScreen> {
  static const _shareChannel = MethodChannel('com.optilect/file_share');

  late bool _enabled;
  List<InferenceLogEntry> _entries = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _enabled = ref.read(preferencesServiceProvider).inferenceLoggingEnabled;
    _refresh();
  }

  Future<void> _refresh() async {
    final entries =
        await ref.read(inferenceLogServiceProvider).listEntries();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  Future<void> _setEnabled(bool value) async {
    await ref
        .read(preferencesServiceProvider)
        .setInferenceLoggingEnabled(value);
    if (mounted) setState(() => _enabled = value);
  }

  Future<String> _readEntry(InferenceLogEntry entry) async {
    try {
      return await entry.file.readAsString();
    } catch (e) {
      return 'Could not read log file: $e';
    }
  }

  Future<void> _copyEntry(InferenceLogEntry entry) async {
    final content = await _readEntry(entry);
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Log copied to clipboard.')),
    );
  }

  Future<void> _shareEntry(InferenceLogEntry entry) async {
    try {
      await _shareChannel.invokeMethod<void>('shareFile', {
        'path': entry.file.path,
        'mimeType': 'text/plain',
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Share failed: ${e.message ?? e.code}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Share failed: $e')),
      );
    }
  }

  Future<void> _deleteEntry(InferenceLogEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete log?'),
        content: Text('${entry.name} will be permanently deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(inferenceLogServiceProvider).deleteEntry(entry);
    await _refresh();
  }

  Future<void> _deleteAll() async {
    if (_entries.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete all logs?'),
        content: Text(
          'All ${_entries.length} inference log(s) will be permanently deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete all'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(inferenceLogServiceProvider).deleteAll();
    await _refresh();
  }

  Future<void> _openEntry(InferenceLogEntry entry) async {
    final content = await _readEntry(entry);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(entry.name),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              content,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Logging'),
        actions: [
          if (_entries.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: 'Delete all logs',
              onPressed: _loading ? null : _deleteAll,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.receipt_long_outlined),
                  title: const Text('Inference logging'),
                  subtitle: const Text(
                    'Saves one plain-text log per OCR session (packs used, '
                    'layout blocks, lines, timing). Off by default; '
                    'existing logs are kept when turned off.',
                  ),
                  value: _enabled,
                  onChanged: _setEnabled,
                ),
                const Divider(),
                if (_entries.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'No inference logs yet. Enable logging above, then run a scan.',
                      textAlign: TextAlign.center,
                    ),
                  )
                else
                  ..._entries.map((entry) {
                    return ListTile(
                      leading: const Icon(Icons.description_outlined),
                      title: Text(entry.summary),
                      subtitle: Text(
                        '${_formatTime(entry.startedAt)}\n${entry.name}',
                      ),
                      isThreeLine: true,
                      onTap: () => _openEntry(entry),
                      trailing: PopupMenuButton<String>(
                        tooltip: 'Log actions',
                        onSelected: (action) async {
                          switch (action) {
                            case 'copy':
                              await _copyEntry(entry);
                            case 'share':
                              await _shareEntry(entry);
                            case 'delete':
                              await _deleteEntry(entry);
                          }
                        },
                        itemBuilder: (ctx) => const [
                          PopupMenuItem(
                            value: 'copy',
                            child: ListTile(
                              leading: Icon(Icons.copy_outlined),
                              title: Text('Copy'),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'share',
                            child: ListTile(
                              leading: Icon(Icons.share_outlined),
                              title: Text('Share as .txt'),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: ListTile(
                              leading: Icon(Icons.delete_outline),
                              title: Text('Delete'),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}

/// Re-exported so callers/tests can type-check entries without importing
/// the service file directly.
typedef InferenceLogFile = File;
