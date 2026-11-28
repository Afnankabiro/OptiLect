import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:optilect/core/models/scan_project.dart';
import 'package:optilect/core/services/preferences_service.dart';
import 'package:optilect/core/services/scan_storage_service.dart';
import 'package:optilect/main.dart';

class _FakeScanStorageService extends ScanStorageService {
  @override
  Future<List<ScanProject>> listProjects() async => const [];
}

void main() {
  testWidgets('OptiLectApp renders home screen', (WidgetTester tester) async {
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

    expect(find.text('OptiLect'), findsOneWidget);
    expect(find.text('No scans yet'), findsOneWidget);
  });
}
