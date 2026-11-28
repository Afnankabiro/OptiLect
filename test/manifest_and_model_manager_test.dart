import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/features/ocr/data/ocr_model_manager.dart';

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
}
