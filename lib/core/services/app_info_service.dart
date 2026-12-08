import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final appInfoServiceProvider = Provider<AppInfoService>((ref) {
  return AppInfoService();
});

class AppVersionInfo {
  const AppVersionInfo({
    required this.versionName,
    required this.gitCommit,
    required this.isRelease,
  });

  final String versionName;
  final String gitCommit;
  final bool isRelease;

  /// Returns `v1.0.0` for release builds, or `commit <sha>` for non-release builds.
  String get subtitleVersion =>
      isRelease ? 'v$versionName' : 'commit $gitCommit';

  /// Returns `1.0.0` for release builds, or `commit <sha>` for non-release builds.
  String get dialogVersion =>
      isRelease ? versionName : 'commit $gitCommit';
}

/// Resolves app version name (from pubspec/Android BuildConfig) and git commit.
class AppInfoService {
  static const _channel = MethodChannel('com.optilect/app_info');
  static const _envCommit =
      String.fromEnvironment('GIT_COMMIT', defaultValue: 'dev');
  static const _envVersion =
      String.fromEnvironment('APP_VERSION', defaultValue: '1.0.0');

  Future<AppVersionInfo> getVersionInfo() async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>('getAppInfo');
        if (raw != null) {
          return AppVersionInfo(
            versionName: (raw['versionName'] as String?) ?? _envVersion,
            gitCommit: (raw['gitCommit'] as String?) ?? _envCommit,
            isRelease: (raw['isRelease'] as bool?) ?? kReleaseMode,
          );
        }
      } catch (_) {
        // Fall back to compile-time defaults (e.g. in unit/widget tests).
      }
    }
    return const AppVersionInfo(
      versionName: _envVersion,
      gitCommit: _envCommit,
      isRelease: kReleaseMode,
    );
  }
}
