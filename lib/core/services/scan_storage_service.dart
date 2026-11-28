import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../models/scan_project.dart';

final scanStorageServiceProvider = Provider<ScanStorageService>((ref) {
  return ScanStorageService();
});

/// Persists [ScanProject] metadata and page images under `scans/<scanId>/`.
class ScanStorageService {
  Future<Directory> _scansRoot() async {
    final docsDir = await getApplicationDocumentsDirectory();
    final root = Directory('${docsDir.path}/scans');
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  Future<Directory> projectDir(String scanId) async {
    final root = await _scansRoot();
    final dir = Directory('${root.path}/$scanId');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<List<ScanProject>> listProjects() async {
    final root = await _scansRoot();
    final entries = await root.list().toList();
    final projects = <ScanProject>[];

    for (final entity in entries) {
      if (entity is! Directory) continue;
      final metaFile = File('${entity.path}/metadata.json');
      if (!await metaFile.exists()) continue;
      final raw = await metaFile.readAsString();
      projects.add(
        ScanProject.fromJson(jsonDecode(raw) as Map<String, dynamic>),
      );
    }

    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  Future<ScanProject?> loadProject(String scanId) async {
    final dir = await projectDir(scanId);
    final metaFile = File('${dir.path}/metadata.json');
    if (!await metaFile.exists()) return null;
    final raw = await metaFile.readAsString();
    return ScanProject.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> saveProject(ScanProject project) async {
    final dir = await projectDir(project.id);
    final metaFile = File('${dir.path}/metadata.json');
    await metaFile.writeAsString(jsonEncode(project.toJson()));
  }

  Future<void> deleteProject(String scanId) async {
    final root = await _scansRoot();
    final dir = Directory('${root.path}/$scanId');
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
