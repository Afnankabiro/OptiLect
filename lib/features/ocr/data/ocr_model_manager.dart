import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'ocr_pack_manifest.dart';

final ocrModelManagerProvider = Provider<OcrModelManager>(
  (ref) => OcrModelManager(),
);

/// Downloads and manages optional high-accuracy `tessdata_best` models
/// and manifest-driven ONNX OCR packs (`models/<packId>/manifest.json`).
class OcrModelManager {
  OcrModelManager({
    this.baseUrl = defaultBaseUrl,
    Future<Directory> Function()? tessdataDirProvider,
    Future<Directory> Function()? modelsDirProvider,
    Future<Directory> Function()? legacyOnnxDirProvider,
  })  : _tessdataDirProvider = tessdataDirProvider,
        _modelsDirProvider = modelsDirProvider,
        _legacyOnnxDirProvider = legacyOnnxDirProvider;

  static const defaultBaseUrl =
      'https://github.com/tesseract-ocr/tessdata_best/raw/main';
  static const defaultOnnxBaseUrl =
      'https://github.com/Afnankabiro/OptiLect/releases/download/onnx-models-v2';
  static const defaultV3ReleaseUrl =
      'https://github.com/Afnankabiro/OptiLect/releases/download/onnx-packs-v3';
  static const onnxModelFiles = ['det.onnx', 'rec.onnx', 'bn_dict.txt'];

  static const defaultBanglaPackId = 'ben_eng_v2';
  static const v3BanglaPackId = 'ben_eng_v3';

  static const defaultBanglaManifest = OcrPackManifest(
    id: defaultBanglaPackId,
    name: 'Bangla + English + STEM (v2)',
    version: '2.0.0',
    languages: ['ben', 'eng'],
    detFile: 'det.onnx',
    recFile: 'rec.onnx',
    dictFile: 'bn_dict.txt',
    recConfig: RecPreprocessConfig(
      inputHeight: 64,
      maxWidth: 1024,
      mean: [0.485, 0.456, 0.406],
      std: [0.229, 0.224, 0.225],
      spaceAtEnd: true,
      useBanglaCleanup: true,
    ),
    detConfig: DetPreprocessConfig(
      maxSide: 1280,
      mean: [0.485, 0.456, 0.406],
      std: [0.229, 0.224, 0.225],
    ),
  );

  // NOTE: the shipped ben_eng_v3.zip contains no det.onnx (the RepLK
  // detector was not ready when the pack was assembled), so this manifest
  // declares no detector. Detection is resolved independently from the
  // best installed detector pack (see resolveOnnxPackDirs), which lets the
  // v3 orientation/layout assets run alongside the v2 detector.
  static const v3BanglaManifest = OcrPackManifest(
    id: v3BanglaPackId,
    name: 'Bangla + English + STEM (v3 BanglaSVTR)',
    version: '3.0.0',
    languages: ['ben', 'eng'],
    recFile: 'rec.onnx',
    dictFile: 'bn_dict.txt',
    docOriFile: 'doc_ori.onnx',
    textlineOriFile: 'textline_ori.onnx',
    recConfig: RecPreprocessConfig(
      inputHeight: 48,
      maxWidth: 1024,
      mean: [0.485, 0.456, 0.406],
      std: [0.229, 0.224, 0.225],
      spaceAtEnd: true,
      useBanglaCleanup: true,
    ),
    detConfig: DetPreprocessConfig(
      maxSide: 1280,
      mean: [0.485, 0.456, 0.406],
      std: [0.229, 0.224, 0.225],
    ),
  );

  static const List<OcrPackCatalogEntry> builtInCatalog = [
    OcrPackCatalogEntry(
      manifest: v3BanglaManifest,
      baseUrl: defaultV3ReleaseUrl,
      zipUrl: '$defaultV3ReleaseUrl/ben_eng_v3.zip',
      description: 'BanglaSVTR v3 + auto-orientation ONNX pack for Bangla, English & STEM.',
    ),
    OcrPackCatalogEntry(
      manifest: defaultBanglaManifest,
      baseUrl: defaultOnnxBaseUrl,
      description: 'Legacy DBNet + BanglaCRNN-v2 ONNX pack for Bangla, English & STEM.',
    ),
    OcrPackCatalogEntry(
      manifest: OcrPackManifest(
        id: 'ppocrv5_latin',
        name: 'Latin Languages (PP-OCRv5 Mobile)',
        version: '5.0.0',
        languages: ['eng', 'fra', 'spa', 'deu'],
        detFile: 'det.onnx',
        recFile: 'rec.onnx',
        dictFile: 'dict.txt',
        docOriFile: 'doc_ori.onnx',
        textlineOriFile: 'textline_ori.onnx',
        recConfig: RecPreprocessConfig(
          inputHeight: 48,
          maxWidth: 1280,
          mean: [0.5, 0.5, 0.5],
          std: [0.5, 0.5, 0.5],
          spaceAtEnd: true,
          useBanglaCleanup: false,
        ),
      ),
      baseUrl: defaultV3ReleaseUrl,
      zipUrl: '$defaultV3ReleaseUrl/ppocrv5_latin.zip',
      description: 'English, French, Spanish & German ONNX pack.',
    ),
    OcrPackCatalogEntry(
      manifest: OcrPackManifest(
        id: 'ppocrv5_devanagari',
        name: 'Devanagari (Hindi / PP-OCRv5)',
        version: '5.0.0',
        languages: ['hin'],
        detFile: 'det.onnx',
        recFile: 'rec.onnx',
        dictFile: 'dict.txt',
        docOriFile: 'doc_ori.onnx',
        textlineOriFile: 'textline_ori.onnx',
        recConfig: RecPreprocessConfig(
          inputHeight: 48,
          maxWidth: 1280,
          mean: [0.5, 0.5, 0.5],
          std: [0.5, 0.5, 0.5],
          spaceAtEnd: true,
          useBanglaCleanup: false,
        ),
      ),
      baseUrl: defaultV3ReleaseUrl,
      zipUrl: '$defaultV3ReleaseUrl/ppocrv5_devanagari.zip',
      description: 'Hindi / Devanagari ONNX pack.',
    ),
    OcrPackCatalogEntry(
      manifest: OcrPackManifest(
        id: 'ppocrv5_arabic',
        name: 'Arabic & Urdu (PP-OCRv5)',
        version: '5.0.0',
        languages: ['ara', 'urd'],
        detFile: 'det.onnx',
        recFile: 'rec.onnx',
        dictFile: 'dict.txt',
        docOriFile: 'doc_ori.onnx',
        textlineOriFile: 'textline_ori.onnx',
        recConfig: RecPreprocessConfig(
          inputHeight: 48,
          maxWidth: 1280,
          mean: [0.5, 0.5, 0.5],
          std: [0.5, 0.5, 0.5],
          spaceAtEnd: true,
          useBanglaCleanup: false,
        ),
      ),
      baseUrl: defaultV3ReleaseUrl,
      zipUrl: '$defaultV3ReleaseUrl/ppocrv5_arabic.zip',
      description: 'Arabic & Urdu ONNX pack.',
    ),
    OcrPackCatalogEntry(
      manifest: OcrPackManifest(
        id: 'layout_v1',
        name: 'Document Layout (PP-DocLayout-S)',
        version: '1.0.0',
        languages: ['ben', 'eng'],
        layoutFile: 'layout.onnx',
      ),
      baseUrl: defaultV3ReleaseUrl,
      zipUrl: '$defaultV3ReleaseUrl/layout_v1.zip',
      description: 'Layout block detection model (headers, footers, tables, formulas).',
    ),
  ];

  static const supportedModels = <String, String>{
    'ben': 'Bangla (High Accuracy)',
    'eng': 'English (High Accuracy)',
    'hin': 'Hindi (High Accuracy)',
    'ara': 'Arabic (High Accuracy)',
    'urd': 'Urdu (High Accuracy)',
    'tam': 'Tamil (High Accuracy)',
    'fra': 'French (High Accuracy)',
    'spa': 'Spanish (High Accuracy)',
    'deu': 'German (High Accuracy)',
  };

  final String baseUrl;
  final Future<Directory> Function()? _tessdataDirProvider;
  final Future<Directory> Function()? _modelsDirProvider;
  final Future<Directory> Function()? _legacyOnnxDirProvider;

  Future<Directory> _tessdataDir() async {
    if (_tessdataDirProvider != null) {
      final customDir = await _tessdataDirProvider();
      if (!await customDir.exists()) {
        await customDir.create(recursive: true);
      }
      return customDir;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/tessdata_best_root/tessdata');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> getModelsRootDir() async {
    if (_modelsDirProvider != null) {
      final customDir = await _modelsDirProvider();
      if (!await customDir.exists()) {
        await customDir.create(recursive: true);
      }
      return customDir;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/models');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> getPackDir(String packId) async {
    final root = await getModelsRootDir();
    final dir = Directory('${root.path}/$packId');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<bool> isModelDownloaded(String langCode) async {
    final dir = await _tessdataDir();
    final file = File('${dir.path}/$langCode.traineddata');
    return await file.exists() && await file.length() > 0;
  }

  Future<Map<String, bool>> getDownloadedStatus() async {
    final result = <String, bool>{};
    for (final code in supportedModels.keys) {
      result[code] = await isModelDownloaded(code);
    }
    return result;
  }

  Future<void> downloadModel(
    String langCode, {
    void Function(double progress)? onProgress,
  }) async {
    final dir = await _tessdataDir();
    final destFile = File('${dir.path}/$langCode.traineddata');
    final tempFile = File('${dir.path}/$langCode.traineddata.part');

    final uri = Uri.parse('$baseUrl/$langCode.traineddata');
    await _downloadFile(uri, destFile, tempFile, onProgress: onProgress);
  }

  Future<void> deleteModel(String langCode) async {
    final dir = await _tessdataDir();
    final file = File('${dir.path}/$langCode.traineddata');
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<Directory> getOnnxDir() async {
    if (_legacyOnnxDirProvider != null) {
      final customDir = await _legacyOnnxDirProvider();
      if (!await customDir.exists()) {
        await customDir.create(recursive: true);
      }
      return customDir;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/onnx_models');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<OcrPackManifest?> readManifest(String packId) async {
    final root = await getModelsRootDir();
    final file = File('${root.path}/$packId/manifest.json');
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return OcrPackManifest.fromJson(decoded);
      }
    } catch (_) {
      // Treat malformed manifest as absent.
    }
    return null;
  }

  Future<bool> isPackReady(String packId) async {
    final manifest = await readManifest(packId);
    if (manifest == null) return false;
    final root = await getModelsRootDir();
    final packPath = '${root.path}/$packId';
    for (final name in manifest.requiredFiles) {
      final f = File('$packPath/$name');
      if (!await f.exists() || await f.length() == 0) return false;
    }
    return true;
  }

  Future<List<OcrPackManifest>> listInstalledPacks() async {
    final root = await getModelsRootDir();
    if (!await root.exists()) return const [];
    final packs = <OcrPackManifest>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final packId = entity.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .lastOrNull;
      if (packId == null) continue;
      if (await isPackReady(packId)) {
        final manifest = await readManifest(packId);
        if (manifest != null) packs.add(manifest);
      }
    }
    return packs;
  }

  Future<void> downloadPack(
    OcrPackCatalogEntry entry, {
    void Function(double progress)? onProgress,
  }) async {
    final manifest = entry.manifest;
    final dir = await getPackDir(manifest.id);

    if (entry.zipUrl != null && entry.zipUrl!.isNotEmpty) {
      final zipFile = File('${dir.path}/pack.zip');
      final partFile = File('${dir.path}/pack.zip.part');
      try {
        await _downloadFile(
          Uri.parse(entry.zipUrl!),
          zipFile,
          partFile,
          onProgress: onProgress == null ? null : (p) => onProgress(p * 0.9),
        );
        final bytes = await zipFile.readAsBytes();
        final archive = ZipDecoder().decodeBytes(bytes);
        for (final file in archive) {
          if (!file.isFile) continue;
          final safeName = file.name.split('/').where((s) => s.isNotEmpty).lastOrNull;
          if (safeName == null || safeName == '..' || safeName == '.') continue;
          final out = File('${dir.path}/$safeName');
          await out.writeAsBytes(file.content as List<int>, flush: true);
        }
        final manifestFile = File('${dir.path}/manifest.json');
        if (!await manifestFile.exists()) {
          await manifestFile.writeAsString(manifest.toPrettyJson());
        }
        onProgress?.call(1.0);
      } finally {
        if (await zipFile.exists()) await zipFile.delete();
        if (await partFile.exists()) await partFile.delete();
      }
      return;
    }

    final files = manifest.requiredFiles;
    if (files.isEmpty) {
      throw StateError('Manifest ${manifest.id} has no downloadable files');
    }

    final client = HttpClient();
    try {
      for (var i = 0; i < files.length; i++) {
        final name = files[i];
        final destFile = File('${dir.path}/$name');
        final tempFile = File('${dir.path}/$name.part');
        final uri = Uri.parse('${entry.baseUrl}/$name');
        await _downloadFile(
          uri,
          destFile,
          tempFile,
          client: client,
          onProgress: onProgress == null
              ? null
              : (fileFrac) => onProgress((i + fileFrac) / files.length),
        );
      }
      final manifestFile = File('${dir.path}/manifest.json');
      await manifestFile.writeAsString(manifest.toPrettyJson());
    } finally {
      client.close();
    }
  }

  Future<void> deletePack(String packId) async {
    final root = await getModelsRootDir();
    final dir = Directory('${root.path}/$packId');
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// Resolves detector and recognizer pack directories independently for
  /// [language], falling back to legacy `onnx_models` for either role.
  ///
  /// Detector: [preferredDetPackId] when installed, otherwise the
  /// highest-version installed pack that ships a detector.
  /// Recognizer: [preferredRecPackId] when installed, otherwise for
  /// Bangla+English the v2 pack (the recognizer that is known-good on real
  /// dense textbook photos; the v3 BanglaSVTR recognizer stays opt-in from
  /// Settings until it beats v2 on a real-photo benchmark), otherwise the
  /// highest-version installed recognizer pack.
  /// Layout: highest-version installed pack that ships a layout model
  /// (the same PP-DocLayout-S file is bundled in the v3 pack and in the
  /// standalone layout_v1 pack, so no user selection is needed).
  Future<ResolvedOnnxPack?> resolveOnnxPackDirs(
    String language, {
    String? preferredRecPackId,
    String? preferredDetPackId,
  }) async {
    final installed = await listInstalledPacks();
    installed.sort((a, b) => b.version.compareTo(a.version));

    OcrPackManifest? recPack;
    if (preferredRecPackId != null && preferredRecPackId.isNotEmpty) {
      for (final pack in installed) {
        if (pack.id == preferredRecPackId &&
            pack.recFile != null &&
            pack.dictFile != null &&
            pack.supportsLanguage(language)) {
          recPack = pack;
          break;
        }
      }
    }
    recPack ??= _isBanglaOrEnglish(language)
        ? installed.where((p) => p.id == defaultBanglaPackId).firstOrNull
        : null;
    recPack ??= installed
        .where((p) =>
            p.recFile != null &&
            p.dictFile != null &&
            p.supportsLanguage(language))
        .firstOrNull;

    OcrPackManifest? detPack;
    if (preferredDetPackId != null && preferredDetPackId.isNotEmpty) {
      for (final pack in installed) {
        if (pack.id == preferredDetPackId &&
            pack.detFile != null &&
            pack.supportsLanguage(language)) {
          detPack = pack;
          break;
        }
      }
    }
    detPack ??= installed
        .where((p) => p.detFile != null && p.supportsLanguage(language))
        .firstOrNull;

    final layoutPack = installed
        .where((p) => p.layoutFile != null && p.supportsLanguage(language))
        .firstOrNull;

    final legacyReady =
        _isBanglaOrEnglish(language) && await _isLegacyOnnxReady();
    final legacyDir = legacyReady ? await getOnnxDir() : null;
    final legacyLayoutDir = (legacyDir != null &&
            await File('${legacyDir.path}/layout.onnx').exists())
        ? legacyDir.path
        : null;

    final recDir = recPack != null
        ? (await getPackDir(recPack.id)).path
        : legacyDir?.path;
    final detDir = detPack != null
        ? (await getPackDir(detPack.id)).path
        : legacyDir?.path;
    final layoutDir = layoutPack != null
        ? (await getPackDir(layoutPack.id)).path
        : legacyLayoutDir;
    if (recDir == null || detDir == null) return null;
    return ResolvedOnnxPack(
      detDir: detDir,
      recDir: recDir,
      layoutDir: layoutDir,
      detPackId: detPack?.id,
      recPackId: recPack?.id,
      layoutPackId: layoutPack?.id,
    );
  }

  /// Resolves the best installed ONNX recognizer pack directory for
  /// [language]. Kept for callers that only need the recognizer directory;
  /// prefer [resolveOnnxPackDirs] for full detector+recognizer resolution.
  Future<String?> resolveOnnxPackDir(
    String language, {
    String? preferredRecPackId,
    String? preferredDetPackId,
  }) async {
    final resolved = await resolveOnnxPackDirs(
      language,
      preferredRecPackId: preferredRecPackId,
      preferredDetPackId: preferredDetPackId,
    );
    return resolved?.recDir;
  }

  Future<bool> _isLegacyOnnxReady() async {
    final dir = await getOnnxDir();
    for (final name in onnxModelFiles) {
      final f = File('${dir.path}/$name');
      if (!await f.exists() || await f.length() == 0) return false;
    }
    return true;
  }

  bool _isBanglaOrEnglish(String language) {
    final parts = language.split('+').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return true;
    return parts.every((p) => p == 'ben' || p == 'eng');
  }

  Future<bool> isOnnxReady() async {
    if (await resolveOnnxPackDirs('ben+eng') != null) return true;
    return _isLegacyOnnxReady();
  }

  Future<void> downloadOnnxModels({
    String onnxBaseUrl = defaultOnnxBaseUrl,
    void Function(double progress)? onProgress,
  }) async {
    await downloadPack(
      OcrPackCatalogEntry(
        manifest: defaultBanglaManifest,
        baseUrl: onnxBaseUrl,
      ),
      onProgress: onProgress,
    );
  }

  Future<void> deleteOnnxModels() async {
    await deletePack(defaultBanglaPackId);
    final dir = await getOnnxDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  Future<void> _downloadFile(
    Uri uri,
    File destFile,
    File tempFile, {
    HttpClient? client,
    void Function(double progress)? onProgress,
  }) async {
    final ownsClient = client == null;
    final httpClient = client ?? HttpClient();
    try {
      final request = await httpClient.getUrl(uri);
      final response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException(
          'Download failed (HTTP ${response.statusCode})',
          uri: uri,
        );
      }

      final total = response.contentLength;
      var received = 0;
      final sink = tempFile.openWrite();
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0 && onProgress != null) {
            onProgress((received / total).clamp(0.0, 1.0));
          }
        }
      } finally {
        await sink.close();
      }

      if (await destFile.exists()) {
        await destFile.delete();
      }
      await tempFile.rename(destFile.path);
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      if (ownsClient) {
        httpClient.close();
      }
    }
  }
}

/// Detector and recognizer pack directories resolved by
/// [OcrModelManager.resolveOnnxPackDirs]. The two may come from different
/// packs (e.g. v3 detector assets with the v2 recognizer).
class ResolvedOnnxPack {
  const ResolvedOnnxPack({
    required this.detDir,
    required this.recDir,
    this.layoutDir,
    this.detPackId,
    this.recPackId,
    this.layoutPackId,
  });

  final String detDir;
  final String recDir;

  /// Directory of the pack shipping `layout.onnx`, or null when no layout
  /// model is installed (layout analysis is then skipped).
  final String? layoutDir;
  final String? detPackId;
  final String? recPackId;
  final String? layoutPackId;

  @override
  String toString() =>
      'ResolvedOnnxPack(det: $detPackId @ $detDir, rec: $recPackId @ $recDir, layout: $layoutPackId @ $layoutDir)';
}
