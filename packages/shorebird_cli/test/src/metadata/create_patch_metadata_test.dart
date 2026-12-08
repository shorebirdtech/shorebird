// cspell:words movz cstring
import 'dart:convert';

import 'package:macho/macho.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_analysis.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';
import '../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group(CreatePatchMetadata, () {
    test('can be (de)serialized', () {
      const metadata = CreatePatchMetadata(
        releasePlatform: ReleasePlatform.android,
        usedIgnoreAssetChangesFlag: false,
        hasAssetChanges: false,
        usedIgnoreNativeChangesFlag: false,
        hasNativeChanges: false,
        inferredReleaseVersion: false,
        isSigned: false,
        linkPercentage: 99.9,
        attemptedAssetBytes: 4096,
        environment: BuildEnvironmentMetadata(
          flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
          operatingSystem: 'macos',
          operatingSystemVersion: '1.2.3',
          shorebirdVersion: '4.5.6',
          shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
          usesShorebirdCodePushPackage: false,
          xcodeVersion: '15.0',
        ),
      );
      expect(
        CreatePatchMetadata.fromJson(metadata.toJson()).toJson(),
        equals(metadata.toJson()),
      );
      expect(metadata.toJson()['native_diff_summary'], isNull);
    });

    test(
      'serializes privacy-safe native_diff_summary when Mach-O diffs occur '
      'and excludes symbols, strings, sections, and paths',
      () {
        const secretPath =
            'Products/Applications/SecretApp.app/Frameworks/'
            'ProprietarySDK.framework/ProprietarySDK';
        const secretSymbol = '_SuperSecretPaymentHandler';
        const secretCString = 'sk_live_secret_token_12345';
        const secretSection = '__DATA,__secret_sect';

        const diff = AppleFileSetDiff(
          addedPaths: {},
          removedPaths: {},
          changedPaths: {secretPath},
          machODiffResults: {
            secretPath: MachODiffResult(
              differences: [
                MachODifference(
                  kind: MachODifferenceKind.functionCodeChanged,
                  description: 'Function code changed in $secretSymbol',
                  codeDiff: MachOCodeDiff(
                    oldRegion: [
                      MachOCanonicalInstruction(
                        address: 0,
                        tokens: 'movz,x0,#0x1,',
                      ),
                    ],
                    newRegion: [
                      MachOCanonicalInstruction(
                        address: 0,
                        tokens: 'movz,x0,#0x2,',
                      ),
                    ],
                  ),
                ),
                MachODifference(
                  kind: MachODifferenceKind.cstringLiteralChanged,
                  description:
                      'C string literal changed in $secretSection: '
                      '$secretCString',
                ),
                MachODifference(
                  kind: MachODifferenceKind.dataChanged,
                  description: 'Data section payload changed: $secretSection',
                ),
                MachODifference(
                  kind: MachODifferenceKind.debugPathChanged,
                  description: 'Debug path changed: /Users/secret/src/app.m',
                ),
                MachODifference(
                  kind: MachODifferenceKind.uuidChanged,
                  description: 'UUID changed: 0000 -> 1111',
                ),
              ],
            ),
          },
        );

        const emptyDiff = AppleFileSetDiff(
          addedPaths: {},
          removedPaths: {},
          changedPaths: {secretPath},
        );
        expect(
          emptyDiff.nativeDiffSummary(nativeDiff: emptyDiff, warnedOnly: false),
          isNull,
        );

        final summary = diff.nativeDiffSummary(
          nativeDiff: diff,
          warnedOnly: true,
        );
        expect(summary, isNotNull);

        final metadata = CreatePatchMetadata.forTest(
          releasePlatform: ReleasePlatform.ios,
          hasNativeChanges: true,
          nativeDiffSummary: summary,
        );

        final json = metadata.toJson();
        expect(CreatePatchMetadata.fromJson(json).toJson(), equals(json));

        final encoded = jsonEncode(json);
        final serializedSummary = json['native_diff_summary'] as Json;
        expect(
          serializedSummary.keys.toSet(),
          equals({
            'breaking_counts',
            'safe_counts',
            'is_layout_noise_only',
            'warned_only',
          }),
        );
        expect(serializedSummary['is_layout_noise_only'], isA<bool>());
        expect(serializedSummary['is_layout_noise_only'], isFalse);
        expect(serializedSummary['warned_only'], isA<bool>());
        expect(serializedSummary['warned_only'], isTrue);

        final validKindNames = MachODifferenceKind.values
            .map((k) => k.name)
            .toSet();
        final breakingCounts = serializedSummary['breaking_counts'] as Json;
        final safeCounts = serializedSummary['safe_counts'] as Json;
        expect(
          breakingCounts,
          equals({
            'functionCodeChanged': 1,
            'cstringLiteralChanged': 1,
            'dataChanged': 1,
          }),
        );
        expect(
          safeCounts,
          equals({'debugPathChanged': 1, 'uuidChanged': 1}),
        );
        for (final counts in [breakingCounts, safeCounts]) {
          for (final entry in counts.entries) {
            expect(validKindNames, contains(entry.key));
            expect(entry.value, isA<int>());
          }
        }

        expect(encoded, isNot(contains(secretPath)));
        expect(encoded, isNot(contains('ProprietarySDK')));
        expect(encoded, isNot(contains(secretSymbol)));
        expect(encoded, isNot(contains(secretCString)));
        expect(encoded, isNot(contains(secretSection)));
      },
    );

    group('copyWith', () {
      test('creates a copy with the same fields', () {
        const metadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.android,
          usedIgnoreAssetChangesFlag: false,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: false,
          hasNativeChanges: false,
          inferredReleaseVersion: false,
          isSigned: false,
          linkPercentage: 99.9,
          environment: BuildEnvironmentMetadata(
            flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
            operatingSystem: 'macos',
            operatingSystemVersion: '1.2.3',
            shorebirdVersion: '4.5.6',
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
            xcodeVersion: '15.0',
          ),
        );

        expect(metadata.copyWith(), equals(metadata));
      });

      test('creates a copy with the given fields replaced', () {
        const metadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.android,
          usedIgnoreAssetChangesFlag: false,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: false,
          hasNativeChanges: false,
          inferredReleaseVersion: false,
          isSigned: true,
          linkPercentage: 99.9,
          environment: BuildEnvironmentMetadata(
            flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
            operatingSystem: 'macos',
            operatingSystemVersion: '1.2.3',
            shorebirdVersion: '4.5.6',
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
            xcodeVersion: '15.0',
          ),
        );

        final newMetadata = metadata.copyWith(
          releasePlatform: ReleasePlatform.ios,
          usedIgnoreAssetChangesFlag: true,
          hasAssetChanges: true,
          usedIgnoreNativeChangesFlag: true,
          hasNativeChanges: true,
          linkPercentage: 99.8,
          attemptedAssetBytes: 2048,
          nativeDiffSummary: const {
            'breaking_counts': {'dataChanged': 1},
            'safe_counts': <String, int>{},
            'is_layout_noise_only': true,
            'warned_only': true,
          },
          environment: const BuildEnvironmentMetadata(
            flutterRevision: 'asdf',
            operatingSystem: 'windows',
            operatingSystemVersion: '11',
            shorebirdVersion: '1.2.3',
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
            xcodeVersion: '14.0',
          ),
        );

        expect(
          newMetadata,
          equals(
            const CreatePatchMetadata(
              releasePlatform: ReleasePlatform.ios,
              usedIgnoreAssetChangesFlag: true,
              hasAssetChanges: true,
              usedIgnoreNativeChangesFlag: true,
              hasNativeChanges: true,
              inferredReleaseVersion: false,
              isSigned: true,
              linkPercentage: 99.8,
              attemptedAssetBytes: 2048,
              nativeDiffSummary: {
                'breaking_counts': {'dataChanged': 1},
                'safe_counts': <String, int>{},
                'is_layout_noise_only': true,
                'warned_only': true,
              },
              environment: BuildEnvironmentMetadata(
                flutterRevision: 'asdf',
                operatingSystem: 'windows',
                operatingSystemVersion: '11',
                shorebirdVersion: '1.2.3',
                shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                usesShorebirdCodePushPackage: false,
                xcodeVersion: '14.0',
              ),
            ),
          ),
        );
      });
    });

    group('equatable', () {
      test('two metadatas with the same properties are equal', () {
        const metadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.android,
          usedIgnoreAssetChangesFlag: false,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: false,
          hasNativeChanges: false,
          inferredReleaseVersion: false,
          linkPercentage: 99.9,
          isSigned: true,
          environment: BuildEnvironmentMetadata(
            flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
            operatingSystem: 'macos',
            operatingSystemVersion: '1.2.3',
            shorebirdVersion: '4.5.6',
            xcodeVersion: '15.0',
            usesShorebirdCodePushPackage: false,
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
          ),
        );
        const otherMetadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.android,
          usedIgnoreAssetChangesFlag: false,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: false,
          hasNativeChanges: false,
          inferredReleaseVersion: false,
          isSigned: true,
          linkPercentage: 99.9,
          environment: BuildEnvironmentMetadata(
            flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
            operatingSystem: 'macos',
            operatingSystemVersion: '1.2.3',
            shorebirdVersion: '4.5.6',
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
            xcodeVersion: '15.0',
          ),
        );
        expect(metadata, equals(otherMetadata));
      });

      test('two metadatas with different properties are not equal', () {
        const metadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.android,
          usedIgnoreAssetChangesFlag: false,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: false,
          hasNativeChanges: false,
          isSigned: true,
          inferredReleaseVersion: false,
          environment: BuildEnvironmentMetadata(
            flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
            operatingSystem: 'macos',
            operatingSystemVersion: '1.2.3',
            shorebirdVersion: '4.5.6',
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
            xcodeVersion: '15.0',
          ),
        );
        const otherMetadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.ios,
          usedIgnoreAssetChangesFlag: false,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: false,
          hasNativeChanges: false,
          isSigned: false,
          inferredReleaseVersion: false,
          environment: BuildEnvironmentMetadata(
            flutterRevision: '853d13d954df3b6e9c2f07b72062f33c52a9a64b',
            operatingSystem: 'macos',
            operatingSystemVersion: '1.2.3',
            shorebirdVersion: '4.5.6',
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
            xcodeVersion: '15.0',
          ),
        );
        expect(metadata, isNot(equals(otherMetadata)));
      });
    });
  });
}
