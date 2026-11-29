import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

final ocrModelManagerProvider = Provider<OcrModelManager>(
  (ref) => OcrModelManager(),
);

/// Downloads and manages optional high-accuracy `tessdata_best` models.
class OcrModelManager {
  OcrModelManager({
    this.baseUrl = defaultBaseUrl,
    Future<Directory> Function()? tessdataDirProvider,
  }) : _tessdataDirProvider = tessdataDirProvider;

  static const defaultBaseUrl =
      'https://github.com/tesseract-ocr/tessdata_best/raw/main';
  static const defaultOnnxBaseUrl =
      'https://github.com/Afnankabiro/OptiLect/releases/download/onnx-models-v1';
  static const onnxModelFiles = ['det.onnx', 'rec.onnx', 'bn_dict.txt'];

  static const supportedModels = <String, String>{
    'ben': 'Bangla (High Accuracy)',
    'eng': 'English (High Accuracy)',
  };

  final String baseUrl;
  final Future<Directory> Function()? _tessdataDirProvider;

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
    final client = HttpClient();
    try {
      final request = await client.getUrl(uri);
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
      client.close();
    }
  }

  Future<void> deleteModel(String langCode) async {
    final dir = await _tessdataDir();
    final file = File('${dir.path}/$langCode.traineddata');
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<Directory> getOnnxDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/onnx_models');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<bool> isOnnxReady() async {
    final dir = await getOnnxDir();
    for (final name in onnxModelFiles) {
      final f = File('${dir.path}/$name');
      if (!await f.exists() || await f.length() == 0) return false;
    }
    return true;
  }

  Future<void> downloadOnnxModels({
    String onnxBaseUrl = defaultOnnxBaseUrl,
    void Function(double progress)? onProgress,
  }) async {
    final dir = await getOnnxDir();
    final client = HttpClient();
    try {
      for (var i = 0; i < onnxModelFiles.length; i++) {
        final name = onnxModelFiles[i];
        final destFile = File('${dir.path}/$name');
        final tempFile = File('${dir.path}/$name.part');
        final uri = Uri.parse('$onnxBaseUrl/$name');
        final req = await client.getUrl(uri);
        final res = await req.close();
        if (res.statusCode != 200) {
          throw HttpException('Failed $name (HTTP ${res.statusCode})', uri: uri);
        }
        final total = res.contentLength;
        var received = 0;
        final sink = tempFile.openWrite();
        try {
          await for (final chunk in res) {
            sink.add(chunk);
            received += chunk.length;
            if (total > 0 && onProgress != null) {
              final fileFrac = (received / total).clamp(0.0, 1.0);
              onProgress((i + fileFrac) / onnxModelFiles.length);
            }
          }
        } finally {
          await sink.close();
        }
        if (await destFile.exists()) await destFile.delete();
        await tempFile.rename(destFile.path);
      }
    } finally {
      client.close();
    }
  }

  Future<void> deleteOnnxModels() async {
    final dir = await getOnnxDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
