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

  test('resolves detector and recognizer packs independently (hybrid)', () async {
    final modelsDir = await Directory.systemTemp.createTemp('optilect_hybrid_');
    final legacyDir = await Directory.systemTemp.createTemp('optilect_hybrid_leg_');

    Future<void> writePack(OcrPackManifest manifest) async {
      final dir = Directory('${modelsDir.path}/${manifest.id}');
      await dir.create(recursive: true);
      for (final f in manifest.requiredFiles) {
        await File('${dir.path}/$f').writeAsBytes([1, 2, 3]);
      }
      await File('${dir.path}/manifest.json')
          .writeAsString(manifest.toPrettyJson());
    }

    try {
      // v2 pack ships detector + recognizer; the shipped v3 zip ships a
      // recognizer (and orientation/layout assets) but no detector.
      await writePack(OcrModelManager.defaultBanglaManifest);
      await writePack(
        const OcrPackManifest(
          id: OcrModelManager.v3BanglaPackId,
          name: 'Bangla + English + STEM (v3 BanglaSVTR)',
          version: '3.0.0',
          languages: ['ben', 'eng'],
          recFile: 'rec.onnx',
          dictFile: 'bn_dict.txt',
          docOriFile: 'doc_ori.onnx',
          textlineOriFile: 'textline_ori.onnx',
          layoutFile: 'layout.onnx',
          recConfig: RecPreprocessConfig(inputHeight: 48),
        ),
      );

      final manager = OcrModelManager(
        modelsDirProvider: () async => modelsDir,
        legacyOnnxDirProvider: () async => legacyDir,
      );

      expect(await manager.isPackReady('ben_eng_v2'), isTrue);
      expect(await manager.isPackReady('ben_eng_v3'), isTrue);

      // Default: v2 recognizer (known-good on real photos) + v2 detector.
      final defaultResolved =
          await manager.resolveOnnxPackDirs('ben+eng');
      expect(defaultResolved, isNotNull);
      expect(defaultResolved!.recPackId, 'ben_eng_v2');
      expect(defaultResolved.recDir, endsWith('/ben_eng_v2'));
      expect(defaultResolved.detDir, endsWith('/ben_eng_v2'));

      // Explicitly selecting the v3 recognizer keeps the v2 detector,
      // because the v3 pack ships no det.onnx of its own. The v3 pack is
      // the only one shipping a layout model, so it resolves as layout.
      final hybridResolved = await manager.resolveOnnxPackDirs(
        'ben+eng',
        preferredRecPackId: 'ben_eng_v3',
      );
      expect(hybridResolved, isNotNull);
      expect(hybridResolved!.recPackId, 'ben_eng_v3');
      expect(hybridResolved.recDir, endsWith('/ben_eng_v3'));
      expect(hybridResolved.detPackId, 'ben_eng_v2');
      expect(hybridResolved.detDir, endsWith('/ben_eng_v2'));
      expect(hybridResolved.layoutPackId, 'ben_eng_v3');
      expect(hybridResolved.layoutDir, endsWith('/ben_eng_v3'));

      // A future pack with a detector+layout wins detector/layout
      // resolution by version, while the recognizer still defaults to v2
      // and an explicit detector preference overrides the auto-detection.
      await writePack(
        const OcrPackManifest(
          id: 'ben_eng_v99',
          name: 'Future Bangla pack',
          version: '99.0.0',
          languages: ['ben', 'eng'],
          detFile: 'det.onnx',
          recFile: 'rec.onnx',
          dictFile: 'bn_dict.txt',
          layoutFile: 'layout.onnx',
        ),
      );
      final futureResolved = await manager.resolveOnnxPackDirs('ben+eng');
      expect(futureResolved, isNotNull);
      expect(futureResolved!.detPackId, 'ben_eng_v99');
      expect(futureResolved.layoutPackId, 'ben_eng_v99');
      expect(futureResolved.recPackId, 'ben_eng_v2');

      final detOverrideResolved = await manager.resolveOnnxPackDirs(
        'ben+eng',
        preferredRecPackId: 'ben_eng_v3',
        preferredDetPackId: 'ben_eng_v2',
      );
      expect(detOverrideResolved, isNotNull);
      expect(detOverrideResolved!.detPackId, 'ben_eng_v2');
      expect(detOverrideResolved.recPackId, 'ben_eng_v3');
      expect(detOverrideResolved.layoutPackId, 'ben_eng_v99');
    } finally {
      await modelsDir.delete(recursive: true);
      await legacyDir.delete(recursive: true);
    }
  });
}
