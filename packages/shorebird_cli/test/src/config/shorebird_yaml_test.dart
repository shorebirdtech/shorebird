import 'package:checked_yaml/checked_yaml.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:test/test.dart';
import '../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group('ShorebirdYaml', () {
    test('can be deserialized without flavors', () {
      const yaml = '''
app_id: test_app_id
base_url: https://example.com
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.flavors, isNull);
      expect(shorebirdYaml.baseUrl, 'https://example.com');
    });

    test('can be deserialized with flavors', () {
      const yaml = '''
app_id: test_app_id1
flavors:
  development: test_app_id1
  production: test_app_id2
base_url: https://example.com
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, equals('test_app_id1'));
      expect(shorebirdYaml.flavors, {
        'development': 'test_app_id1',
        'production': 'test_app_id2',
      });
      expect(shorebirdYaml.baseUrl, 'https://example.com');
    });

    test('can be deserialized without auto-update', () {
      const yaml = '''
app_id: test_app_id
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.flavors, isNull);
      expect(shorebirdYaml.baseUrl, isNull);
      expect(shorebirdYaml.autoUpdate, isNull);
    });

    test('can be deserialized with auto-update', () {
      const yaml = '''
app_id: test_app_id
auto_update: true
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.flavors, isNull);
      expect(shorebirdYaml.baseUrl, isNull);
      expect(shorebirdYaml.autoUpdate, isTrue);
    });

    test('can be deserialized without patch_verification', () {
      const yaml = '''
app_id: test_app_id
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.patchVerification, isNull);
    });

    test('can be deserialized with patch_verification: strict', () {
      const yaml = '''
app_id: test_app_id
patch_verification: strict
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.patchVerification, PatchVerification.strict);
    });

    test('can be deserialized with patch_verification: install_only', () {
      const yaml = '''
app_id: test_app_id
patch_verification: install_only
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.patchVerification, PatchVerification.installOnly);
    });

    test('throws when patch_verification has invalid value', () {
      const yaml = '''
app_id: test_app_id
patch_verification: invalid_value
''';
      expect(
        () => checkedYamlDecode(yaml, (m) => ShorebirdYaml.fromJson(m!)),
        throwsA(
          isA<ParsedYamlException>().having(
            (e) => e.message,
            'message',
            contains('patch_verification'),
          ),
        ),
      );
    });

    test('can be deserialized without crash_reporting', () {
      const yaml = '''
app_id: test_app_id
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.crashReporting, isNull);
    });

    test('can be deserialized with crash_reporting: true', () {
      const yaml = '''
app_id: test_app_id
crash_reporting: true
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.crashReporting, isTrue);
    });

    test('can be deserialized with crash_reporting: false', () {
      const yaml = '''
app_id: test_app_id
crash_reporting: false
''';
      final shorebirdYaml = checkedYamlDecode(
        yaml,
        (m) => ShorebirdYaml.fromJson(m!),
      );
      expect(shorebirdYaml.appId, 'test_app_id');
      expect(shorebirdYaml.crashReporting, isFalse);
    });

    test('throws when crash_reporting has non-boolean value', () {
      const yaml = '''
app_id: test_app_id
crash_reporting: yes
''';
      expect(
        () => checkedYamlDecode(yaml, (m) => ShorebirdYaml.fromJson(m!)),
        throwsA(
          isA<ParsedYamlException>().having(
            (e) => e.message,
            'message',
            contains('crash_reporting'),
          ),
        ),
      );
    });

    test('serializes crash_reporting to json', () {
      const shorebirdYaml = ShorebirdYaml(
        appId: 'test_app_id',
        crashReporting: false,
      );
      expect(shorebirdYaml.toJson()['crash_reporting'], isFalse);
    });

    group('assets', () {
      test('defaultAssetWarnSizeBytes is 5 MiB', () {
        expect(defaultAssetWarnSizeBytes, equals(5 * 1024 * 1024));
      });

      test('is null when omitted', () {
        const yaml = '''
app_id: test_app_id
''';
        final shorebirdYaml = checkedYamlDecode(
          yaml,
          (m) => ShorebirdYaml.fromJson(m!),
        );
        expect(shorebirdYaml.assets, isNull);
      });

      test('parses empty assets block with null fields', () {
        const yaml = '''
app_id: test_app_id
assets: {}
''';
        final shorebirdYaml = checkedYamlDecode(
          yaml,
          (m) => ShorebirdYaml.fromJson(m!),
        );
        expect(shorebirdYaml.assets, isNotNull);
        expect(shorebirdYaml.assets!.ignore, isNull);
        expect(shorebirdYaml.assets!.warnSizeBytes, isNull);
        expect(shorebirdYaml.assets!.maxSizeBytes, isNull);
      });

      test('parses ignore, warn_size_bytes, and max_size_bytes', () {
        const yaml = '''
app_id: test_app_id
assets:
  ignore:
    - "*.bin"
    - "assets/maps/**"
    - "assets/large.db"
  warn_size_bytes: 1048576
  max_size_bytes: 10485760
''';
        final shorebirdYaml = checkedYamlDecode(
          yaml,
          (m) => ShorebirdYaml.fromJson(m!),
        );
        expect(shorebirdYaml.assets, isNotNull);
        expect(
          shorebirdYaml.assets!.ignore,
          equals(['*.bin', 'assets/maps/**', 'assets/large.db']),
        );
        expect(shorebirdYaml.assets!.warnSizeBytes, equals(1048576));
        expect(shorebirdYaml.assets!.maxSizeBytes, equals(10485760));
        expect(shorebirdYaml.toJson()['assets'], {
          'ignore': ['*.bin', 'assets/maps/**', 'assets/large.db'],
          'warn_size_bytes': 1048576,
          'max_size_bytes': 10485760,
        });
      });

      test('rejects unrecognized keys in assets', () {
        const yaml = '''
app_id: test_app_id
assets:
  unknown_key: true
''';
        expect(
          () => checkedYamlDecode(yaml, (m) => ShorebirdYaml.fromJson(m!)),
          throwsA(
            isA<ParsedYamlException>().having(
              (e) => e.message,
              'message',
              contains('unknown_key'),
            ),
          ),
        );
      });

      test('throws when warn_size_bytes has non-numeric value', () {
        const yaml = '''
app_id: test_app_id
assets:
  warn_size_bytes: large
''';
        expect(
          () => checkedYamlDecode(yaml, (m) => ShorebirdYaml.fromJson(m!)),
          throwsA(
            isA<ParsedYamlException>().having(
              (e) => e.message,
              'message',
              contains('warn_size_bytes'),
            ),
          ),
        );
      });

      test('throws when ignore is not a list of strings', () {
        const yaml = '''
app_id: test_app_id
assets:
  ignore: assets/maps/**
''';
        expect(
          () => checkedYamlDecode(yaml, (m) => ShorebirdYaml.fromJson(m!)),
          throwsA(
            isA<ParsedYamlException>().having(
              (e) => e.message,
              'message',
              contains('ignore'),
            ),
          ),
        );
      });
    });

    group('AppIdExtension', () {
      test('getAppId returns base app id when no flavor is provided', () {
        const shorebirdYaml = ShorebirdYaml(appId: 'test_app_id');
        expect(shorebirdYaml.getAppId(), 'test_app_id');
      });

      test('getAppId returns base app id when flavor is not found', () {
        const shorebirdYaml = ShorebirdYaml(
          appId: 'test_app_id',
          flavors: {
            'development': 'test_app_id1',
            'production': 'test_app_id2',
          },
        );
        expect(shorebirdYaml.getAppId(flavor: 'staging'), 'test_app_id');
      });

      test('getAppId returns app id for flavor', () {
        const shorebirdYaml = ShorebirdYaml(
          appId: 'test_app_id',
          flavors: {
            'development': 'test_app_id1',
            'production': 'test_app_id2',
          },
        );
        expect(shorebirdYaml.getAppId(flavor: 'development'), 'test_app_id1');
        expect(shorebirdYaml.getAppId(flavor: 'production'), 'test_app_id2');
      });

      group('unknownFlavorError', () {
        const flavoredYaml = ShorebirdYaml(
          appId: 'test_app_id',
          flavors: {
            'development': 'test_app_id1',
            'production': 'test_app_id2',
          },
        );

        test('is null when no flavor is given', () {
          expect(flavoredYaml.unknownFlavorError(null), isNull);
          expect(
            const ShorebirdYaml(appId: 'test_app_id').unknownFlavorError(null),
            isNull,
          );
        });

        test('is null for a defined flavor', () {
          expect(flavoredYaml.unknownFlavorError('production'), isNull);
        });

        test('lists the defined flavors for an unknown flavor', () {
          expect(
            flavoredYaml.unknownFlavorError('staging'),
            equals(
              'This project does not have a flavor named "staging". Pass one '
              'of: development, production (from "flavors" in '
              'shorebird.yaml).',
            ),
          );
        });

        test('explains when the project has no flavors', () {
          expect(
            const ShorebirdYaml(
              appId: 'test_app_id',
            ).unknownFlavorError('staging'),
            contains('does not have any flavors defined'),
          );
        });
      });
    });
  });
}
