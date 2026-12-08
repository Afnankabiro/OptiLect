import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../../core/models/scan_project.dart';
import '../../../core/services/preferences_service.dart';
import '../../../core/services/scan_storage_service.dart';
import '../../capture/data/page_import_service.dart';
import 'scan_library_controller.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final libraryAsync = ref.watch(scanLibraryProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.appTitle),
      ),
      body: libraryAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Error loading scans: $err'),
          ),
        ),
        data: (projects) {
          if (projects.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.document_scanner_outlined, size: 64),
                  const SizedBox(height: 16),
                  Text(
                    l10n.homeEmptyTitle,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(l10n.homeEmptySubtitle),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: () => ref.read(scanLibraryProvider.notifier).refresh(),
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 0.78,
              ),
              itemCount: projects.length,
              itemBuilder: (context, index) => _ScanCard(
                project: projects[index],
                onTap: () => context.push('/reader/${projects[index].id}'),
                onRename: () => _showRenameDialog(context, ref, projects[index]),
                onDelete: () => ref
                    .read(scanLibraryProvider.notifier)
                    .deleteProject(projects[index].id),
              ),
            ),
          );
        },
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      floatingActionButton: FloatingActionButton(
        onPressed: () => _onAddPressed(context, ref),
        child: const Icon(Icons.add),
      ),
      bottomNavigationBar: BottomAppBar(
        shape: const CircularNotchedRectangle(),
        notchMargin: 8,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            IconButton(
              icon: const Icon(Icons.settings),
              tooltip: l10n.settingsTitle,
              onPressed: () => context.push('/settings'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onAddPressed(BuildContext context, WidgetRef ref) async {
    final choice = await showImportSourceSheet(context);
    if (!context.mounted || choice == null) return;

    if (choice == ImportSource.camera) {
      context.push('/camera');
      return;
    }

    final scanId = const Uuid().v4();
    final storage = ref.read(scanStorageServiceProvider);
    final dir = await storage.projectDir(scanId);
    if (!context.mounted) return;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final newPages = await PageImportService.importFromSaf(
        source: choice,
        projectDir: dir,
        startIndex: 0,
      );

      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }

      if (newPages.isEmpty) {
        try {
          if (await dir.exists() && await dir.list().isEmpty) {
            await dir.delete();
          }
        } catch (_) {}
        return;
      }

      final now = DateTime.now();
      final ocrLang = ref.read(preferencesServiceProvider).ocrLanguage;
      final project = ScanProject(
        id: scanId,
        title:
            'Scan ${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}',
        createdAt: now,
        updatedAt: now,
        ocrLanguage: ocrLang,
        pages: newPages,
      );

      await ref.read(scanLibraryProvider.notifier).saveProject(project);
      if (context.mounted) {
        context.go('/editor/$scanId?page=0');
      }
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).maybePop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to import files: $e')),
        );
      }
    }
  }

  Future<void> _showRenameDialog(
    BuildContext context,
    WidgetRef ref,
    ScanProject project,
  ) async {
    final controller = TextEditingController(text: project.title);
    final newTitle = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppLocalizations.of(ctx)!.renameScan),
        content: TextField(
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.of(ctx).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (newTitle != null && newTitle.trim().isNotEmpty) {
      await ref
          .read(scanLibraryProvider.notifier)
          .renameProject(project.id, newTitle);
    }
  }
}

class _ScanCard extends StatelessWidget {
  const _ScanCard({
    required this.project,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final ScanProject project;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final firstPage = project.pages.isNotEmpty ? project.pages.first : null;
    final thumbPath =
        firstPage?.processedImagePath ?? firstPage?.originalImagePath;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (thumbPath != null && File(thumbPath).existsSync())
                    Image.file(File(thumbPath), fit: BoxFit.cover)
                  else
                    const ColoredBox(
                      color: Color(0xFFE0E0E0),
                      child: Icon(Icons.image_outlined, size: 40),
                    ),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: Material(
                      color: Colors.black54,
                      shape: const CircleBorder(),
                      child: PopupMenuButton<String>(
                        icon: const Icon(
                          Icons.more_vert,
                          color: Colors.white,
                          size: 18,
                        ),
                        onSelected: (value) {
                          if (value == 'rename') onRename();
                          if (value == 'delete') onDelete();
                        },
                        itemBuilder: (ctx) => [
                          PopupMenuItem(
                            value: 'rename',
                            child: Text(l10n.renameScan),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(l10n.deleteScan),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    project.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(
                    '${project.pages.length} page${project.pages.length == 1 ? '' : 's'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
