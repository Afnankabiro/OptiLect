import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:optilect/core/models/scan_project.dart';
import 'package:optilect/core/services/preferences_service.dart';
import 'package:optilect/core/services/scan_storage_service.dart';
import 'package:optilect/features/capture/data/page_import_service.dart';
import 'package:optilect/main.dart';

class _FakeScanStorageService extends ScanStorageService {
  @override
  Future<List<ScanProject>> listProjects() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const safChannel = MethodChannel('com.optilect/saf_picker');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(safChannel, null);
  });

  testWidgets('HomeScreen + button shows Camera, SAF images, and PDF options',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          preferencesServiceProvider.overrideWithValue(
            PreferencesService(prefs),
          ),
          scanStorageServiceProvider.overrideWithValue(
            _FakeScanStorageService(),
          ),
        ],
        child: const OptiLectApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();

    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Add images from Files (SAF)'), findsOneWidget);
    expect(find.text('Import PDF from Files (SAF)'), findsOneWidget);
  });

  test('PageImportService imports SAF images and PDFs with sequential indices',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('optilect_import_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final src1 = File('${tempDir.path}/src1.jpg')..writeAsBytesSync([1, 2, 3]);
    final src2 = File('${tempDir.path}/src2.jpg')..writeAsBytesSync([4, 5, 6]);
    final pdfPage = File('${tempDir.path}/pdf_p1.jpg')
      ..writeAsBytesSync([7, 8, 9]);
    final projectDir = Directory('${tempDir.path}/project')..createSync();

    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(safChannel, (MethodCall call) async {
      calls.add(call.method);
      if (call.method == 'pickImages') {
        return [src1.path, src2.path];
      }
      if (call.method == 'pickPdfs') {
        return [pdfPage.path];
      }
      return null;
    });

    final imgPages = await PageImportService.importFromSaf(
      source: ImportSource.safImages,
      projectDir: projectDir,
      startIndex: 0,
    );
    expect(calls, ['pickImages']);
    expect(imgPages.length, 2);
    expect(imgPages[0].pageIndex, 0);
    expect(imgPages[1].pageIndex, 1);
    expect(File(imgPages[0].originalImagePath).existsSync(), isTrue);
    expect(src1.existsSync(), isFalse);

    final pdfPages = await PageImportService.importFromSaf(
      source: ImportSource.safPdf,
      projectDir: projectDir,
      startIndex: 2,
    );
    expect(calls, ['pickImages', 'pickPdfs']);
    expect(pdfPages.length, 1);
    expect(pdfPages[0].pageIndex, 2);
    expect(File(pdfPages[0].originalImagePath).existsSync(), isTrue);
    expect(pdfPage.existsSync(), isFalse);
  });
}
