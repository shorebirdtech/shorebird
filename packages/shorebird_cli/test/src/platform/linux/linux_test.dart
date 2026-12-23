import 'dart:io';

import 'package:pub_semver/pub_semver.dart';
import 'package:shorebird_cli/src/flutter_version_constraints.dart';
import 'package:shorebird_cli/src/platform/linux/linux.dart';
import 'package:test/test.dart';
import '../../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group('linux', () {
    group('minimumSupportedLinuxFlutterVersion', () {
      test('is 3.27.4', () {
        expect(minimumSupportedLinuxFlutterVersion, equals(Version(3, 27, 4)));
      });
    });

    group('versionFromLinuxBundle', () {
      late Directory bundleRoot;
      late Linux linux;

      setUp(() {
        bundleRoot = Directory.systemTemp.createTempSync();
        linux = Linux();
      });

      group('when json file does not exist', () {
        test('throws exception', () {
          expect(
            () => linux.versionFromLinuxBundle(bundleRoot: bundleRoot),
            throwsA(
              isA<Exception>().having(
                (e) => '$e',
                'message',
                equals(
                  '''Exception: Version file not found in Linux bundle (expected at ${linux.linuxBundleVersionFile(bundleRoot).path})''',
                ),
              ),
            ),
          );
        });
      });

      group('when json file exists', () {
        const jsonContent = '''
{
  "app_name": "linux_sandbox",
  "version": "1.0.0",
  "build_number": "9",
  "package_name": "linux_sandbox"
}
''';

        setUp(() {
          linux.linuxBundleVersionFile(bundleRoot)
            ..createSync(recursive: true)
            ..writeAsStringSync(jsonContent);
        });

        test('returns expected version', () {
          expect(
            linux.versionFromLinuxBundle(bundleRoot: bundleRoot),
            equals('1.0.0+9'),
          );
        });

        test('returns only the version when there is no build number', () {
          // What Flutter writes for `version: 1.0.0`.
          linux
              .linuxBundleVersionFile(bundleRoot)
              .writeAsStringSync('{"app_name": "app", "version": "1.0.0"}');
          expect(
            linux.versionFromLinuxBundle(bundleRoot: bundleRoot),
            equals('1.0.0'),
          );
        });

        test('throws an Exception when there is no version', () {
          linux
              .linuxBundleVersionFile(bundleRoot)
              .writeAsStringSync('{"app_name": "app"}');
          expect(
            () => linux.versionFromLinuxBundle(bundleRoot: bundleRoot),
            throwsA(
              isA<Exception>().having(
                (e) => '$e',
                'message',
                contains('No version found in'),
              ),
            ),
          );
        });
      });
    });
  });
}
