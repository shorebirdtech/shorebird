import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_ci/src/action_versions.dart';
import 'package:shorebird_ci/src/commands/commands.dart';
import 'package:shorebird_ci/src/version.dart';
import 'package:shorebird_ci/src/zizmor.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'test_utils.dart';

/// Runs `generate` via the command runner.
///
/// Auto-bumping action versions is disabled by default so tests don't
/// hit the live GitHub API. Pass `--update-actions` in [extra] (along
/// with an injected resolver via the [GenerateCommand] constructor) to
/// exercise that path.
Future<int?> runGenerate(
  Directory repoRoot, {
  List<String> extra = const [],
  GenerateCommand? command,
}) async {
  final runner = CommandRunner<int>('test', 'test')
    ..addCommand(command ?? GenerateCommand());
  return runner.run([
    'generate',
    '--repo-root',
    repoRoot.path,
    '--no-update-actions',
    '--no-zizmor',
    ...extra,
  ]);
}

void main() {
  setUpTempDir('shorebird_ci_generate_');

  group('generate (dynamic, default)', () {
    test('emits a single workflow file', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir);

      final mainYaml = File(
        p.join(tempDir.path, '.github', 'workflows', 'shorebird_ci.yaml'),
      );
      expect(mainYaml.existsSync(), isTrue);

      // No static reusables when dynamic.
      expect(
        File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_dart.yaml',
          ),
        ).existsSync(),
        isFalse,
      );
    });

    test('pins shorebird_ci to the version that generated it', () async {
      // Unpinned, every shorebird_ci release changes every generated
      // workflow the moment it's published.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir);

      expect(
        _readMain(tempDir),
        contains(
          '      - run: dart pub global activate shorebird_ci '
          '$packageVersion\n',
        ),
      );
    });

    test('Dart-only repo gets only dart_ci job', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('dart_ci:'));
      expect(yaml, isNot(contains('flutter_ci:')));
    });

    test('Flutter-only repo gets only flutter_ci job', () async {
      createPackage(
        tempDir,
        'packages/foo',
        'foo',
        flutterLine: 'any',
      );
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('flutter_ci:'));
      expect(yaml, isNot(contains('dart_ci:')));
    });

    test('mixed repo gets both dart_ci and flutter_ci', () async {
      createPackage(tempDir, 'packages/dart_pkg', 'dart_pkg');
      createPackage(
        tempDir,
        'packages/flutter_pkg',
        'flutter_pkg',
        flutterLine: 'any',
      );
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('dart_ci:'));
      expect(yaml, contains('flutter_ci:'));
    });

    test('codecov detected → adds codecov upload step', () async {
      createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
      File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('codecov/codecov-action'));
      expect(yaml, contains('coverage:format_coverage'));
    });

    test('no codecov → no coverage steps', () async {
      createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, isNot(contains('codecov/codecov-action')));
      expect(yaml, isNot(contains('coverage:format_coverage')));
    });

    test('cspell config detected → adds cspell job', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('cspell:'));
      expect(
        yaml,
        matches(
          RegExp(
            r'run: npx --yes cspell@\d+\.\d+\.\d+ '
            r'--config \.cspell\.json --no-progress '
            r'--dot --exclude "\.git/\*\*" "\*\*"\n',
          ),
        ),
      );
      expect(yaml, contains('persist-credentials: false'));
      expect(yaml, isNot(contains('cspell-action')));
      // The job checks .github/ with --dot, and the generated workflows'
      // own words (esac, mktemp, zizmor) are in no dictionary.
      expect(yaml, contains('\n# cspell:disable\n'));
    });

    test('returns 1 when no packages discovered', () async {
      initGitRepo(tempDir);

      final code = await runGenerate(tempDir);

      expect(code, 1);
    });

    test('--dry-run does not write any files', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--dry-run']);

      // Neither the workflow nor dependabot.yml should be on disk.
      expect(
        File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            'shorebird_ci.yaml',
          ),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(
          p.join(tempDir.path, '.github', 'dependabot.yml'),
        ).existsSync(),
        isFalse,
      );
    });

    // Invariants: if the generator drops these strings, verify in the
    // generated workflow would silently misbehave at CI time. Catch
    // it here instead.
    test('output contains the markers verify recognizes', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      // verify recognizes dynamic coverage by looking for this string.
      expect(yaml, contains('shorebird_ci affected_packages'));
      // The verify step must itself be present in the generated workflow.
      expect(yaml, contains('shorebird_ci verify'));
    });

    test(
      'Dart analyze step emits --fatal-warnings explicitly',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);

        await runGenerate(tempDir);
        final yaml = _readMain(tempDir);

        expect(yaml, contains('dart analyze --fatal-warnings .'));
      },
    );

    test(
      'Flutter analyze step does not need --fatal-warnings (default on)',
      () async {
        createPackage(
          tempDir,
          'packages/flutter_pkg',
          'flutter_pkg',
          flutterLine: 'any',
        );
        initGitRepo(tempDir);

        await runGenerate(tempDir);
        final yaml = _readMain(tempDir);

        expect(yaml, contains('flutter analyze .'));
        expect(yaml, isNot(contains('flutter analyze --fatal-warnings')));
      },
    );

    test(
      '--codecov-token-secret threads token into codecov-action',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
        initGitRepo(tempDir);

        await runGenerate(
          tempDir,
          extra: ['--codecov-token-secret', 'CODECOV_TOKEN'],
        );
        final yaml = _readMain(tempDir);

        expect(yaml, contains(r'token: ${{ secrets.CODECOV_TOKEN }}'));
      },
    );

    test(
      'no --codecov-token-secret → no token plumbing emitted',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
        initGitRepo(tempDir);

        await runGenerate(tempDir);
        final yaml = _readMain(tempDir);

        // Asserting on `token:` alone is enough to prove the codecov
        // token plumbing didn't fire. A broader assertion on `secrets.`
        // would trip on any unrelated future step that references a
        // GitHub Actions secret.
        expect(yaml, isNot(contains('token:')));
      },
    );
  });

  group('generate --style static', () {
    test('emits main + dart reusable for Dart-only repo', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final workflows = p.join(tempDir.path, '.github', 'workflows');
      expect(
        File(p.join(workflows, 'shorebird_ci.yaml')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(workflows, '_shorebird_ci_dart.yaml')).existsSync(),
        isTrue,
      );
      // No flutter reusable when there are no flutter packages.
      expect(
        File(p.join(workflows, '_shorebird_ci_flutter.yaml')).existsSync(),
        isFalse,
      );
    });

    test('static filters include the workspace root pubspec files', () async {
      createWorkspaceRoot(tempDir, members: ['packages/foo']);
      createPackage(tempDir, 'packages/foo', 'foo', useWorkspace: true);
      createPackage(tempDir, 'tools/solo', 'solo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final content = File(
        p.join(tempDir.path, '.github', 'workflows', 'shorebird_ci.yaml'),
      ).readAsStringSync();
      expect(
        content,
        contains(
          '            foo:\n'
          '              - .github/workflows/_shorebird_ci_dart.yaml\n'
          '              - .github/workflows/shorebird_ci.yaml\n'
          '              - packages/foo/**\n'
          '              - pubspec.lock\n'
          '              - pubspec.yaml\n',
        ),
      );
      expect(
        content,
        contains(
          '            solo:\n'
          '              - .github/workflows/_shorebird_ci_dart.yaml\n'
          '              - .github/workflows/shorebird_ci.yaml\n'
          '              - tools/solo/**\n',
        ),
      );
    });

    test('every static filter matches the orchestrator itself', () async {
      // Every package's job is declared in the orchestrator, so a commit
      // touching only it would skip every job a filter that misses it.
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar');
      createPackage(tempDir, 'packages/baz', 'baz', flutterLine: 'any');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final filters = _readStaticFilters(_readMain(tempDir));
      expect(filters.keys, containsAll(['bar', 'baz', 'foo']));
      for (final MapEntry(key: slug, value: paths) in filters.entries) {
        expect(
          paths,
          contains('.github/workflows/shorebird_ci.yaml'),
          reason: slug,
        );
      }
    });

    test('every static filter matches a custom --output path', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(
        tempDir,
        extra: ['--style', 'static', '--output', '.github/workflows/ci.yaml'],
      );

      final filters = _readStaticFilters(readWorkflow('ci.yaml'));
      expect(filters['foo'], contains('.github/workflows/ci.yaml'));
      expect(
        filters['foo'],
        isNot(contains('.github/workflows/shorebird_ci.yaml')),
      );
    });

    test('static workflow pins shorebird_ci to its version', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(
        _readMain(tempDir),
        contains(
          '      - run: dart pub global activate shorebird_ci '
          '$packageVersion\n',
        ),
      );
    });

    test('static workflow triggers on merge_group', () async {
      // Branch protection's required contexts only gate a merge if they
      // report on the queue's temp branch too.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final yaml = _readMain(tempDir);
      expect(yaml, contains('  merge_group:\n    types: [checks_requested]'));
    });

    test('static workflow cancels a superseded PR run', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final yaml = _readMain(tempDir);
      _expectPrOnlyConcurrency(yaml);
    });

    test('every workflow gets a read-only token', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final workflows = Directory(p.join(tempDir.path, '.github', 'workflows'));
      for (final name in [
        'shorebird_ci.yaml',
        '_shorebird_ci_dart.yaml',
        '_shorebird_ci_flutter.yaml',
      ]) {
        final doc =
            loadYaml(File(p.join(workflows.path, name)).readAsStringSync())
                as YamlMap;
        expect(doc['permissions'], {'contents': 'read'}, reason: name);
      }
    });

    test('only the changes job gets more than the workflow token', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static', '--required']);

      final jobs = _expectReadOnlyJobs(tempDir, except: 'changes');
      expect((jobs['changes']! as YamlMap)['permissions'], {
        'contents': 'read',
        'pull-requests': 'read',
        'actions': 'read',
      });
    });

    test('emits main + both reusables for mixed repo', () async {
      createPackage(tempDir, 'packages/dart_pkg', 'dart_pkg');
      createPackage(
        tempDir,
        'packages/flutter_pkg',
        'flutter_pkg',
        flutterLine: 'any',
      );
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final workflows = p.join(tempDir.path, '.github', 'workflows');
      expect(
        File(p.join(workflows, '_shorebird_ci_dart.yaml')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(workflows, '_shorebird_ci_flutter.yaml')).existsSync(),
        isTrue,
      );
      // The reusables hold the shell words (esac, mktemp) cspell's --dot
      // run would otherwise flag.
      for (final name in [
        'shorebird_ci.yaml',
        '_shorebird_ci_dart.yaml',
        '_shorebird_ci_flutter.yaml',
      ]) {
        expect(
          File(p.join(workflows, name)).readAsLinesSync()[1],
          '# cspell:disable',
          reason: name,
        );
      }
    });

    test(
      'main workflow uses dorny/paths-filter and per-package jobs',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        createPackage(
          tempDir,
          'packages/bar',
          'bar',
          dependencies: {'foo': '../foo'},
        );
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final yaml = _readMain(tempDir);

        expect(yaml, contains('dorny/paths-filter'));
        expect(yaml, contains('foo:'));
        expect(yaml, contains('bar:'));
        // bar depends on foo, so bar's filter should include foo's path.
        expect(
          yaml,
          matches(RegExp(r'bar:[^#]*packages/foo/\*\*', dotAll: true)),
        );
      },
    );

    test(
      'has_unit_tests gates the test + codecov steps',
      () async {
        // Two packages: one with a test/ dir, one without. The main
        // workflow should pass has_unit_tests per package, and the
        // reusable workflow should gate its test step on the input.
        createPackage(
          tempDir,
          'packages/with_tests',
          'with_tests',
          addTestDir: true,
        );
        createPackage(tempDir, 'packages/no_tests', 'no_tests');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);

        final main = _readMain(tempDir);
        expect(
          main,
          matches(
            RegExp(
              'with_tests:[^#]*has_unit_tests: true',
              dotAll: true,
            ),
          ),
        );
        expect(
          main,
          matches(
            RegExp(
              'no_tests:[^#]*has_unit_tests: false',
              dotAll: true,
            ),
          ),
        );

        final reusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_dart.yaml',
          ),
        ).readAsStringSync();
        expect(reusable, contains('has_unit_tests:'));
        expect(reusable, contains('if: inputs.has_unit_tests'));
      },
    );

    test(
      'YAML map keys default to the package name when unique',
      () async {
        // A repo where every package has a unique `name:` — the YAML
        // keys are just the names, no path prefix.
        createPackage(tempDir, 'packages/foo', 'foo');
        createPackage(tempDir, 'apps/bar', 'bar');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final yaml = _readMain(tempDir);

        for (final slug in ['foo', 'bar']) {
          expect(yaml, contains('$slug:'));
          expect(yaml, contains('needs.changes.outputs.$slug'));
        }
        // No path-prefixed variants leak in.
        expect(yaml, isNot(contains('packages_foo')));
        expect(yaml, isNot(contains('apps_bar')));
      },
    );

    test(
      'YAML map keys fall back to <parent>_<name> on collision',
      () async {
        // Two packages w/ the same `name:` at different parent dirs:
        // pub allows this, and shorebird_ci must disambiguate the YAML
        // keys by walking up one path segment. `name: harness` under
        // `apps/alpha/` becomes `alpha_harness`, under `apps/beta/`
        // becomes `beta_harness`. A unique-named neighbor in the same
        // repo keeps its plain name.
        createPackage(tempDir, 'apps/alpha/harness', 'harness');
        createPackage(tempDir, 'apps/beta/harness', 'harness');
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final yaml = _readMain(tempDir);

        for (final slug in ['alpha_harness', 'beta_harness', 'foo']) {
          // Each slug appears as a dorny filter key, an outputs entry,
          // and a per-package job key.
          expect(yaml, contains('$slug:'));
          expect(yaml, contains('needs.changes.outputs.$slug'));
        }
        // The actual package name still flows through as the
        // `package_name:` input value (used for codecov flags).
        expect(yaml, contains('package_name: harness'));
        expect(yaml, contains('package_name: foo'));
        // The unique package does not get prefixed.
        expect(yaml, isNot(contains('packages_foo')));
      },
    );

    test('verify step comes before dorny filter', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);
      final yaml = _readMain(tempDir);

      final verifyIdx = yaml.indexOf('shorebird_ci verify');
      final dornyIdx = yaml.indexOf('dorny/paths-filter');
      expect(verifyIdx, greaterThan(-1));
      expect(dornyIdx, greaterThan(-1));
      expect(verifyIdx, lessThan(dornyIdx));
    });

    test('cspell config detected → adds cspell job in static mode', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('cspell:'));
      expect(
        yaml,
        matches(
          RegExp(
            r'run: npx --yes cspell@\d+\.\d+\.\d+ '
            r'--config \.cspell\.json --no-progress '
            r'--dot --exclude "\.git/\*\*" "\*\*"\n',
          ),
        ),
      );
      expect(yaml, contains('persist-credentials: false'));
      expect(yaml, isNot(contains('cspell-action')));
      // The job checks .github/ with --dot, and the generated workflows'
      // own words (esac, mktemp, zizmor) are in no dictionary.
      expect(yaml, contains('\n# cspell:disable\n'));
    });

    test(
      'Dart reusable analyze step emits --fatal-warnings explicitly',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final dartReusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_dart.yaml',
          ),
        ).readAsStringSync();

        expect(dartReusable, contains('dart analyze --fatal-warnings .'));
      },
    );

    test(
      'Flutter reusable analyze step does not need --fatal-warnings',
      () async {
        createPackage(
          tempDir,
          'packages/flutter_pkg',
          'flutter_pkg',
          flutterLine: 'any',
        );
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final flutterReusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_flutter.yaml',
          ),
        ).readAsStringSync();

        expect(flutterReusable, contains('flutter analyze .'));
        expect(
          flutterReusable,
          isNot(contains('flutter analyze --fatal-warnings')),
        );
      },
    );

    test(
      '--codecov-token-secret passes that one secret on each '
      'orchestrator uses: call and threads token into reusable',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        createPackage(
          tempDir,
          'packages/flutter_pkg',
          'flutter_pkg',
          flutterLine: 'any',
          addTestDir: true,
        );
        File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
        initGitRepo(tempDir);

        await runGenerate(
          tempDir,
          extra: [
            '--style',
            'static',
            '--codecov-token-secret',
            'CODECOV_TOKEN',
          ],
        );
        final mainYaml = _readMain(tempDir);
        final dartReusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_dart.yaml',
          ),
        ).readAsStringSync();
        final flutterReusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_flutter.yaml',
          ),
        ).readAsStringSync();

        // The one secret, by name, per package job (2 packages): never
        // `secrets: inherit`, which hands over every secret.
        expect(mainYaml, isNot(contains('secrets: inherit')));
        expect(
          '    secrets:\n'
                  r'      CODECOV_TOKEN: ${{ secrets.CODECOV_TOKEN }}'
              .allMatches(mainYaml)
              .length,
          equals(2),
        );
        for (final reusable in [dartReusable, flutterReusable]) {
          expect(
            reusable,
            contains(
              '    secrets:\n      CODECOV_TOKEN:\n        required: false\n',
            ),
          );
        }
        expect(
          dartReusable,
          contains(r'token: ${{ secrets.CODECOV_TOKEN }}'),
        );
        expect(
          flutterReusable,
          contains(r'token: ${{ secrets.CODECOV_TOKEN }}'),
        );
      },
    );

    test(
      'no --codecov-token-secret → no secrets: inherit, no token',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final mainYaml = _readMain(tempDir);
        final dartReusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_dart.yaml',
          ),
        ).readAsStringSync();

        expect(mainYaml, isNot(contains('secrets: inherit')));
        expect(dartReusable, isNot(contains('token:')));
      },
    );

    test(
      '--codecov-token-secret w/o codecov config → no plumbing emitted',
      () async {
        // Repo has no codecov config, so reusable workflow has no
        // codecov-action step. The flag should be a no-op here even
        // when passed.
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        initGitRepo(tempDir);

        await runGenerate(
          tempDir,
          extra: [
            '--style',
            'static',
            '--codecov-token-secret',
            'CODECOV_TOKEN',
          ],
        );
        final mainYaml = _readMain(tempDir);

        expect(mainYaml, isNot(contains('secrets: inherit')));
      },
    );

    test(
      '--codecov-token-secret accepts an arbitrary secret name',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
        initGitRepo(tempDir);

        await runGenerate(
          tempDir,
          extra: [
            '--style',
            'static',
            '--codecov-token-secret',
            'MY_CUSTOM_NAME',
          ],
        );
        final dartReusable = File(
          p.join(
            tempDir.path,
            '.github',
            'workflows',
            '_shorebird_ci_dart.yaml',
          ),
        ).readAsStringSync();

        expect(
          dartReusable,
          contains(r'token: ${{ secrets.MY_CUSTOM_NAME }}'),
        );
      },
    );
  });

  group('bloc lint', () {
    /// Gives the package at [relativePath] a bloc_lint dev dependency.
    void addBlocLint(String relativePath) {
      File(
        p.join(tempDir.path, relativePath, 'pubspec.yaml'),
      ).writeAsStringSync(
        'dev_dependencies:\n  bloc_lint: ^0.3.0\n',
        mode: FileMode.append,
      );
    }

    test('dynamic: no bloc steps when no package uses bloc_lint', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      initGitRepo(tempDir);

      await runGenerate(tempDir);

      final yaml = _readMain(tempDir);
      expect(yaml, isNot(contains('bloc')));
    });

    test('dynamic: bloc steps only in the job whose SDK uses it', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      addBlocLint('packages/bar');
      initGitRepo(tempDir);

      await runGenerate(tempDir);

      final yaml = loadYaml(_readMain(tempDir)) as YamlMap;
      final jobs = yaml['jobs'] as YamlMap;
      List<Object?> stepNames(String job) => [
        for (final step in (jobs[job] as YamlMap)['steps'] as YamlList)
          (step as YamlMap)['name'],
      ];
      expect(stepNames('flutter_ci'), contains('Setup Bloc Tools'));
      expect(stepNames('flutter_ci'), contains('Bloc Lint'));
      expect(stepNames('dart_ci'), isNot(contains('Setup Bloc Tools')));
      expect(stepNames('dart_ci'), isNot(contains('Bloc Lint')));
    });

    test('static: no bloc input or steps when no package uses it', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(_readMain(tempDir), isNot(contains('bloc')));
      expect(readWorkflow('_shorebird_ci_dart.yaml'), isNot(contains('bloc')));
      expect(
        readWorkflow('_shorebird_ci_flutter.yaml'),
        isNot(contains('bloc')),
      );
    });

    test('static: passes has_bloc_lint only to packages that use it', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/baz', 'baz');
      addBlocLint('packages/baz');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final jobs = (loadYaml(_readMain(tempDir)) as YamlMap)['jobs'] as YamlMap;
      YamlMap withOf(String job) => (jobs[job] as YamlMap)['with'] as YamlMap;
      expect(withOf('baz')['has_bloc_lint'], isTrue);
      expect(withOf('foo').containsKey('has_bloc_lint'), isFalse);

      final dart = readWorkflow('_shorebird_ci_dart.yaml');
      expect(dart, contains('has_bloc_lint:'));
      expect(
        dart,
        matches(
          RegExp(
            r'run: dart pub global activate bloc_tools \d+\.\d+\.\d+\S*\n',
          ),
        ),
      );
      expect(dart, contains('run: bloc lint .'));
      expect(
        readWorkflow('_shorebird_ci_flutter.yaml'),
        isNot(contains('bloc')),
      );
    });

    test('static: Flutter-only bloc goes to the Flutter reusable', () async {
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      addBlocLint('packages/bar');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      final flutter = readWorkflow('_shorebird_ci_flutter.yaml');
      final inputs =
          ((loadYaml(flutter) as YamlMap)['on'] as YamlMap)['workflow_call']
              as YamlMap;
      expect((inputs['inputs'] as YamlMap).containsKey('has_bloc_lint'), true);
      expect(
        flutter,
        matches(
          RegExp(
            r'run: dart pub global activate bloc_tools \d+\.\d+\.\d+\S*\n',
          ),
        ),
      );
      expect(flutter, contains('run: bloc lint .'));
    });
  });

  group('integration tests step', () {
    /// The Integration Tests step of [job] in [workflow].
    YamlMap integrationStep(String workflow, String job) {
      final jobs = (loadYaml(workflow) as YamlMap)['jobs'] as YamlMap;
      final steps = (jobs[job] as YamlMap)['steps'] as YamlList;
      return steps.cast<YamlMap>().singleWhere(
        (step) => step['name'] == 'Integration Tests',
      );
    }

    Future<YamlMap> staticStep() async {
      createPackage(tempDir, 'packages/app', 'app', flutterLine: 'any');
      initGitRepo(tempDir);
      await runGenerate(tempDir, extra: ['--style', 'static']);
      return integrationStep(readWorkflow('_shorebird_ci_flutter.yaml'), 'ci');
    }

    Future<YamlMap> dynamicStep() async {
      createPackage(tempDir, 'packages/app', 'app', flutterLine: 'any');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      return integrationStep(_readMain(tempDir), 'flutter_ci');
    }

    test('static and dynamic share one script', () async {
      final static = await staticStep();
      final dynamic = await dynamicStep();
      expect(static['if'], 'inputs.has_integration_tests');
      expect(static['working-directory'], r'${{ inputs.package_path }}');
      expect(dynamic['if'], 'matrix.has_integration_tests == true');
      expect(static['run'], dynamic['run']);
    });

    group('script', () {
      late Directory package;
      late File log;

      /// Runs the step's script as RUNNER_OS [os] in a package with the
      /// platform directories [platforms], with `flutter`, `sudo` and
      /// `xvfb-run` stubbed to log their arguments.
      Future<ProcessResult> runScript(
        String script, {
        required String os,
        List<String> platforms = const [],
      }) async {
        package = Directory(p.join(tempDir.path, 'run'))..createSync();
        for (final platform in platforms) {
          Directory(p.join(package.path, platform)).createSync();
        }
        final bin = Directory(p.join(tempDir.path, 'bin'))..createSync();
        log = File(p.join(tempDir.path, 'calls.log'));
        for (final tool in ['flutter', 'sudo', 'xvfb-run']) {
          final stub = File(p.join(bin.path, tool))
            ..writeAsStringSync(
              '#!/bin/sh\necho "$tool \$*" >> "${log.path}"\n',
            );
          Process.runSync('chmod', ['+x', stub.path]);
        }
        return Process.run(
          'bash',
          ['-e', '-c', script],
          workingDirectory: package.path,
          environment: {
            'RUNNER_OS': os,
            'PATH': '${bin.path}:${Platform.environment['PATH']}',
          },
        );
      }

      List<String> calls() =>
          log.existsSync() ? log.readAsLinesSync() : const [];

      test(
        'sets up the Linux desktop and runs under xvfb on Linux',
        () async {
          final script = (await dynamicStep())['run'] as String;
          final result = await runScript(
            script,
            os: 'Linux',
            platforms: ['linux'],
          );
          expect(result.exitCode, 0, reason: '${result.stderr}');
          const install =
              'sudo apt-get install -y clang cmake ninja-build pkg-config '
              'libgtk-3-dev xvfb';
          expect(calls(), [
            'sudo apt-get update',
            install,
            'xvfb-run -a flutter test integration_test -d linux',
          ]);
        },
        testOn: '!windows',
      );

      test(
        "runs on the runner OS's desktop when it has that directory",
        () async {
          final script = (await dynamicStep())['run'] as String;
          final result = await runScript(
            script,
            os: 'macOS',
            platforms: ['linux', 'macos'],
          );
          expect(result.exitCode, 0, reason: '${result.stderr}');
          expect(calls(), ['flutter test integration_test -d macos']);
        },
        testOn: '!windows',
      );

      for (final (os, platforms) in [
        ('Linux', ['macos', 'windows']),
        ('macOS', ['linux']),
        ('Windows', ['linux', 'macos']),
        ('FreeBSD', ['linux', 'macos', 'windows']),
      ]) {
        test(
          'skips with a notice on $os without its platform directory',
          () async {
            final script = (await dynamicStep())['run'] as String;
            final result = await runScript(
              script,
              os: os,
              platforms: platforms,
            );
            expect(result.exitCode, 0, reason: '${result.stderr}');
            expect(calls(), isEmpty);
            expect(
              result.stdout,
              startsWith('::notice::Skipping integration tests'),
            );
          },
          testOn: '!windows',
        );
      }
    });
  });

  group('dependabot.yml', () {
    test('creates dependabot.yml when missing', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir);

      final dependabotFile = File(
        p.join(tempDir.path, '.github', 'dependabot.yml'),
      );
      expect(dependabotFile.existsSync(), isTrue);
      expect(dependabotFile.readAsStringSync(), contains('github-actions'));
    });

    test('exposes a non-empty description', () {
      expect(GenerateCommand().description, isNotEmpty);
    });

    test('leaves existing dependabot.yml alone', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      final githubDir = Directory(p.join(tempDir.path, '.github'))
        ..createSync(recursive: true);
      final existing = File(p.join(githubDir.path, 'dependabot.yml'))
        ..writeAsStringSync('# user content\nversion: 2\n');
      initGitRepo(tempDir);

      await runGenerate(tempDir);

      expect(
        existing.readAsStringSync(),
        equals('# user content\nversion: 2\n'),
      );
    });
  });

  group('--update-actions (auto-bump)', () {
    // cspell:disable-next-line
    const sha99 = 'abcdefabcdefabcdefabcdefabcdefabcdef9999';
    Future<ActionRelease?> resolve99(String _) async =>
        const ActionRelease(tag: 'v99.0.0', sha: sha99);

    test('pins each action to its latest release when enabled', () async {
      // Inject a resolver that reports v99 for every action so we can
      // confirm the post-write step actually runs and mutates the file.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      final runner = CommandRunner<int>('test', 'test')
        ..addCommand(GenerateCommand(resolveLatestRelease: resolve99));
      final code = await runner.run([
        'generate',
        '--repo-root',
        tempDir.path,
        '--no-zizmor',
        // No --no-update-actions here — auto-bump is the default.
      ]);

      expect(code, 0);
      final yaml = _readMain(tempDir);
      expect(yaml, contains('uses: actions/checkout@$sha99 # v99.0.0'));
      expect(yaml, contains('uses: dart-lang/setup-dart@$sha99 # v99.0.0'));
    });

    test('--no-update-actions writes the built-in SHA pins', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      // Resolver would bump to v99 if called; --no-update-actions should
      // prevent that, leaving the generator's built-in pins untouched.
      final runner = CommandRunner<int>('test', 'test')
        ..addCommand(GenerateCommand(resolveLatestRelease: resolve99));
      final code = await runner.run([
        'generate',
        '--repo-root',
        tempDir.path,
        '--no-zizmor',
        '--no-update-actions',
      ]);

      expect(code, 0);
      final yaml = _readMain(tempDir);
      expect(yaml, isNot(contains('v99')));
      expect(yaml, contains('uses: $checkoutAction'));
    });

    test('every generated uses: ref is pinned to a commit SHA', () async {
      // Covers both styles, Flutter and Dart, codecov, bloc and cspell,
      // so every action the templates can emit is checked.
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      for (final pkg in ['foo', 'bar']) {
        File(
          p.join(tempDir.path, 'packages', pkg, 'pubspec.yaml'),
        ).writeAsStringSync(
          'dev_dependencies:\n  bloc_lint: ^0.3.0\n',
          mode: FileMode.append,
        );
      }
      File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
      File(p.join(tempDir.path, 'cspell.config.yaml')).writeAsStringSync('');
      initGitRepo(tempDir);

      final usesLine = RegExp(r'uses:\s+(\S+)(.*)');
      final pinned = RegExp(r'^[\w.-]+/[\w.-]+@[0-9a-f]{40}$');
      for (final style in ['dynamic', 'static']) {
        final runner = CommandRunner<int>('test', 'test')
          ..addCommand(GenerateCommand());
        final code = await runner.run([
          'generate',
          '--repo-root',
          tempDir.path,
          '--no-zizmor',
          '--style',
          style,
          '--no-update-actions',
        ]);
        expect(code, 0);
        final dir = Directory(p.join(tempDir.path, '.github', 'workflows'));
        final repos = <String>{};
        for (final file in dir.listSync().whereType<File>()) {
          for (final m in usesLine.allMatches(file.readAsStringSync())) {
            final ref = m.group(1)!;
            if (ref.startsWith(r'$/')) continue;
            repos.add(ref.split('@').first);
            expect(ref, matches(pinned), reason: '${file.path}: $ref');
            expect(m.group(2), matches(RegExp(r'^ # v\d+\.\d+\.\d+$')));
          }
        }
        expect(unpinnedActionRefs(_readAll(dir)), isEmpty);
        // Flutter installs through setup-shorebird, which pins its own
        // nested actions, not subosito/flutter-action, which calls
        // actions/cache by tag and fails in SHA-pinning-required repos.
        expect(_readAll(dir), isNot(contains('flutter-action')));
        // Without flutter-version, setup-shorebird installs only the CLI
        // and every Flutter job fails at `flutter pub get`.
        final source = style == 'static' ? 'inputs' : 'matrix';
        expect(
          _readAll(dir),
          contains(
            'uses: $setupShorebirdAction\n'
            '        with:\n'
            '          flutter-version: '
            "\${{ $source.flutter_version || 'latest' }}\n",
          ),
        );
        // Every action the templates can emit showed up, so each was
        // checked.
        expect(
          repos,
          containsAll([
            'actions/checkout',
            'dart-lang/setup-dart',
            'codecov/codecov-action',
            'shorebirdtech/setup-shorebird',
            if (style == 'static') 'dorny/paths-filter',
          ]),
        );
      }
    });
  });

  group('setup-job runner ergonomics', () {
    test('dynamic workflow triggers on merge_group', () async {
      // Branch protection's required contexts only gate a merge if they
      // report on the queue's temp branch too.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      expect(yaml, contains('  merge_group:\n    types: [checks_requested]'));
    });

    test('dynamic workflow cancels a superseded PR run', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      _expectPrOnlyConcurrency(yaml);
    });

    test('dynamic workflow gets a read-only token', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final doc = loadYaml(_readMain(tempDir)) as YamlMap;
      expect(doc['permissions'], {'contents': 'read'});
    });

    test('dynamic jobs get no more than the workflow token', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar', flutterLine: 'any');
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);
      await runGenerate(tempDir, extra: ['--required']);
      _expectReadOnlyJobs(tempDir);
    });

    test('dynamic workflow has workflow_dispatch trigger', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      expect(yaml, contains('workflow_dispatch:'));
    });

    test('dynamic setup job pins fetch-depth: 0', () async {
      // Without full history, affected_packages can't diff against
      // origin/main on the runner.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      expect(yaml, contains('fetch-depth: 0'));
    });

    test('dynamic setup passes --all on workflow_dispatch', () async {
      // Manual dispatch should bypass the diff and run every package.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      expect(yaml, contains('EXTRA_ARGS=--all'));
      expect(yaml, contains(r'affected_packages --sdk dart $EXTRA_ARGS'));
    });

    group('dynamic setup picks the diff base by event', () {
      // The affected step's script, with shorebird_ci stubbed to print its
      // arguments, run as [event] in the generated repository.
      Future<String> runAffected(
        String event, {
        String before = '',
        String mergeBase = '',
      }) async {
        final doc = loadYaml(_readMain(tempDir)) as YamlMap;
        final setup = (doc['jobs'] as YamlMap)['setup'] as YamlMap;
        final step = (setup['steps'] as YamlList).cast<YamlMap>().singleWhere(
          (s) => s['id'] == 'affected',
        );
        final env = step['env'] as YamlMap;
        expect(env['BEFORE'], r'${{ github.event.before }}');
        expect(env['MERGE_BASE'], r'${{ github.event.merge_group.base_sha }}');
        final script = (step['run'] as String).replaceAll(
          r'${{ github.event_name }}',
          event,
        );
        final bin = Directory.systemTemp.createTempSync('shorebird_ci_bin');
        addTearDown(() => bin.deleteSync(recursive: true));
        final stub = File(p.join(bin.path, 'shorebird_ci'))
          ..writeAsStringSync('#!/bin/sh\necho "\$*"\n');
        Process.runSync('chmod', ['+x', stub.path]);
        final output = File(p.join(bin.path, 'output'))..writeAsStringSync('');
        final result = await Process.run(
          'bash',
          ['-e', '-c', script],
          workingDirectory: tempDir.path,
          environment: {
            'BEFORE': before,
            'MERGE_BASE': mergeBase,
            'GITHUB_OUTPUT': output.path,
            'PATH': '${bin.path}:${Platform.environment['PATH']}',
          },
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return output.readAsStringSync();
      }

      String head() =>
          (Process.runSync('git', [
                    'rev-parse',
                    'HEAD',
                  ], workingDirectory: tempDir.path).stdout
                  as String)
              .trim();

      setUp(() async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);
        await runGenerate(tempDir);
      });

      test(
        'a push diffs against the commit main was at before it',
        () async {
          // origin/main is already HEAD on a push, so the default --base
          // finds nothing and every test job is skipped.
          final before = head();
          File(p.join(tempDir.path, 'x.txt')).writeAsStringSync('x');
          commitAll(tempDir, 'push');
          expect(
            await runAffected('push', before: before),
            'dart_packages=affected_packages --sdk dart --base $before\n',
          );
        },
        testOn: '!windows',
      );

      test(
        'a push with no commit before it (a new branch) tests everything',
        () async {
          expect(
            await runAffected('push', before: '0' * 40),
            'dart_packages=affected_packages --sdk dart --all\n',
          );
        },
        testOn: '!windows',
      );

      test(
        'a push whose old head is not in the clone (a force push) tests '
        'everything',
        () async {
          expect(
            await runAffected('push', before: 'a' * 40),
            'dart_packages=affected_packages --sdk dart --all\n',
          );
        },
        testOn: '!windows',
      );

      test(
        'a merge-queue run diffs against the main it would land on',
        () async {
          final base = head();
          expect(
            await runAffected('merge_group', mergeBase: base),
            'dart_packages=affected_packages --sdk dart --base $base\n',
          );
        },
        testOn: '!windows',
      );

      test('a pull request diffs against origin/main', () async {
        expect(
          await runAffected('pull_request'),
          'dart_packages=affected_packages --sdk dart\n',
        );
      }, testOn: '!windows');
    });

    for (final style in ['dynamic', 'static']) {
      test('$style: test_pushes: false leaves out the push trigger and '
          'says so', () async {
        createWorkspaceRoot(tempDir, members: ['packages/foo']);
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync(
          'shorebird_ci:\n  test_pushes: false\n',
          mode: FileMode.append,
        );
        createPackage(tempDir, 'packages/foo', 'foo', useWorkspace: true);
        initGitRepo(tempDir);
        await runGenerate(tempDir, extra: ['--style', style]);
        final yaml = _readMain(tempDir);
        final on = (loadYaml(yaml) as YamlMap)['on'] as YamlMap;
        expect(on.keys, isNot(contains('push')));
        expect(on.keys, contains('merge_group'));
        expect(yaml, contains(pushTestsOffMarker));
      });
    }

    test('static push trigger is what it was before test_pushes', () async {
      // Static workflows are compared as text by `verify`, so any change
      // to this block makes every existing one drift.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir, extra: ['--style', 'static']);
      expect(
        _readMain(tempDir),
        contains(
          '    types: [checks_requested]\n'
          '  push:\n'
          '    branches:\n'
          '      - main\n'
          '\n'
          'permissions:',
        ),
      );
    });

    group('static push looks for a merge queue pass', () {
      YamlMap changesJob() =>
          ((loadYaml(_readMain(tempDir)) as YamlMap)['jobs']
                  as YamlMap)['changes']
              as YamlMap;

      YamlMap step(String id) => (changesJob()['steps'] as YamlList)
          .cast<YamlMap>()
          .singleWhere((s) => s['id'] == id);

      setUp(() async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);
        await runGenerate(tempDir, extra: ['--style', 'static']);
      });

      /// Runs the lookup with a `gh` whose body is [gh], and returns what
      /// it wrote to GITHUB_OUTPUT and the arguments `gh` got.
      Future<({String output, String args})> lookUp(String gh) async {
        final bin = Directory.systemTemp.createTempSync('shorebird_ci_bin');
        addTearDown(() => bin.deleteSync(recursive: true));
        final args = File(p.join(bin.path, 'args'));
        final stub = File(p.join(bin.path, 'gh'))
          ..writeAsStringSync(
            '#!/bin/sh\necho "\$GH_HOST \$*" > "${args.path}"\n$gh\n',
          );
        Process.runSync('chmod', ['+x', stub.path]);
        final output = File(p.join(bin.path, 'output'))..writeAsStringSync('');
        final result = await Process.run(
          'bash',
          ['-e', '-c', step('queue')['run'] as String],
          environment: {
            'GITHUB_OUTPUT': output.path,
            'GITHUB_REF_NAME': 'main',
            'GITHUB_REPOSITORY': 'o/r',
            'GITHUB_SERVER_URL': 'https://github.com',
            'GITHUB_SHA': 'abc',
            'PATH': '${bin.path}:${Platform.environment['PATH']}',
          },
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return (
          output: output.readAsStringSync(),
          args: args.readAsStringSync().trim(),
        );
      }

      test('on the first attempt of a push alone, and skips the filter', () {
        expect(
          step('queue')['if'],
          "github.event_name == 'push' && github.run_attempt == 1",
        );
        expect(step('filter')['if'], "steps.queue.outputs.passed != 'true'");
        expect((changesJob()['permissions'] as YamlMap)['actions'], 'read');
      });

      /// A `gh api` answering with one run per branch in [branches], put
      /// through the lookup's own --jq filter.
      String runsOn(List<String> branches) {
        final runs = [
          for (final branch in branches) '{"head_branch":"$branch"}',
        ].join(',');
        return "echo '{\"workflow_runs\":[$runs]}' | jq \"\$4\"";
      }

      test("passes when this branch's queue passed this commit", () async {
        const query = 'event=merge_group&head_sha=abc&status=success';
        final result = await lookUp(
          runsOn(['gh-readonly-queue/main/pr-1-abc']),
        );
        expect(result.output, 'passed=true\n');
        expect(
          result.args,
          startsWith(
            'github.com api '
            'repos/o/r/actions/workflows/shorebird_ci.yaml/runs?$query --jq ',
          ),
        );
      }, testOn: '!windows');

      test('tests the push when only another queue passed it', () async {
        final result = await lookUp(
          runsOn([
            'gh-readonly-queue/develop/pr-1-abc',
            'gh-readonly-queue/main-old/pr-1-abc',
          ]),
        );
        expect(result.output, isEmpty);
      }, testOn: '!windows');

      test('looks up the workflow file --output names', () async {
        await runGenerate(
          tempDir,
          extra: ['--style', 'static', '--output', '.github/workflows/ci.yaml'],
        );
        final yaml = File(
          p.join(tempDir.path, '.github', 'workflows', 'ci.yaml'),
        ).readAsStringSync();
        expect(yaml, contains('/actions/workflows/ci.yaml/runs?'));
      });

      test('tests the push when the queue has no pass', () async {
        expect((await lookUp(runsOn([]))).output, isEmpty);
      }, testOn: '!windows');

      test('tests the push when the lookup fails', () async {
        expect((await lookUp('echo "{}"; exit 1')).output, isEmpty);
      }, testOn: '!windows');
    });

    test('static with test_pushes: false has no queue lookup', () async {
      createWorkspaceRoot(tempDir, members: ['packages/foo']);
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync(
        'shorebird_ci:\n  test_pushes: false\n',
        mode: FileMode.append,
      );
      createPackage(tempDir, 'packages/foo', 'foo', useWorkspace: true);
      initGitRepo(tempDir);
      await runGenerate(tempDir, extra: ['--style', 'static']);
      final yaml = _readMain(tempDir);
      expect(yaml, isNot(contains('actions: read')));
      expect(yaml, isNot(contains('steps.queue')));
    });

    test('pushes to main are tested by default', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      final on = (loadYaml(yaml) as YamlMap)['on'] as YamlMap;
      expect(on.keys, contains('push'));
      expect(yaml, isNot(contains(pushTestsOffMarker)));
    });

    test('dynamic setup logs a hint when diff yields no packages', () async {
      // A change that touches no package has an empty diff. The workflow
      // should tell the user about the manual button.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      expect(yaml, contains("Click 'Run workflow' in the Actions tab"));
    });

    test('generated dynamic workflow is valid YAML', () async {
      // Regression guard: a bash `\` continuation that drops to column 0
      // inside a `run: |` block silently breaks the YAML literal and
      // the runner rejects the file. loadYaml catches this locally.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);
      expect(() => loadYaml(yaml), returnsNormally);
    });

    test('static main yaml pins fetch-depth: 0', () async {
      // dorny/paths-filter on push events needs full history.
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);
      final runner = CommandRunner<int>('test', 'test')
        ..addCommand(GenerateCommand(resolveLatestRelease: (_) async => null));
      await runner.run([
        'generate',
        '--repo-root',
        tempDir.path,
        '--no-zizmor',
        '--style',
        'static',
        '--no-update-actions',
      ]);
      final yaml = _readMain(tempDir);
      expect(yaml, contains('fetch-depth: 0'));
    });
  });

  group('--required aggregator job', () {
    test('omitted by default in static mode', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);
      final yaml = _readMain(tempDir);

      expect(yaml, isNot(contains('required:')));
    });

    test('omitted by default in dynamic mode', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir);
      final yaml = _readMain(tempDir);

      expect(yaml, isNot(contains('  required:')));
    });

    test('static --required depends on changes + every package job', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar');
      initGitRepo(tempDir);

      await runGenerate(
        tempDir,
        extra: ['--style', 'static', '--required'],
      );
      final yaml = _readMain(tempDir);

      expect(yaml, contains('  required:'));
      // `needs:` lists changes + every per-package slug.
      expect(
        yaml,
        matches(
          RegExp(
            'required:[^#]*needs:[^#]*- changes[^#]*- bar[^#]*- foo',
            dotAll: true,
          ),
        ),
      );
      // Runs unless the run was cancelled (a superseded PR head), and
      // treats skipped sub-jobs as success.
      expect(yaml, contains(r'if: ${{ !cancelled() }}'));
      expect(yaml, contains("contains(needs.*.result, 'failure')"));
      expect(yaml, contains("contains(needs.*.result, 'cancelled')"));
    });

    test('static --required includes cspell when present', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);

      await runGenerate(
        tempDir,
        extra: ['--style', 'static', '--required'],
      );
      final yaml = _readMain(tempDir);

      expect(
        yaml,
        matches(
          RegExp(
            'required:[^#]*needs:[^#]*- cspell',
            dotAll: true,
          ),
        ),
      );
    });

    test('dynamic --required depends on setup + matrix jobs', () async {
      createPackage(tempDir, 'packages/dart_pkg', 'dart_pkg');
      createPackage(
        tempDir,
        'packages/flutter_pkg',
        'flutter_pkg',
        flutterLine: 'any',
      );
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--required']);
      final yaml = _readMain(tempDir);

      expect(yaml, contains('  required:'));
      expect(
        yaml,
        matches(
          RegExp(
            'required:[^#]*needs:[^#]*- setup[^#]*'
            '- dart_ci[^#]*- flutter_ci',
            dotAll: true,
          ),
        ),
      );
    });

    test('dynamic --required includes cspell when present', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--required']);
      final yaml = _readMain(tempDir);

      expect(
        yaml,
        matches(
          RegExp(
            'required:[^#]*needs:[^#]*- cspell',
            dotAll: true,
          ),
        ),
      );
    });

    test('generated workflow with --required is valid YAML', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(
        tempDir,
        extra: ['--style', 'static', '--required'],
      );
      final yaml = _readMain(tempDir);
      expect(() => loadYaml(yaml), returnsNormally);
    });

    test('--required + package named `required` → fails at generate', () async {
      // `required` is the reserved aggregator job key. A package slug
      // that resolves to `required` would duplicate the YAML key and
      // silently overwrite the aggregator. Generate must refuse.
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/required', 'required');
      initGitRepo(tempDir);

      final exitCode = await runGenerate(
        tempDir,
        extra: ['--style', 'static', '--required'],
      );

      expect(exitCode, 1);
    });

    test(
      '--required + package named `required` is fine in dynamic mode',
      () async {
        // Dynamic mode keys jobs by `setup` / `dart_ci` / `flutter_ci`
        // / `cspell`, never by per-package slug, so a package named
        // `required` cannot collide w/ the aggregator. The collision
        // check only fires for --style static.
        createPackage(tempDir, 'packages/required', 'required');
        initGitRepo(tempDir);

        final exitCode = await runGenerate(
          tempDir,
          extra: ['--required'],
        );

        expect(exitCode, 0);
      },
    );

    test('collision check does not fire when --required is absent', () async {
      // The reserved-name contract only applies when the user opts into
      // the aggregator. A package named `required` is fine on its own.
      createPackage(tempDir, 'packages/required', 'required');
      initGitRepo(tempDir);

      final exitCode = await runGenerate(
        tempDir,
        extra: ['--style', 'static'],
      );

      expect(exitCode, 0);
    });
  });

  group('v0.3.0 features', () {
    test('--filters-only updates dorny/paths-filter in place', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      createPackage(tempDir, 'packages/bar', 'bar');
      final workflowsDir = Directory(
        p.join(tempDir.path, '.github', 'workflows'),
      )..createSync(recursive: true);
      final workflowFile = File(p.join(workflowsDir.path, 'shorebird_ci.yaml'))
        ..writeAsStringSync('''
name: Custom CI
jobs:
  changes:
    steps:
      - uses: dorny/paths-filter@v3
        id: filter
        with:
          filters: |
            foo:
              - old/path/**
  custom_job:
    runs-on: ubuntu-latest
    steps:
      - run: echo "preserved"
''');
      initGitRepo(tempDir);

      final exitCode = await runGenerate(
        tempDir,
        extra: ['--filters-only'],
      );
      expect(exitCode, 0);

      final updated = workflowFile.readAsStringSync();
      expect(updated, contains('name: Custom CI'));
      expect(updated, contains('custom_job:'));
      expect(
        updated,
        contains(
          '          filters: |\n'
          '            bar:\n'
          '              - .github/workflows/shorebird_ci.yaml\n'
          '              - packages/bar/**\n'
          '            foo:\n'
          '              - .github/workflows/shorebird_ci.yaml\n'
          '              - packages/foo/**\n',
        ),
      );
    });

    test('--filters-only --dry-run does not modify disk', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      final workflowsDir = Directory(
        p.join(tempDir.path, '.github', 'workflows'),
      )..createSync(recursive: true);
      const original = '''
name: Custom CI
jobs:
  changes:
    steps:
      - uses: dorny/paths-filter@v3
        with:
          filters: |
            foo:
              - old/path/**
''';
      final workflowFile = File(p.join(workflowsDir.path, 'shorebird_ci.yaml'))
        ..writeAsStringSync(original);
      initGitRepo(tempDir);

      final exitCode = await runGenerate(
        tempDir,
        extra: ['--filters-only', '--dry-run'],
      );
      expect(exitCode, 0);
      expect(workflowFile.readAsStringSync(), original);
    });

    test('--filters-only fails when workflow file is missing', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      final exitCode = await runGenerate(
        tempDir,
        extra: ['--filters-only'],
      );
      expect(exitCode, 1);
    });

    test(
      '--filters-only fails when workflow has no filters: | block',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        final workflowsDir = Directory(
          p.join(tempDir.path, '.github', 'workflows'),
        )..createSync(recursive: true);
        File(
          p.join(workflowsDir.path, 'shorebird_ci.yaml'),
        ).writeAsStringSync('name: CI\njobs: {}\n');
        initGitRepo(tempDir);

        final exitCode = await runGenerate(
          tempDir,
          extra: ['--filters-only'],
        );
        expect(exitCode, 1);
      },
    );

    test(
      '--fatal-infos appends --fatal-infos in static and dynamic modes',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        createPackage(
          tempDir,
          'packages/flutter_pkg',
          'flutter_pkg',
          flutterLine: 'any',
        );
        initGitRepo(tempDir);

        await runGenerate(
          tempDir,
          extra: ['--style', 'static', '--fatal-infos'],
        );
        expect(
          readWorkflow('_shorebird_ci_dart.yaml'),
          contains('dart analyze --fatal-infos .'),
        );
        expect(
          readWorkflow('_shorebird_ci_flutter.yaml'),
          contains('flutter analyze --fatal-infos .'),
        );

        await runGenerate(tempDir, extra: ['--fatal-infos']);
        final dynamicYaml = _readMain(tempDir);
        expect(
          dynamicYaml,
          contains('dart analyze --fatal-infos .'),
        );
        expect(dynamicYaml, contains('flutter analyze --fatal-infos .'));
      },
    );

    test(
      'submodules: recursive is emitted only when .gitmodules exists',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        createPackage(
          tempDir,
          'packages/flutter_pkg',
          'flutter_pkg',
          flutterLine: 'any',
        );
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        expect(
          readWorkflow('_shorebird_ci_dart.yaml'),
          isNot(contains('submodules: recursive')),
        );
        expect(
          readWorkflow('_shorebird_ci_flutter.yaml'),
          isNot(contains('submodules: recursive')),
        );

        File(p.join(tempDir.path, '.gitmodules')).writeAsStringSync(
          '[submodule "sub"]\n\tpath = sub\n',
        );
        await runGenerate(tempDir, extra: ['--style', 'static']);
        expect(
          readWorkflow('_shorebird_ci_dart.yaml'),
          contains('submodules: recursive'),
        );
        expect(
          readWorkflow('_shorebird_ci_flutter.yaml'),
          contains('submodules: recursive'),
        );

        await runGenerate(tempDir);
        expect(_readMain(tempDir), contains('submodules: recursive'));
      },
    );

    test('dorny/paths-filter passes merge_group base_ref', () async {
      createPackage(tempDir, 'packages/foo', 'foo');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);
      expect(
        _readMain(tempDir),
        contains(r"base: ${{ github.event.merge_group.base_ref || '' }}"),
      );
    });

    test(
      'declarative shorebird_ci pubspec config flows into static jobs',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        File(
          p.join(tempDir.path, 'packages/foo/pubspec.yaml'),
        ).writeAsStringSync(
          '''
shorebird_ci:
  min_coverage: 100
  runners:
    - ubuntu-latest
    - macos-latest
    - windows-latest
  needs_redis: true
  report_on: lib/ bin/ routes/
  coverage_excludes: "**/*.g.dart **/*.freezed.dart"
  total_shards: 4
''',
          mode: FileMode.append,
        );
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final mainYaml = _readMain(tempDir);
        expect(mainYaml, contains('min_coverage: "100"'));
        expect(
          mainYaml,
          contains(
            'runners: \'["ubuntu-latest", "macos-latest", "windows-latest"]\'',
          ),
        );
        expect(mainYaml, contains('needs_redis: true'));
        expect(mainYaml, contains('report_on: "lib/ bin/ routes/"'));
        expect(
          mainYaml,
          contains('coverage_excludes: "**/*.g.dart **/*.freezed.dart"'),
        );
        expect(mainYaml, contains('total_shards: 4'));
        expect(
          readWorkflow('_shorebird_ci_dart.yaml'),
          contains(
            'mirror.gcr.io/redis/redis-stack-server@sha256:'
            '798ab84d9f266936b034ab11c4d04a2b8e4b441884c5aa7d17ac951eefdf742a',
          ),
        );
      },
    );

    test(
      'reusable workflows contain matrix, coverage, sharding, and routes',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        createPackage(
          tempDir,
          'packages/flutter_pkg',
          'flutter_pkg',
          flutterLine: 'any',
          addTestDir: true,
        );
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final dartYaml = readWorkflow('_shorebird_ci_dart.yaml');
        final flutterYaml = readWorkflow('_shorebird_ci_flutter.yaml');

        for (final yaml in [dartYaml, flutterYaml]) {
          expect(
            yaml,
            contains(
              r"os: ${{ fromJSON(github.event_name == 'pull_request' && "
              '\'["ubuntu-latest"]\' || inputs.runners) }}',
            ),
          );
          expect(yaml, contains('defaults:\n      run:\n        shell: bash'));
          expect(yaml, contains('set -f'));
          expect(yaml, contains('xargs -n 50'));
          expect(
            yaml,
            contains(r'COVERAGE_DIR="$(pwd -W 2>/dev/null || pwd)/coverage"'),
          );
          expect(
            yaml,
            contains(
              'shorebird_ci check_coverage coverage/lcov.info '
              r'--min "$MIN_COVERAGE"',
            ),
          );
          expect(() => loadYaml(yaml), returnsNormally);
        }

        expect(dartYaml, contains('package_config_scoped.json'));
        expect(dartYaml, contains('routes/.well-known'));
      },
    );
  });

  group('Run Tests step', () {
    test(
      'static and dynamic workflows omit retry_test and call test directly',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
        createPackage(
          tempDir,
          'packages/bar',
          'bar',
          flutterLine: 'any',
          addTestDir: true,
        );
        File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);
        final staticDart = readWorkflow('_shorebird_ci_dart.yaml');
        final staticFlutter = readWorkflow('_shorebird_ci_flutter.yaml');
        expect(staticDart, isNot(contains('retry_test')));
        expect(staticFlutter, isNot(contains('retry_test')));
        expect(staticDart, contains('xargs -n 50 dart test'));
        expect(staticFlutter, contains('xargs -n 50 flutter test'));

        await runGenerate(tempDir, extra: ['--style', 'dynamic']);
        final dynamicYaml = _readMain(tempDir);
        expect(dynamicYaml, isNot(contains('retry_test')));
        expect(dynamicYaml, contains('dart test --coverage=coverage'));
        expect(dynamicYaml, contains('flutter test --coverage'));
      },
    );
  });

  group('the repository-wide shorebird_ci block', () {
    void declare(String block) {
      File(
        p.join(tempDir.path, 'pubspec.yaml'),
      ).writeAsStringSync(block, mode: FileMode.append);
    }

    setUp(() {
      createWorkspaceRoot(tempDir, members: ['packages/foo']);
      createPackage(
        tempDir,
        'packages/foo',
        'foo',
        useWorkspace: true,
        addTestDir: true,
      );
    });

    test('required: true emits the aggregator w/o the flag', () async {
      declare('shorebird_ci:\n  required: true\n');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(_readMain(tempDir), contains('\n  required:\n'));
    });

    test('fatal_infos: true emits --fatal-infos w/o the flag', () async {
      declare('shorebird_ci:\n  fatal_infos: true\n');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(
        readWorkflow('_shorebird_ci_dart.yaml'),
        contains('dart analyze --fatal-infos .'),
      );
    });

    test('codecov_token_secret threads the token w/o the flag', () async {
      declare('shorebird_ci:\n  codecov_token_secret: CODECOV_TOKEN\n');
      File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(
        readWorkflow('_shorebird_ci_dart.yaml'),
        contains(r'token: ${{ secrets.CODECOV_TOKEN }}'),
      );
    });

    test('an empty codecov_token_secret reads as unset', () async {
      declare('shorebird_ci:\n  codecov_token_secret: ""\n');
      File(p.join(tempDir.path, 'codecov.yml')).writeAsStringSync('');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(
        readWorkflow('_shorebird_ci_dart.yaml'),
        isNot(contains('secrets.')),
      );
    });

    test('a block that is not a map reads as no configuration', () async {
      declare('shorebird_ci: nope\n');
      initGitRepo(tempDir);

      await runGenerate(tempDir, extra: ['--style', 'static']);

      expect(_readMain(tempDir), isNot(contains('\n  required:\n')));
      expect(
        readWorkflow('_shorebird_ci_dart.yaml'),
        contains('dart analyze --fatal-warnings .'),
      );
    });

    test('a flag still wins over a block that leaves it out', () async {
      declare('shorebird_ci:\n  required: true\n');
      initGitRepo(tempDir);

      await runGenerate(
        tempDir,
        extra: ['--style', 'static', '--fatal-infos'],
      );

      expect(_readMain(tempDir), contains('\n  required:\n'));
      expect(
        readWorkflow('_shorebird_ci_dart.yaml'),
        contains('dart analyze --fatal-infos .'),
      );
    });
  });

  test('example/shorebird_ci.yaml is what generate writes for the '
      'workspace example/README.md describes', () async {
    // pub.dev shows the example on the package's Example tab, so it must
    // not lag behind what `generate` writes.
    File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync(
      'name: my_repo\n'
      'environment:\n'
      '  sdk: ^3.6.0\n'
      'workspace:\n'
      '  - packages/app\n'
      '  - packages/core\n',
    );
    createPackage(
      tempDir,
      'packages/app',
      'app',
      sdkLine: '  sdk: ^3.6.0',
      useWorkspace: true,
      dependencies: {'core': '../core'},
    );
    createPackage(
      tempDir,
      'packages/core',
      'core',
      sdkLine: '  sdk: ^3.6.0',
      useWorkspace: true,
    );
    initGitRepo(tempDir);

    await runGenerate(tempDir, extra: ['--required']);

    expect(
      _readMain(tempDir),
      File(p.join('example', 'shorebird_ci.yaml')).readAsStringSync(),
      reason: 'Regenerate the example with the command in example/README.md.',
    );
  });
  group('zizmor', () {
    for (final style in ['dynamic', 'static']) {
      test('$style emits a read-only zizmor job that required needs', () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', style, '--required']);
        final yaml = _readMain(tempDir);
        final jobs = (loadYaml(yaml) as YamlMap)['jobs'] as YamlMap;
        final job = jobs['zizmor'] as YamlMap;

        expect(job['permissions'], {'contents': 'read'});
        expect(job.containsKey('secrets'), isFalse);
        final steps = (job['steps'] as YamlList).cast<YamlMap>();
        expect(steps.first['uses'], checkoutAction.split(' ').first);
        expect(steps.first['with'], {'persist-credentials': false});
        final install = steps[1]['run'] as String;
        for (final asset in [
          'zizmor-x86_64-unknown-linux-gnu.tar.gz',
          'zizmor-aarch64-unknown-linux-gnu.tar.gz',
        ]) {
          expect(install, contains('asset=$asset sha=${zizmorSha256[asset]}'));
        }
        expect(install, contains('/releases/download/v$zizmorVersion/'));
        expect(install, contains('sha256sum -c -'));
        final lint = steps.last['run'] as String;
        expect(lint, contains('args=(--offline .github/workflows)'));
        expect(lint, contains('if [ -d .github/actions ]; then'));
        expect(lint, contains('args+=(.github/actions)'));
        expect(lint, contains(r'zizmor "${args[@]}"'));
        expect(
          (jobs['required'] as YamlMap)['needs'] as YamlList,
          contains('zizmor'),
        );
      });
    }

    test(
      'Lint workflows step audits .github/actions only when present',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);
        await runGenerate(tempDir);

        final jobs =
            (loadYaml(_readMain(tempDir)) as YamlMap)['jobs'] as YamlMap;
        final steps = ((jobs['zizmor'] as YamlMap)['steps'] as YamlList)
            .cast<YamlMap>();
        final script = File(p.join(tempDir.path, 'lint.sh'))
          ..writeAsStringSync(steps.last['run'] as String);

        final stubDir = Directory(p.join(tempDir.path, 'stub'))..createSync();
        final stub = File(p.join(stubDir.path, 'zizmor'))
          ..writeAsStringSync('#!/bin/sh\necho "\$*"\n');
        Process.runSync('chmod', ['+x', stub.path]);

        ProcessResult runLint() => Process.runSync(
          'bash',
          ['--noprofile', '--norc', '-eo', 'pipefail', script.path],
          workingDirectory: tempDir.path,
          environment: {
            'PATH': '${stubDir.path}:${Platform.environment['PATH']}',
          },
        );

        final withoutActions = runLint();
        expect(withoutActions.exitCode, 0);
        expect(
          (withoutActions.stdout as String).trim(),
          '--offline .github/workflows',
        );

        Directory(
          p.join(tempDir.path, '.github', 'actions'),
        ).createSync(recursive: true);
        final withActions = runLint();
        expect(withActions.exitCode, 0);
        expect(
          (withActions.stdout as String).trim(),
          '--offline .github/workflows .github/actions',
        );
      },
      testOn: '!windows',
    );

    test('checkouts keep no credentials and run: steps take no '
        'template expansions of inputs', () async {
      createPackage(tempDir, 'packages/foo', 'foo', addTestDir: true);
      createPackage(
        tempDir,
        'packages/bar',
        'bar',
        flutterLine: 'any',
        addTestDir: true,
      );
      File(p.join(tempDir.path, '.cspell.json')).writeAsStringSync('{}');
      initGitRepo(tempDir);

      for (final style in ['dynamic', 'static']) {
        await runGenerate(tempDir, extra: ['--style', style]);
        final dir = Directory(p.join(tempDir.path, '.github', 'workflows'));
        for (final file in dir.listSync().whereType<File>()) {
          final doc = loadYaml(file.readAsStringSync()) as YamlMap;
          for (final job in (doc['jobs'] as YamlMap).values.cast<YamlMap>()) {
            for (final step
                in (job['steps'] as YamlList? ?? const []).cast<YamlMap>()) {
              if ('${step['uses']}'.startsWith('actions/checkout@')) {
                expect(
                  (step['with'] as YamlMap)['persist-credentials'],
                  isFalse,
                  reason: file.path,
                );
              }
              expect(
                '${step['run'] ?? ''}',
                isNot(matches(RegExp(r'\$\{\{ (inputs|matrix)\.subpackages'))),
              );
            }
          }
        }
        dir.deleteSync(recursive: true);
      }
    });

    test(
      'static calls its reusable workflows by self-repository ref',
      () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);

        await runGenerate(tempDir, extra: ['--style', 'static']);

        expect(
          _readMain(tempDir),
          contains(r'uses: $/.github/workflows/_shorebird_ci_dart.yaml'),
        );
      },
    );

    group('the run after writing', () {
      Future<String> generateWith(Zizmor zizmor) async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);
        final out = _CapturedOutput();
        final code = await IOOverrides.runZoned(
          () =>
              (CommandRunner<int>(
                'test',
                'test',
              )..addCommand(GenerateCommand(zizmor: zizmor))).run([
                'generate',
                '--repo-root',
                tempDir.path,
                '--no-update-actions',
              ]),
          stdout: () => out,
          stderr: () => out,
        );
        expect(code, 0);
        return out.text;
      }

      test('prints findings and says the job will fail on them', () async {
        final text = await generateWith(
          _FakeZizmor((
            exitCode: 13,
            stdout: 'error[x]: finding\n',
            stderr: '',
          )),
        );
        expect(text, contains('error[x]: finding'));
        expect(text, contains('The generated zizmor job fails until'));
      });

      test('says so when there are no findings', () async {
        final text = await generateWith(
          _FakeZizmor((exitCode: 0, stdout: '', stderr: 'INFO progress')),
        );
        expect(text, contains('zizmor: no findings.'));
        expect(text, isNot(contains('INFO progress')));
      });

      test("prints zizmor's own errors", () async {
        final text = await generateWith(
          _FakeZizmor((exitCode: 1, stdout: '', stderr: 'bad input\n')),
        );
        expect(text, contains('bad input'));
        expect(text, contains('zizmor exited with code 1.'));
      });

      test('carries on when the cache cannot be written', () async {
        final text = await generateWith(
          _FakeZizmor(null, error: const FileSystemException('read-only')),
        );
        expect(text, contains('Could not run zizmor'));
      });

      test('carries on when zizmor cannot be installed', () async {
        final text = await generateWith(
          _FakeZizmor(null, error: ZizmorException('offline')),
        );
        expect(text, contains('Could not run zizmor (offline)'));
      });

      test('--no-zizmor skips it', () async {
        createPackage(tempDir, 'packages/foo', 'foo');
        initGitRepo(tempDir);
        final zizmor = _FakeZizmor(
          (exitCode: 0, stdout: '', stderr: ''),
        );
        await runGenerate(
          tempDir,
          command: GenerateCommand(zizmor: zizmor),
        );
        expect(zizmor.runs, 0);
      });
    });
  });
}

class _FakeZizmor extends Zizmor {
  _FakeZizmor(this.result, {this.error});

  final ZizmorResult? result;
  final Exception? error;
  int runs = 0;

  @override
  Future<ZizmorResult> run(String repoRoot) async {
    runs++;
    if (error != null) throw error!;
    return result!;
  }
}

/// Collects what's written to stdout or stderr.
class _CapturedOutput implements Stdout {
  final _buffer = StringBuffer();

  String get text => _buffer.toString();

  @override
  void write(Object? object) => _buffer.write(object);

  @override
  void writeln([Object? object = '']) => _buffer.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _readMain(Directory repoRoot) {
  return File(
    p.join(repoRoot.path, '.github', 'workflows', 'shorebird_ci.yaml'),
  ).readAsStringSync();
}

/// The `dorny/paths-filter` patterns in a static orchestrator, by slug.
Map<String, List<String>> _readStaticFilters(String yaml) {
  final jobs = (loadYaml(yaml) as YamlMap)['jobs'] as YamlMap;
  final steps = (jobs['changes'] as YamlMap)['steps'] as YamlList;
  final step =
      steps.firstWhere((step) => (step as YamlMap)['id'] == 'filter')
          as YamlMap;
  final filters =
      loadYaml((step['with'] as YamlMap)['filters'] as String) as YamlMap;
  return {
    for (final MapEntry(key: slug, value: paths) in filters.entries)
      slug as String: (paths as YamlList).cast<String>().toList(),
  };
}

String _readAll(Directory dir) => [
  for (final f in dir.listSync().whereType<File>()) f.readAsStringSync(),
].join('\n');

/// Expects every job in every workflow under [repoRoot] to stay at
/// `contents: read`, leaving out jobs named [except]. Returns the jobs, keyed
/// by name.
Map<String, Object?> _expectReadOnlyJobs(Directory repoRoot, {String? except}) {
  final workflows = Directory(p.join(repoRoot.path, '.github', 'workflows'));
  final jobs = <String, Object?>{};
  for (final file in workflows.listSync().whereType<File>()) {
    final doc = loadYaml(file.readAsStringSync()) as YamlMap;
    jobs.addAll((doc['jobs'] as YamlMap).cast<String, Object?>());
  }
  expect(jobs, isNotEmpty);
  for (final MapEntry(key: name, value: job) in jobs.entries) {
    if (name == except) continue;
    final permissions = (job! as YamlMap)['permissions'];
    if (permissions != null) {
      expect(permissions, {'contents': 'read'}, reason: name);
    }
  }
  return jobs;
}

/// The main workflow cancels a superseded PR run, and only PR runs share a
/// group.
void _expectPrOnlyConcurrency(String yaml) {
  final doc = loadYaml(yaml) as YamlMap;
  final concurrency = doc['concurrency'] as YamlMap;
  expect(
    concurrency['group'],
    [
      r'${{ github.workflow }}',
      r'${{ github.event.pull_request.number || github.run_id }}',
    ].join('-'),
  );
  expect(concurrency['cancel-in-progress'], isTrue);
}
