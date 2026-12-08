import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:optilect/core/models/scan_project.dart';
import 'package:optilect/core/services/inference_log_service.dart';
import 'package:optilect/core/services/preferences_service.dart';
import 'package:optilect/features/ocr/data/inference_session_log.dart';
import 'package:optilect/features/ocr/data/ocr_model_manager.dart';
import 'package:optilect/features/ocr/data/ocr_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('PreferencesService inference logging flag', () {
    test('defaults to off and persists when changed', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = PreferencesService(prefs);

      expect(service.inferenceLoggingEnabled, isFalse);
      await service.setInferenceLoggingEnabled(true);
      expect(service.inferenceLoggingEnabled, isTrue);
      await service.setInferenceLoggingEnabled(false);
      expect(service.inferenceLoggingEnabled, isFalse);
    });
  });

  group('InferenceLogService', () {
    late Directory tempDir;
    late PreferencesService prefs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = PreferencesService(await SharedPreferences.getInstance());
      tempDir = await Directory.systemTemp.createTemp('optilect_logs_');
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    InferenceLogService makeService() => InferenceLogService(
          prefs,
          logsDirProvider: () async => tempDir,
        );

    test('does not write while disabled; writes/lists/deletes when enabled',
        () async {
      final service = makeService();
      final startedAt = DateTime(2026, 12, 8, 11, 37, 5);

      // Disabled by default: no file is created.
      final skipped = await service.writeEntry(
        'optilect-inference-log v1\nsummary=first\n',
        summary: 'first',
        startedAt: startedAt,
      );
      expect(skipped, isNull);
      expect(await tempDir.list().toList(), isEmpty);

      await prefs.setInferenceLoggingEnabled(true);
      final entry = await service.writeEntry(
        'optilect-inference-log v1\nsummary=saved summary\n',
        summary: 'saved summary',
        startedAt: startedAt,
      );
      expect(entry, isNotNull);
      expect(entry!.name, 'inference_20261208_113705.txt');
      expect(await entry.file.readAsString(), contains('summary=saved summary'));

      final listed = await service.listEntries();
      expect(listed, hasLength(1));
      expect(listed.single.summary, 'saved summary');

      await service.deleteEntry(entry);
      expect(await service.listEntries(), isEmpty);
    });

    test('existing logs survive disabling logging', () async {
      final service = makeService();
      await prefs.setInferenceLoggingEnabled(true);
      await service.writeEntry(
        'optilect-inference-log v1\nsummary=kept\n',
        summary: 'kept',
        startedAt: DateTime(2026, 12, 8, 11, 38, 0),
      );
      await prefs.setInferenceLoggingEnabled(false);

      final listed = await service.listEntries();
      expect(listed, hasLength(1));
      expect(listed.single.summary, 'kept');
    });
  });

  test('buildInferenceSessionLog renders header, blocks, lines and text', () {
    const line = OcrLine(
      text: 'Hello world',
      startOffset: 0,
      endOffset: 11,
      box: NormalizedRect(left: 0.1, top: 0.2, width: 0.3, height: 0.05),
    );
    const block = LayoutBlock(
      type: 'text',
      readingOrder: 0,
      box: NormalizedRect(left: 0.05, top: 0.1, width: 0.45, height: 0.3),
      text: 'Hello world\nSecond line',
    );
    final log = buildInferenceSessionLog(
      startedAt: DateTime(2026, 12, 8, 11, 37, 5),
      durationMs: 1234,
      imagePath: '/tmp/page.png',
      language: 'ben+eng',
      engine: 'onnx',
      result: OcrResultLogData.fromResult(
        OcrResult(
          text: 'Hello world\nSecond line',
          lines: [line],
          layoutBlocks: [block],
        ),
        'ONNX det=ben_eng_v2 rec=ben_eng_v2 layout=ben_eng_v3',
      ),
      pack: const ResolvedOnnxPack(
        detDir: '/models/ben_eng_v2',
        recDir: '/models/ben_eng_v2',
        layoutDir: '/models/ben_eng_v3',
        detPackId: 'ben_eng_v2',
        recPackId: 'ben_eng_v2',
        layoutPackId: 'ben_eng_v3',
      ),
    );

    expect(log, contains('optilect-inference-log v1'));
    expect(log, contains('duration_ms=1234'));
    expect(log, contains('language=ben+eng'));
    expect(log, contains('engine=onnx'));
    expect(log, contains('summary=ONNX det=ben_eng_v2'));
    expect(log, contains('det_pack=ben_eng_v2'));
    expect(log, contains('layout_pack=ben_eng_v3'));
    expect(log, contains('--- layout blocks (1) ---'));
    expect(log, contains('[#0 type=text order=0 noise=false'));
    expect(log, contains('box=(0.050,0.100,0.500,0.400)'));
    expect(log, contains('--- lines (1) ---'));
    expect(log, contains('(0.100,0.200,0.400,0.250) Hello world'));
    expect(log, contains('--- text'));
    expect(log, contains('Hello world\nSecond line'));
  });
}
