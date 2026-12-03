// cspell:ignore qwer
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/flutter_build_options.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:test/test.dart';

import '../fakes.dart';
import '../helpers.dart';
import '../matchers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  setUpAll(() {
    registerFallbackValue(FakeFile());
  });

  group('OptionFinder', () {
    late ArgParser argParser;

    setUp(() {
      argParser = ArgParser()
        ..addOption('foo', abbr: 'f')
        ..addOption('bar');
    });

    group('findOption', () {
      group('when option is passed directly', () {
        test('returns value', () {
          final args = ['--foo=value'];
          final argResults = argParser.parse(args);
          expect(
            argResults.findOption('foo', argParser: argParser),
            equals('value'),
          );
        });
      });

      group('when option is missing', () {
        test('returns null', () {
          final args = ['--bar=value'];
          final argResults = argParser.parse(args);
          expect(argResults.findOption('foo', argParser: argParser), isNull);
        });
      });

      group('when option is in rest', () {
        group('when option is passed with full name and equals', () {
          test('returns value', () {
            final args = ['--', '--foo=value'];
            final argResults = argParser.parse(args);
            expect(
              argResults.findOption('foo', argParser: argParser),
              equals('value'),
            );
          });
        });

        group('when option is passed with full name and space', () {
          test('returns value', () {
            final args = ['--', '--foo', 'value', '--bar', 'value2'];
            final argResults = argParser.parse(args);
            expect(
              argResults.findOption('foo', argParser: argParser),
              equals('value'),
            );
          });
        });

        group('when option is passed with abbreviation and equals', () {
          test('returns value', () {
            final args = ['--', '-f=value'];
            final argResults = argParser.parse(args);
            expect(
              argResults.findOption('foo', argParser: argParser),
              equals('value'),
            );
          });
        });

        group('when option is passed with abbreviation and space', () {
          test('returns value', () {
            final args = ['--', '-f', 'value'];
            final argResults = argParser.parse(args);
            expect(
              argResults.findOption('foo', argParser: argParser),
              equals('value'),
            );
          });
        });
      });
    });

    group('flagPresent', () {
      late ArgParser flagParser;

      setUp(() {
        flagParser = ArgParser()..addFlag('obfuscate');
      });

      test('returns true when flag is parsed as true', () {
        final results = flagParser.parse(['--obfuscate']);
        expect(results.flagPresent('obfuscate'), isTrue);
      });

      test('returns false when flag is parsed as false', () {
        final results = flagParser.parse(['--no-obfuscate']);
        expect(results.flagPresent('obfuscate'), isFalse);
      });

      test('returns false when flag is absent', () {
        final results = flagParser.parse([]);
        expect(results.flagPresent('obfuscate'), isFalse);
      });

      test('returns true when flag appears after -- in rest', () {
        final results = flagParser.parse(['--', '--obfuscate']);
        expect(results.flagPresent('obfuscate'), isTrue);
      });

      test('returns true when flag is both parsed and in rest', () {
        final results = flagParser.parse(['--obfuscate', '--', '--obfuscate']);
        expect(results.flagPresent('obfuscate'), isTrue);
      });

      test(
        'returns false when a different flag is in rest but not --name',
        () {
          final results = flagParser.parse(['--', '--no-obfuscate']);
          expect(results.flagPresent('obfuscate'), isFalse);
        },
      );
    });

    group('optionPresent', () {
      late ArgParser optionParser;

      setUp(() {
        optionParser = ArgParser()..addOption('split-debug-info');
      });

      test('returns true when option is parsed with a value', () {
        final results = optionParser.parse(['--split-debug-info=foo']);
        expect(results.optionPresent('split-debug-info'), isTrue);
      });

      test('returns false when option is absent', () {
        final results = optionParser.parse([]);
        expect(results.optionPresent('split-debug-info'), isFalse);
      });

      test('returns true for --name=value after --', () {
        final results = optionParser.parse(['--', '--split-debug-info=foo']);
        expect(results.optionPresent('split-debug-info'), isTrue);
      });

      test('returns true for bare --name after -- (space-separated value)', () {
        final results = optionParser.parse([
          '--',
          '--split-debug-info',
          'foo',
        ]);
        expect(results.optionPresent('split-debug-info'), isTrue);
      });

      test('does not match a similarly-prefixed flag in rest', () {
        final results = optionParser.parse(['--', '--split-debug-info-extra']);
        expect(results.optionPresent('split-debug-info'), isFalse);
      });
    });
  });

  group('forwardedArgs', () {
    late ArgParser parser;

    setUp(() {
      parser = ArgParser()
        ..addMultiOption(
          CommonArguments.dartDefineArg.name,
          help: CommonArguments.dartDefineArg.description,
        )
        ..addMultiOption(
          CommonArguments.dartDefineFromFileArg.name,
          help: CommonArguments.dartDefineFromFileArg.description,
        )
        ..addOption(
          CommonArguments.buildNameArg.name,
          help: CommonArguments.buildNameArg.description,
        )
        ..addOption(
          CommonArguments.buildNumberArg.name,
          help: CommonArguments.buildNumberArg.description,
        )
        ..addOption(
          CommonArguments.splitDebugInfoArg.name,
          help: CommonArguments.splitDebugInfoArg.description,
        )
        ..addOption(
          CommonArguments.exportMethodArg.name,
          help: CommonArguments.exportMethodArg.description,
        )
        ..addOption(
          CommonArguments.exportOptionsPlistArg.name,
          help: CommonArguments.exportOptionsPlistArg.description,
        )
        ..addMultiOption(
          'platforms',
          allowed: ReleaseType.values.map((e) => e.cliName),
        )
        ..addFlag(
          CommonArguments.obfuscateArg.name,
          negatable: false,
        )
        ..addFlag('verbose', abbr: 'v')
        ..addFlutterBuildOptions();
    });

    group('flutter build options', () {
      test('forwards flags given without --', () {
        final result = parser.parse([
          'android',
          '--no-tree-shake-icons',
          '--pub',
          '--ignore-deprecation',
        ]);
        expect(result.forwardedArgs, [
          '--ignore-deprecation',
          '--pub',
          '--no-tree-shake-icons',
        ]);
      });

      test('forwards every value of an option, commas intact', () {
        final result = parser.parse([
          'android',
          '-P',
          'a=1,2',
          '--android-project-arg=b=3',
          '--code-size-directory',
          'sizes',
        ]);
        expect(result.forwardedArgs, [
          '--android-project-arg=a=1,2',
          '--android-project-arg=b=3',
          '--code-size-directory=sizes',
        ]);
      });

      test('keeps args after -- alongside them', () {
        final result = parser.parse([
          'android',
          '--no-pub',
          '--',
          '--extra-gen-snapshot-options=--foo',
        ]);
        expect(result.forwardedArgs, [
          '--extra-gen-snapshot-options=--foo',
          '--no-pub',
        ]);
      });

      test('forwards nothing for options not passed', () {
        final result = parser.parse(['android']);
        expect(result.forwardedArgs, isEmpty);
      });

      test('are hidden from --help', () {
        expect(parser.usage, isNot(contains('tree-shake-icons')));
      });

      test('shows --native-cache with help text', () {
        expect(
          parser.usage,
          matches(
            RegExp(
              r"--native-cache\s+Opt in to Shorebird's local native build "
              r'cache\.',
            ),
          ),
        );
      });

      test('none is registered twice', () {
        final names = flutterBuildOptions.map((o) => o.name);
        expect(names.toSet(), hasLength(names.length));
      });
    });

    test('returns an empty list when rest is empty', () {
      final args = <String>[];
      final result = parser.parse(args);
      expect(result.forwardedArgs, isEmpty);
    });

    test('returns an empty list if no args are forwarded', () {
      final args = ['--verbose'];
      final result = parser.parse(args);
      expect(result.forwardedArgs, isEmpty);
    });

    test('forwards args when a platform is specified via rest', () {
      final args = ['android', '--', '--verbose'];
      final result = parser.parse(args);
      expect(result.forwardedArgs, ['--verbose']);
    });

    test('forwards args when a platform is specified via option', () {
      final args = ['--platforms', 'android', '--', '--verbose'];
      final result = parser.parse(args);
      expect(result.forwardedArgs, ['--verbose']);
    });

    test('does not forward a .dart positional target', () {
      final args = ['android', 'lib/main_prod.dart', '--', '--verbose'];
      final result = parser.parse(args);
      expect(result.forwardedArgs, ['--verbose']);
    });

    test('forwards a .dart path that comes after --', () {
      final args = ['android', '--', 'lib/main_prod.dart'];
      final result = parser.parse(args);
      expect(result.forwardedArgs, ['lib/main_prod.dart']);
    });

    test('forwards args when no platforms are specified', () {
      final args = ['--', '--verbose'];
      final result = parser.parse(args);
      expect(result.forwardedArgs, ['--verbose']);
    });

    group('when dart-define args are provided', () {
      test('forwards dart-define args', () {
        final args = [
          'asdf',
          'qwer',
          '--verbose',
          '--dart-define=foo=bar',
          '--dart-define=bar=baz',
        ];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(4));
        expect(
          result.forwardedArgs,
          containsAll([
            'asdf',
            'qwer',
            '--dart-define=foo=bar',
            '--dart-define=bar=baz',
          ]),
        );
      });
    });

    group('when dart-define-from-file args are provided', () {
      test('forwards dart-define-from-file args', () {
        final args = [
          '--verbose',
          '--dart-define=foo=bar',
          '--dart-define-from-file=bar.json',
          '--',
          '--test',
        ];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(3));
        expect(
          result.forwardedArgs,
          containsAll([
            '--dart-define=foo=bar',
            '--dart-define-from-file=bar.json',
            '--test',
          ]),
        );
      });
    });

    group('when build-name and build-number are provided', () {
      test('forwards build-name and build-number', () {
        final args = [
          '--verbose',
          '--',
          '--build-name=1.2.3',
          '--build-number=4',
        ];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(2));
        expect(
          result.forwardedArgs,
          containsAll(['--build-name=1.2.3', '--build-number=4']),
        );
      });
    });

    group('when build-name and build-number are before the --', () {
      test('forwards build-name and build-number', () {
        final args = ['--verbose', '--build-name=1.2.3', '--build-number=4'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(2));
        expect(
          result.forwardedArgs,
          containsAll(['--build-name=1.2.3', '--build-number=4']),
        );
      });
    });

    group('when split-debug-info is provided before the --', () {
      test('forwards it', () {
        final args = ['--verbose', '--split-debug-info=build/symbols'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(
          result.forwardedArgs,
          contains('--split-debug-info=build/symbols'),
        );
      });
    });

    group('when split-debug-info is provided after the --', () {
      test('forwards it', () {
        final args = ['--verbose', '--', '--split-debug-info=build/symbols'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(
          result.forwardedArgs,
          contains('--split-debug-info=build/symbols'),
        );
      });
    });

    group('when export method is provided before the --', () {
      test('forwards it', () {
        final args = ['--verbose', '--export-method=development'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(result.forwardedArgs, contains('--export-method=development'));
      });
    });

    group('when export method is provided after the --', () {
      test('forwards it', () {
        final args = ['--verbose', '--', '--export-method=development'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(result.forwardedArgs, contains('--export-method=development'));
      });
    });

    group('when export options plist is provided before the --', () {
      test('forwards it', () {
        final args = [
          '--verbose',
          '--export-options-plist=build/ExportOptions.plist',
        ];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(
          result.forwardedArgs,
          contains('--export-options-plist=build/ExportOptions.plist'),
        );
      });
    });

    group('when export options plist is provided after the --', () {
      test('forwards it', () {
        final args = [
          '--verbose',
          '--',
          '--export-options-plist=build/ExportOptions.plist',
        ];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(
          result.forwardedArgs,
          contains('--export-options-plist=build/ExportOptions.plist'),
        );
      });
    });

    group('when --obfuscate flag is provided', () {
      test('forwards it', () {
        final args = ['--verbose', '--obfuscate'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, hasLength(1));
        expect(result.forwardedArgs, contains('--obfuscate'));
      });
    });

    group('when --obfuscate flag is not provided', () {
      test('does not forward it', () {
        final args = ['--verbose'];
        final result = parser.parse(args);
        expect(result.forwardedArgs, isNot(contains('--obfuscate')));
      });
    });
  });

  group('CodeSign', () {
    final cryptoFixturesBasePath = p.join(fixturesDirectory, 'crypto');
    final publicKeyFile = File(p.join(cryptoFixturesBasePath, 'public.pem'));

    late ArgParser parser;

    setUp(() {
      parser = ArgParser()
        ..addOption(CommonArguments.publicKeyArg.name)
        ..addOption(CommonArguments.privateKeyArg.name)
        ..addOption(CommonArguments.publicKeyCmd.name)
        ..addOption(CommonArguments.signCmd.name);
    });

    group('getEncodedPublicKey', () {
      late CodeSigner codeSigner;

      setUp(() {
        codeSigner = MockCodeSigner();
        when(
          () => codeSigner.canonicalPublicKeyPem(any()),
        ).thenAnswer(
          (invocation) => invocation.positionalArguments.single as String,
        );
      });

      test('runs --public-key-cmd once per parse', () async {
        final result = parser.parse([
          '--${CommonArguments.publicKeyCmd.name}=print-key',
        ]);
        when(
          () => codeSigner.runPublicKeyCmd(any()),
        ).thenAnswer((_) async => 'pem');
        when(
          () => codeSigner.base64PublicKeyFromPem(
            any(),
            encoding: PatchPublicKeyEncoding.pkcs1,
          ),
        ).thenReturn('encoded-key');

        await runScoped(
          () async {
            expect(
              await result.getEncodedPublicKey(
                encoding: PatchPublicKeyEncoding.pkcs1,
              ),
              equals('encoded-key'),
            );
            expect(
              await result.getEncodedPublicKey(
                encoding: PatchPublicKeyEncoding.pkcs1,
              ),
              equals('encoded-key'),
            );
            expect(await result.resolvePublicKeyPem(), equals('pem'));
            verify(() => codeSigner.runPublicKeyCmd('print-key')).called(1);
          },
          values: {codeSignerRef.overrideWith(() => codeSigner)},
        );
      });

      test('resolves each parse separately', () async {
        final first = parser.parse([
          '--${CommonArguments.publicKeyCmd.name}=print-key',
        ]);
        final second = parser.parse([
          '--${CommonArguments.publicKeyCmd.name}=print-key',
        ]);
        when(
          () => codeSigner.runPublicKeyCmd(any()),
        ).thenAnswer((_) async => 'pem');

        await runScoped(
          () async {
            await first.resolvePublicKeyPem();
            await second.resolvePublicKeyPem();
            verify(() => codeSigner.runPublicKeyCmd('print-key')).called(2);
          },
          values: {codeSignerRef.overrideWith(() => codeSigner)},
        );
      });

      test('returns null when no public key configured', () async {
        final args = <String>[];
        final result = parser.parse(args);

        await runScoped(
          () async {
            final encoded = await result.getEncodedPublicKey(
              encoding: PatchPublicKeyEncoding.pkcs1,
            );
            expect(encoded, isNull);
          },
          values: {codeSignerRef.overrideWith(() => codeSigner)},
        );
      });

      test(
        'returns encoded key from file when public-key-path provided',
        () async {
          final args = [
            '--${CommonArguments.publicKeyArg.name}=${publicKeyFile.path}',
          ];
          final result = parser.parse(args);

          when(
            () => codeSigner.base64PublicKeyFromPem(
              any(),
              encoding: PatchPublicKeyEncoding.pkcs1,
            ),
          ).thenReturn('encoded-key');

          await runScoped(
            () async {
              final encoded = await result.getEncodedPublicKey(
                encoding: PatchPublicKeyEncoding.pkcs1,
              );
              expect(encoded, equals('encoded-key'));
            },
            values: {codeSignerRef.overrideWith(() => codeSigner)},
          );
        },
      );

      test(
        'returns encoded key from cmd when public-key-cmd provided',
        () async {
          final args = ['--${CommonArguments.publicKeyCmd.name}=get-key-cmd'];
          final result = parser.parse(args);

          when(
            () => codeSigner.runPublicKeyCmd(any()),
          ).thenAnswer((_) async => 'pem-key');
          when(
            () => codeSigner.base64PublicKeyFromPem(
              any(),
              encoding: PatchPublicKeyEncoding.pkcs1,
            ),
          ).thenReturn('encoded-key');

          await runScoped(
            () async {
              final encoded = await result.getEncodedPublicKey(
                encoding: PatchPublicKeyEncoding.pkcs1,
              );
              expect(encoded, equals('encoded-key'));
              verify(() => codeSigner.runPublicKeyCmd('get-key-cmd')).called(1);
              verify(
                () => codeSigner.base64PublicKeyFromPem(
                  'pem-key',
                  encoding: PatchPublicKeyEncoding.pkcs1,
                ),
              ).called(1);
            },
            values: {codeSignerRef.overrideWith(() => codeSigner)},
          );
        },
      );

      group('key size', () {
        late ShorebirdLogger logger;
        late ArgResults result;

        setUp(() {
          logger = MockShorebirdLogger();
          result = parser.parse([
            '--${CommonArguments.publicKeyArg.name}=${publicKeyFile.path}',
          ]);
        });

        Future<void> resolve() => runScoped(
          result.warnIfPublicKeyBelowRecommended,
          values: {
            codeSignerRef.overrideWith(() => codeSigner),
            loggerRef.overrideWith(() => logger),
          },
        );

        test('warns once about a key under 3072 bits', () async {
          when(() => codeSigner.publicKeyBits(any())).thenReturn(2048);

          await resolve();
          await resolve();

          verify(
            () => logger.warn(
              any(
                that: allOf(
                  contains('2048-bit RSA'),
                  contains('at least 3072 bits'),
                  contains(
                    '$docsUrl/code-push/guides/patch-signing/',
                  ),
                ),
              ),
            ),
          ).called(1);
        });

        test('says nothing about a 3072-bit key', () async {
          when(() => codeSigner.publicKeyBits(any())).thenReturn(3072);

          await resolve();

          verifyNever(() => logger.warn(any()));
        });

        test('says nothing when the size is unknown', () async {
          when(() => codeSigner.publicKeyBits(any())).thenReturn(null);

          await resolve();

          verifyNever(() => logger.warn(any()));
        });

        test('says nothing when resolving the key for a patch', () async {
          when(() => codeSigner.publicKeyBits(any())).thenReturn(2048);

          await runScoped(
            result.resolvePublicKeyPem,
            values: {
              codeSignerRef.overrideWith(() => codeSigner),
              loggerRef.overrideWith(() => logger),
            },
          );

          verifyNever(() => logger.warn(any()));
        });
      });

      group('when the public key is malformed', () {
        late ShorebirdLogger logger;

        setUp(() {
          logger = MockShorebirdLogger();
          when(
            () => codeSigner.base64PublicKeyFromPem(
              any(),
              encoding: PatchPublicKeyEncoding.pkcs1,
            ),
          ).thenThrow(RangeError('bad key'));
        });

        Future<void> expectInvalidKey(ArgResults result) => runScoped(
          () => expectLater(
            () => result.getEncodedPublicKey(
              encoding: PatchPublicKeyEncoding.pkcs1,
            ),
            exitsWithCode(ExitCode.software),
          ),
          values: {
            codeSignerRef.overrideWith(() => codeSigner),
            loggerRef.overrideWith(() => logger),
          },
        );

        test('names --public-key-path for a bad key file', () async {
          final result = parser.parse([
            '--${CommonArguments.publicKeyArg.name}=${publicKeyFile.path}',
          ]);

          await expectInvalidKey(result);

          verify(
            () => logger.err(
              any(
                that: startsWith(
                  'The --${CommonArguments.publicKeyArg.name} file is not a '
                  'valid public key',
                ),
              ),
            ),
          ).called(1);
        });

        group('when --public-key-path is a private key', () {
          for (final name in ['private.pem', 'private_pkcs1.pem']) {
            test('refuses $name without printing it', () async {
              final privateKeyFile = File(
                p.join(cryptoFixturesBasePath, name),
              );
              final keyLine = const LineSplitter()
                  .convert(privateKeyFile.readAsStringSync())
                  .firstWhere((line) => !line.startsWith('-----'));
              final publicKeyArg =
                  '--${CommonArguments.publicKeyArg.name}='
                  '${privateKeyFile.path}';
              final result = parser.parse([publicKeyArg]);

              await runScoped(
                () => expectLater(
                  () => result.getEncodedPublicKey(
                    encoding: PatchPublicKeyEncoding.pkcs1,
                  ),
                  exitsWithCode(ExitCode.software),
                ),
                // The real signer, so the key is checked, not stubbed.
                values: {
                  codeSignerRef.overrideWith(CodeSigner.new),
                  loggerRef.overrideWith(() => logger),
                },
              );

              final printed = [
                ...verify(() => logger.err(captureAny())).captured,
                ...verify(() => logger.info(captureAny())).captured,
              ].join('\n');
              expect(
                printed,
                startsWith(
                  'The --${CommonArguments.publicKeyArg.name} file contains '
                  'a private key.',
                ),
              );
              expect(printed, contains('--private-key-path'));
              expect(printed, isNot(contains(keyLine)));
            });
          }
        });

        test('names --public-key-cmd for bad command output', () async {
          final result = parser.parse([
            '--${CommonArguments.publicKeyCmd.name}=get-key-cmd',
          ]);
          when(
            () => codeSigner.runPublicKeyCmd(any()),
          ).thenAnswer((_) async => 'not-a-key');

          await expectInvalidKey(result);

          verify(
            () => logger.err(
              any(
                that: startsWith(
                  'The --${CommonArguments.publicKeyCmd.name} output is not a '
                  'valid public key',
                ),
              ),
            ),
          ).called(1);
        });
      });
    });
  });

  group('AppleArgs', () {
    late ArgResults argResults;
    late ShorebirdLogger logger;
    late Directory tempDir;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {loggerRef.overrideWith(() => logger)},
      );
    }

    setUp(() {
      argResults = MockArgResults();
      logger = MockShorebirdLogger();
      tempDir = Directory.systemTemp.createTempSync('apple_args_');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    group('appleCodesign', () {
      test('is true only when the flag is true', () {
        when(() => argResults['codesign']).thenReturn(true);
        expect(argResults.appleCodesign, isTrue);

        when(() => argResults['codesign']).thenReturn(false);
        expect(argResults.appleCodesign, isFalse);

        when(() => argResults['codesign']).thenReturn(null);
        expect(argResults.appleCodesign, isFalse);
      });
    });

    group('assertValidExportOptionsPlistArg', () {
      void stubExportOptionsPlist(String? body) {
        String? path;
        if (body != null) {
          path =
              (File(p.join(tempDir.path, 'ExportOptions.plist'))
                    ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
$body
</dict>
</plist>
'''))
                  .path;
        }
        when(
          () => argResults[CommonArguments.exportOptionsPlistArg.name],
        ).thenReturn(path);
      }

      test('returns normally when no plist is passed', () {
        stubExportOptionsPlist(null);
        expect(
          () => runWithOverrides(argResults.assertValidExportOptionsPlistArg),
          returnsNormally,
        );
      });

      test(
        'returns normally when manageAppVersionAndBuildNumber is absent',
        () {
          stubExportOptionsPlist('<key>method</key><string>app-store</string>');
          expect(
            () => runWithOverrides(argResults.assertValidExportOptionsPlistArg),
            returnsNormally,
          );
        },
      );

      test(
        'logs error and exits with usage when '
        'manageAppVersionAndBuildNumber is true',
        () {
          stubExportOptionsPlist(
            '<key>manageAppVersionAndBuildNumber</key><true/>',
          );
          expect(
            () => runWithOverrides(argResults.assertValidExportOptionsPlistArg),
            exitsWithCode(ExitCode.usage),
          );
          verify(
            () => logger.err(
              any(that: contains('manageAppVersionAndBuildNumber')),
            ),
          ).called(1);
        },
      );
    });
  });
}
