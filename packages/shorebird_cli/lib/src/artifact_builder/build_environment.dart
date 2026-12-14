import 'dart:io';

import 'package:path/path.dart' as p;

/// A small snapshot of the build environment, sent with the build trace
/// summary as part of the performance metrics Shorebird collects about
/// builds. It holds only booleans, small integer counts and a categorical
/// CI-provider name: no paths, URLs, or user, project or job identifiers.
///
/// It answers two questions:
/// - Was a slow build slow because no caching is configured, or slow
///   despite caching? This decides where Shorebird invests in build
///   caching.
/// - Which CI providers do our customers build on? This lets Shorebird
///   best support the CI providers our customers use.
class BuildEnvironment {
  /// Creates a [BuildEnvironment] directly from already-detected fields.
  /// Tests use this; production code uses [BuildEnvironment.detect].
  BuildEnvironment({
    required this.isCi,
    required this.ciProvider,
    required this.gradleBuildCacheEnabled,
    required this.gradleConfigurationCacheEnabled,
    required this.gradleParallelEnabled,
    required this.gradleDaemonEnabled,
    required this.gradleDevelocityDetected,
    required this.gradleInitScriptCount,
    required this.iosCcacheAvailable,
  });

  /// Detect everything about the current process's environment that's
  /// relevant to build-caching analysis. [projectRoot] is the Flutter
  /// project root (used for `gradle.properties` / `settings.gradle*`
  /// detection); when null, only env vars and `~/`-scoped detection runs.
  factory BuildEnvironment.detect({
    required Map<String, String> environment,
    Directory? homeDir,
    Directory? projectRoot,
  }) {
    final ciProvider = detectCiProvider(environment);
    // `detectCiProvider` already falls through to 'other' when CI=true
    // without a more specific provider match, so provider ⇒ isCi covers it.
    final isCi = ciProvider != null;

    // Gradle properties: user-global first, project-local overrides last.
    File? prop(String? base, List<String> rest) {
      if (base == null) return null;
      return File(p.joinAll([base, ...rest]));
    }

    final gradleProps = <String, String>{
      ..._readPropsFile(
        prop(homeDir?.path, const ['.gradle', 'gradle.properties']),
      ),
      ..._readPropsFile(
        prop(projectRoot?.path, const ['android', 'gradle.properties']),
      ),
      ..._readPropsFile(
        prop(projectRoot?.path, const ['gradle.properties']),
      ),
    };

    // Returns null when the property isn't set (caller applies its own
    // default via `?? <value>`); Gradle's own defaults differ across
    // properties so there's no single fallback that fits all callers.
    bool? propBool(String key) {
      final v = gradleProps[key];
      if (v == null) return null;
      return v.trim().toLowerCase() == 'true';
    }

    return BuildEnvironment(
      isCi: isCi,
      ciProvider: ciProvider,
      // Gradle build cache: opt-in, default off in vanilla Gradle.
      gradleBuildCacheEnabled: propBool('org.gradle.caching') ?? false,
      // Gradle configuration cache: opt-in.
      gradleConfigurationCacheEnabled:
          propBool('org.gradle.configuration-cache') ?? false,
      // Parallel project execution: default off.
      gradleParallelEnabled: propBool('org.gradle.parallel') ?? false,
      // Daemon: default ON (skip false-positive when explicitly disabled).
      gradleDaemonEnabled: propBool('org.gradle.daemon') ?? true,
      gradleDevelocityDetected: _detectDevelocity(projectRoot, homeDir),
      gradleInitScriptCount: _countInitScripts(homeDir),
      iosCcacheAvailable: _detectCcache(environment),
    );
  }

  /// CI environment indicator. Aggregated; we don't care which run.
  final bool isCi;

  /// Categorical CI provider name: `other` on a CI we don't recognize,
  /// null when not on CI.
  final String? ciProvider;

  /// `org.gradle.caching=true` present in user-global or project-level
  /// `gradle.properties`. The single most actionable bit: a team without
  /// this on is leaving the easiest cache win on the table.
  final bool gradleBuildCacheEnabled;

  /// `org.gradle.configuration-cache=true` — Gradle's newer config-time
  /// cache. Less impactful than build cache but adds up.
  final bool gradleConfigurationCacheEnabled;

  /// `org.gradle.parallel=true`.
  final bool gradleParallelEnabled;

  /// `org.gradle.daemon`. Default on; explicit-false would surface here.
  final bool gradleDaemonEnabled;

  /// Develocity (formerly Gradle Enterprise) plugin detected in
  /// `settings.gradle{.kts}` or via a user-global init script.
  final bool gradleDevelocityDetected;

  /// Number of `*.gradle{.kts}` files in `~/.gradle/init.d/`. Init scripts
  /// are how teams typically auto-apply remote-cache plugins.
  final int gradleInitScriptCount;

  /// `ccache` binary available on PATH — could front xcodebuild's clang.
  final bool iosCcacheAvailable;

  /// JSON form. All fields are upload-safe (booleans, small ints, a
  /// categorical enum).
  Map<String, Object?> toJson() => <String, Object?>{
    'isCi': isCi,
    'ciProvider': ciProvider,
    'gradle': <String, Object?>{
      'buildCacheEnabled': gradleBuildCacheEnabled,
      'configurationCacheEnabled': gradleConfigurationCacheEnabled,
      'parallelEnabled': gradleParallelEnabled,
      'daemonEnabled': gradleDaemonEnabled,
      'develocityDetected': gradleDevelocityDetected,
      'initScriptCount': gradleInitScriptCount,
    },
    'ios': <String, Object?>{'ccacheAvailable': iosCcacheAvailable},
  };

  /// CI vendor → presence-indicator env var, ordered by specificity.
  ///
  /// We record which CI provider a build ran on so Shorebird can best
  /// support the CI providers our customers use. Only the categorical
  /// provider name below is recorded. The variable's value, and any path,
  /// URL, job or project identifier, is never read into the snapshot.
  ///
  /// Presence-check (rather than value-compare) to stay robust against
  /// case/quoting variation across vendors — e.g. Azure's `TF_BUILD`
  /// is documented as "True" with a leading capital, GitHub's
  /// `GITHUB_ACTIONS` as "true"; presence sidesteps the inconsistency.
  ///
  /// Specific providers come first; the generic `CI` marker is last
  /// so it only matches when no vendor-specific var is set. Order
  /// among the specific providers mostly doesn't matter, since they're
  /// mutually exclusive in practice. The exception is Harness, whose
  /// Drone-based runner also sets Drone's variables, so it comes first.
  static const _ciProviders = <(String envVar, String provider)>[
    // https://docs.github.com/actions/learn-github-actions/variables#default-environment-variables
    ('GITHUB_ACTIONS', 'github'),
    // https://docs.gitlab.com/ci/variables/predefined_variables/
    ('GITLAB_CI', 'gitlab'),
    // https://circleci.com/docs/variables/
    ('CIRCLECI', 'circle'),
    // https://devcenter.bitrise.io/en/references/available-environment-variables.html
    ('BITRISE_IO', 'bitrise'),
    // https://www.jenkins.io/doc/book/pipeline/jenkinsfile/#using-environment-variables
    ('JENKINS_URL', 'jenkins'),
    // https://buildkite.com/docs/pipelines/environment-variables
    ('BUILDKITE', 'buildkite'),
    // https://learn.microsoft.com/azure/devops/pipelines/build/variables
    ('TF_BUILD', 'azure'),
    // https://docs.aws.amazon.com/codebuild/latest/userguide/build-env-ref-env-vars.html
    ('CODEBUILD_BUILD_ID', 'codebuild'),
    // https://support.atlassian.com/bitbucket-cloud/docs/variables-and-secrets/
    ('BITBUCKET_BUILD_NUMBER', 'bitbucket'),
    // https://www.jetbrains.com/help/teamcity/predefined-build-parameters.html
    ('TEAMCITY_VERSION', 'teamcity'),
    // https://docs.travis-ci.com/user/environment-variables#default-environment-variables
    ('TRAVIS', 'travis'),
    // https://www.appveyor.com/docs/environment-variables/
    ('APPVEYOR', 'appveyor'),
    // https://docs.codemagic.io/yaml-basic-configuration/environment-variables/
    ('CM_BUILD_ID', 'codemagic'),
    // https://developer.apple.com/documentation/xcode/environment-variable-reference
    ('CI_XCODE_CLOUD', 'xcode_cloud'),
    // https://docs.appcircle.io/environment-variables/appcircle-specific-environment-variables
    ('AC_APPCIRCLE', 'appcircle'),
    // https://docs.semaphore.io/reference/env-vars
    ('SEMAPHORE', 'semaphore'),
    // https://developer.harness.io/docs/continuous-integration/use-ci/optimize-and-more/ci-env-var
    // Before Drone: Harness CI also sets `DRONE=true`. Not
    // `HARNESS_ACCOUNT_ID`, which Harness's Terraform provider has users
    // export on their own machines.
    ('HARNESS_BUILD_ID', 'harness'),
    // https://docs.drone.io/pipeline/environment/reference/drone/
    ('DRONE', 'drone'),
    // Generic CI indicator set by GitHub Actions, GitLab, CircleCI,
    // Travis, Bitbucket, Buildkite, and others — catches the
    // long tail without enumerating every vendor.
    ('CI', 'other'),
  ];

  /// The CI provider [env] says the process runs on, `other` for a CI that
  /// sets only the generic `CI` variable, or null when not on CI.
  static String? detectCiProvider(Map<String, String> env) {
    // Woodpecker sets no variable of its own, only generic names with
    // its name as the value, so it is matched by value.
    // https://woodpecker-ci.org/docs/usage/environment
    if (env['CI_SYSTEM_NAME'] == 'woodpecker') return 'woodpecker';
    for (final (envVar, provider) in _ciProviders) {
      if (env[envVar] != null) return provider;
    }
    return null;
  }

  /// Reads a `key=value` properties file, returning empty when missing.
  static Map<String, String> _readPropsFile(File? file) {
    if (file == null || !file.existsSync()) return const <String, String>{};
    final out = <String, String>{};
    for (final line in file.readAsLinesSync()) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#') || t.startsWith('!')) continue;
      final eq = t.indexOf('=');
      if (eq <= 0) continue;
      out[t.substring(0, eq).trim()] = t.substring(eq + 1).trim();
    }
    return out;
  }

  /// Detect Develocity (or its predecessor "Gradle Enterprise") via
  /// `settings.gradle{.kts}` plugin block or a user-global init script
  /// referencing the plugin id. Best-effort substring match.
  static bool _detectDevelocity(Directory? projectRoot, Directory? homeDir) {
    bool fileMentionsDevelocity(File f) {
      if (!f.existsSync()) return false;
      final content = f.readAsStringSync();
      return content.contains('com.gradle.develocity') ||
          content.contains('com.gradle.enterprise') ||
          content.contains('develocity {') ||
          content.contains('gradleEnterprise {');
    }

    if (projectRoot != null) {
      final candidates = <File>[
        File(p.join(projectRoot.path, 'android', 'settings.gradle')),
        File(p.join(projectRoot.path, 'android', 'settings.gradle.kts')),
      ];
      for (final f in candidates) {
        if (fileMentionsDevelocity(f)) return true;
      }
    }
    if (homeDir != null) {
      final initDir = Directory(p.join(homeDir.path, '.gradle', 'init.d'));
      if (initDir.existsSync()) {
        for (final entry in initDir.listSync()) {
          if (entry is File &&
              (entry.path.endsWith('.gradle') ||
                  entry.path.endsWith('.gradle.kts'))) {
            if (fileMentionsDevelocity(entry)) return true;
          }
        }
      }
    }
    return false;
  }

  static int _countInitScripts(Directory? homeDir) {
    if (homeDir == null) return 0;
    final initDir = Directory(p.join(homeDir.path, '.gradle', 'init.d'));
    if (!initDir.existsSync()) return 0;
    return initDir
        .listSync()
        .whereType<File>()
        .where(
          (f) => f.path.endsWith('.gradle') || f.path.endsWith('.gradle.kts'),
        )
        .length;
  }

  static bool _detectCcache(Map<String, String> env) {
    final pathEnv = env['PATH'];
    if (pathEnv == null) return false;
    for (final dir in pathEnv.split(Platform.isWindows ? ';' : ':')) {
      if (dir.isEmpty) continue;
      final candidate = File(p.join(dir, 'ccache'));
      if (candidate.existsSync()) return true;
    }
    return false;
  }
}
