import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/scan_project.dart';
import '../../../core/services/scan_storage_service.dart';

final scanLibraryProvider =
    AsyncNotifierProvider<ScanLibraryController, List<ScanProject>>(
  ScanLibraryController.new,
);

/// Manages the list of saved [ScanProject]s persisted on disk.
class ScanLibraryController extends AsyncNotifier<List<ScanProject>> {
  @override
  Future<List<ScanProject>> build() {
    return ref.read(scanStorageServiceProvider).listProjects();
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(
      () => ref.read(scanStorageServiceProvider).listProjects(),
    );
  }

  Future<void> saveProject(ScanProject project) async {
    final storage = ref.read(scanStorageServiceProvider);
    await storage.saveProject(project);
    final current = state.valueOrNull ?? [];
    final idx = current.indexWhere((p) => p.id == project.id);
    final updated = [...current];
    if (idx >= 0) {
      updated[idx] = project;
    } else {
      updated.insert(0, project);
    }
    updated.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    state = AsyncData(updated);
  }

  Future<void> renameProject(String scanId, String newTitle) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) return;
    final current = state.valueOrNull ?? [];
    final idx = current.indexWhere((p) => p.id == scanId);
    if (idx < 0) return;

    final updated = current[idx].copyWith(
      title: trimmed,
      updatedAt: DateTime.now(),
    );
    await saveProject(updated);
  }

  Future<void> deleteProject(String scanId) async {
    final storage = ref.read(scanStorageServiceProvider);
    await storage.deleteProject(scanId);
    final current = state.valueOrNull ?? [];
    state = AsyncData(current.where((p) => p.id != scanId).toList());
  }
}
