import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../../core/models/scan_project.dart';

/// Input source options for creating a scan or adding pages.
enum ImportSource {
  camera,
  safImages,
  safPdf,
}

/// Presents a bottom sheet allowing the user to pick Camera, SAF images, or PDFs.
Future<ImportSource?> showImportSourceSheet(BuildContext context) {
  return showModalBottomSheet<ImportSource>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.camera_alt_outlined),
            title: const Text('Camera'),
            onTap: () => Navigator.pop(ctx, ImportSource.camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Add images from Files (SAF)'),
            onTap: () => Navigator.pop(ctx, ImportSource.safImages),
          ),
          ListTile(
            leading: const Icon(Icons.picture_as_pdf_outlined),
            title: const Text('Import PDF from Files (SAF)'),
            onTap: () => Navigator.pop(ctx, ImportSource.safPdf),
          ),
        ],
      ),
    ),
  );
}

/// Handles importing image or PDF pages via the native Android SAF picker.
class PageImportService {
  static const MethodChannel _safChannel =
      MethodChannel('com.optilect/saf_picker');

  /// Picks images or PDFs via SAF and copies/renders them into [projectDir].
  ///
  /// Returns newly created [ScanPage] entries starting at [startIndex].
  static Future<List<ScanPage>> importFromSaf({
    required ImportSource source,
    required Directory projectDir,
    required int startIndex,
  }) async {
    assert(source == ImportSource.safImages || source == ImportSource.safPdf);
    final method = source == ImportSource.safPdf ? 'pickPdfs' : 'pickImages';
    final picked = await _safChannel.invokeMethod<List<dynamic>>(method);
    if (picked == null || picked.isEmpty) return const [];

    const uuid = Uuid();
    final newPages = <ScanPage>[];

    for (final item in picked) {
      final srcPath = item as String?;
      if (srcPath == null) continue;
      final srcFile = File(srcPath);
      if (!await srcFile.exists()) continue;

      final pageId = uuid.v4();
      final dstPath = '${projectDir.path}/page_${pageId}_orig.jpg';
      await srcFile.copy(dstPath);
      try {
        await srcFile.delete();
      } catch (_) {}

      newPages.add(
        ScanPage(
          id: pageId,
          pageIndex: startIndex + newPages.length,
          originalImagePath: dstPath,
          cropRect: NormalizedRect.full,
        ),
      );
    }

    return newPages;
  }
}
