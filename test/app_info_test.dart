import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/core/services/app_info_service.dart';

void main() {
  test('AppVersionInfo shows version on release and commit on non-release', () {
    const releaseInfo = AppVersionInfo(
      versionName: '1.0.0',
      gitCommit: 'abc1234',
      isRelease: true,
    );
    expect(releaseInfo.subtitleVersion, 'v1.0.0');
    expect(releaseInfo.dialogVersion, '1.0.0');

    const debugInfo = AppVersionInfo(
      versionName: '1.0.0',
      gitCommit: 'abc1234',
      isRelease: false,
    );
    expect(debugInfo.subtitleVersion, 'commit abc1234');
    expect(debugInfo.dialogVersion, 'commit abc1234');
  });
}
