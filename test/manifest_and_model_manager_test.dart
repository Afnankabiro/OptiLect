import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/features/ocr/data/ocr_model_manager.dart';
import 'package:optilect/features/ocr/data/ocr_pack_manifest.dart';

void main() {
  test('AndroidManifest declares INTERNET and CAMERA permissions', () async {
    final manifest =
        await File('android/app/src/main/AndroidManifest.xml').readAsString();
    expect(manifest, contains('android.permission.INTERNET'));
    expect(manifest, contains('android.permission.CAMERA'));
  });

  test('OcrModelManager downloads, reports, and deletes a model', () async {
    final tempDir = await Directory.systemTemp.createTemp('optilect_model_');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final payload = List<int>.filled(1024, 42);

    server.listen((req) async {
      if (req.uri.path == '/ben.traineddata') {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.add(payload);
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    try {
      final manager = OcrModelManager(
        baseUrl: 'http://127.0.0.1:${server.port}',
        tessdataDirProvider: () async => tempDir,
      );

      expect(await manager.isModelDownloaded('ben'), isFalse);

      var lastProgress = 0.0;
      await manager.downloadModel(
        'ben',
        onProgress: (p) => lastProgress = p,
      );

      expect(lastProgress, 1.0);
      expect(await manager.isModelDownloaded('ben'), isTrue);

      await manager.deleteModel('ben');
      expect(await manager.isModelDownloaded('ben'), isFalse);
    } finally {
      await server.close(force: true);
      await tempDir.delete(recursive: true);
    }
  });

  test('OcrPackManifest round-trips JSON and matches languages', () {
    const manifest = OcrPackManifest(
      id: 'ppocrv6_universal',
      name: 'Universal 50 Languages',
      version: '6.0.0',
      languages: ['eng', 'fra', 'spa'],
      detFile: 'det.onnx',
      recFile: 'rec.onnx',
      dictFile: 'dict.txt',
      docOriFile: 'doc_ori.onnx',
      recConfig: RecPreprocessConfig(
        inputHeight: 48,
        maxWidth: 1280,
        mean: [0.5, 0.5, 0.5],
        std: [0.5, 0.5, 0.5],
        spaceAtEnd: false,
        useBanglaCleanup: false,
      ),
    );

    final parsed = OcrPackManifest.fromJson(manifest.toJson());
    expect(parsed.id, 'ppocrv6_universal');
    expect(parsed.docOriFile, 'doc_ori.onnx');
    expect(parsed.recConfig.inputHeight, 48);
    expect(parsed.recConfig.useBanglaCleanup, isFalse);
    expect(parsed.supportsLanguage('eng'), isTrue);
    expect(parsed.supportsLanguage('eng+fra'), isTrue);
    expect(parsed.supportsLanguage('ben'), isFalse);
  });

  test('OcrModelManager downloads, resolves, lists, and deletes ONNX packs',
      () async {
    final modelsDir = await Directory.systemTemp.createTemp('optilect_packs_');
    final legacyDir = await Directory.systemTemp.createTemp('optilect_legacy_');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final payload = List<int>.filled(512, 7);

    server.listen((req) async {
      if (req.uri.path == '/det.onnx' ||
          req.uri.path == '/rec.onnx' ||
          req.uri.path == '/bn_dict.txt') {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.add(payload);
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    try {
      final manager = OcrModelManager(
        modelsDirProvider: () async => modelsDir,
        legacyOnnxDirProvider: () async => legacyDir,
      );

      expect(await manager.isOnnxReady(), isFalse);
      expect(await manager.resolveOnnxPackDir('ben+eng'), isNull);

      var lastProgress = 0.0;
      await manager.downloadOnnxModels(
        onnxBaseUrl: 'http://127.0.0.1:${server.port}',
        onProgress: (p) => lastProgress = p,
      );

      expect(lastProgress, 1.0);
      expect(await manager.isOnnxReady(), isTrue);
      expect(await manager.isPackReady('ben_eng_v2'), isTrue);

      final installed = await manager.listInstalledPacks();
      expect(installed.map((m) => m.id), contains('ben_eng_v2'));

      final resolved = await manager.resolveOnnxPackDir('ben+eng');
      expect(resolved, endsWith('/ben_eng_v2'));
      expect(await manager.resolveOnnxPackDir('ara'), isNull);

      await manager.deleteOnnxModels();
      expect(await manager.isOnnxReady(), isFalse);
      expect(await manager.listInstalledPacks(), isEmpty);
    } finally {
      await server.close(force: true);
      await modelsDir.delete(recursive: true);
      await legacyDir.delete(recursive: true);
    }
  });

  test('OcrModelManager falls back to legacy onnx_models for ben+eng',
      () async {
    final modelsDir = await Directory.systemTemp.createTemp('optilect_packs_');
    final legacyDir = await Directory.systemTemp.createTemp('optilect_legacy_');

    try {
      for (final f in OcrModelManager.onnxModelFiles) {
        await File('${legacyDir.path}/$f').writeAsBytes([1, 2, 3]);
      }

      final manager = OcrModelManager(
        modelsDirProvider: () async => modelsDir,
        legacyOnnxDirProvider: () async => legacyDir,
      );

      expect(await manager.isOnnxReady(), isTrue);
      expect(await manager.resolveOnnxPackDir('ben+eng'), legacyDir.path);
      expect(await manager.resolveOnnxPackDir('hin'), isNull);
    } finally {
      await modelsDir.delete(recursive: true);
      await legacyDir.delete(recursive: true);
    }
  });

  test('OcrModelManager downloads and extracts a zip pack', () async {
    final modelsDir = await Directory.systemTemp.createTemp('optilect_zip_');
    final archive = Archive()
      ..addFile(ArchiveFile('det.onnx', 3, [1, 2, 3]))
      ..addFile(ArchiveFile('rec.onnx', 3, [4, 5, 6]))
      ..addFile(ArchiveFile('dict.txt', 3, [97, 10, 98]));
    final zipBytes = ZipEncoder().encode(archive);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/ppocrv5_devanagari.zip') {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = zipBytes.length;
        req.response.add(zipBytes);
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    try {
      final manager = OcrModelManager(modelsDirProvider: () async => modelsDir);
      final entry = OcrPackCatalogEntry(
        manifest: const OcrPackManifest(
          id: 'ppocrv5_devanagari',
          name: 'Devanagari',
          version: '5.0.0',
          languages: ['hin'],
          detFile: 'det.onnx',
          recFile: 'rec.onnx',
          dictFile: 'dict.txt',
        ),
        baseUrl: 'http://127.0.0.1:${server.port}',
        zipUrl: 'http://127.0.0.1:${server.port}/ppocrv5_devanagari.zip',
      );

      await manager.downloadPack(entry);
      expect(await manager.isPackReady('ppocrv5_devanagari'), isTrue);
      final resolved = await manager.resolveOnnxPackDir('hin');
      expect(resolved, endsWith('/ppocrv5_devanagari'));
    } finally {
      await server.close(force: true);
      await modelsDir.delete(recursive: true);
    }
  });
}
