import 'dart:io';

import 'package:args/args.dart';
import 'package:collection/collection.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/flutter_build_options.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform/apple/apple.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';

/// Extension on [ArgResults] to make it easier to work with options.
extension OptionFinder on ArgResults {
  /// Whether the boolean flag [name] is set, checking both the parsed
  /// arguments and any `--$name` that appears after a `--` separator (which
  /// lands in [rest] to be forwarded to the underlying Flutter command).
  ///
  /// Use this for flags that Shorebird and Flutter both understand
  /// (e.g. `--obfuscate`), so users can pass them either before or after
  /// `--` without changing behavior.
  ///
  /// Does not handle negation in [rest]: `--no-$name` after `--` is ignored,
  /// and `-- --$name --no-$name` would incorrectly report the flag as set.
  /// Safe for non-negatable flags; use a smarter scan if negation matters.
  bool flagPresent(String name) =>
      (wasParsed(name) && this[name] == true) ||
      rest.any((a) => a == '--$name');

  /// Whether the value-bearing option [name] was provided, checking both
  /// the parsed arguments and any `--$name=value` or `--$name value` form
  /// in [rest] (forwarded to the underlying Flutter command via `--`).
  ///
  /// Companion to [flagPresent] for options rather than boolean flags
  /// (e.g. `--split-debug-info=path`). Abbreviations are not considered.
  bool optionPresent(String name) =>
      wasParsed(name) ||
      rest.any((a) => a == '--$name' || a.startsWith('--$name='));

  /// Detects flags even when passed to underlying commands via a `--`
  /// separator.
  String? findOption(String name, {required ArgParser argParser}) {
    if (wasParsed(name)) {
      return this[name] as String?;
    }

    // We would ideally check for abbreviations here as well, but ArgResults
    // doesn't expose its parser (which we could use to get the list of
    // [Options] being parsed) or an abbreviations map.
    final abbr = argParser.options.values
        .firstWhereOrNull((option) => option.name == name)
        ?.abbr;

    final flagsToCheck = ['--$name', if (abbr != null) '-$abbr'];

    for (var i = 0; i < rest.length; i++) {
      for (final flag in flagsToCheck) {
        if (rest[i] == flag && i + 1 < rest.length) {
          return rest[i + 1];
        }
        final flagEqualsStart = '$flag=';
        if (rest[i].startsWith(flagEqualsStart)) {
          return rest[i].substring(flagEqualsStart.length);
        }
      }
    }

    return null;
  }
}

/// The public key PEM already resolved for each parse.
///
/// A release or patch needs the key more than once (for each build, and
/// again to verify each signature), but `--public-key-cmd` is a user command
/// that may prompt or may not return the same key twice, so it runs at most
/// once per invocation and every caller sees the same key.
final _publicKeyPemCache = Expando<Future<String?>>('publicKeyPem');

/// Whether [CodeSign.warnIfPublicKeyBelowRecommended] has run for each
/// parse, so a release of several platforms warns once.
final _publicKeySizeWarned = Expando<Future<void>>('publicKeySizeWarned');

/// Extension on [ArgResults] to provide code signing related extensions.
extension CodeSign on ArgResults {
  /// Resolves the public key PEM string from the configured source, as
  /// [CodeSigner.canonicalPublicKeyPem] re-encodes it.
  ///
  /// The result is resolved once per parse and reused by later calls.
  ///
  /// Returns null if no public key is configured. Throws
  /// [ProcessException] if a command-based key fails, and
  /// [FormatException] if the key is not exactly one PEM public key, which
  /// a private key never is.
  Future<String?> resolvePublicKeyPem() =>
      _publicKeyPemCache[this] ??= _readPublicKeyPem();

  Future<String?> _readPublicKeyPem() async {
    final publicKeyFile = file(CommonArguments.publicKeyArg.name);
    final publicKeyCmd = this[CommonArguments.publicKeyCmd.name] as String?;
    final String pem;
    if (publicKeyFile != null) {
      pem = publicKeyFile.readAsStringSync();
    } else if (publicKeyCmd != null &&
        wasParsed(CommonArguments.publicKeyCmd.name)) {
      pem = await codeSigner.runPublicKeyCmd(publicKeyCmd);
    } else {
      return null;
    }
    return codeSigner.canonicalPublicKeyPem(pem);
  }

  /// Warns, once per parse, when the customer's public key is smaller than
  /// [recommendedPublicKeyBits].
  ///
  /// Only a release calls this: a patch must use the key its release was
  /// built with, so warning there would repeat on every patch with nothing
  /// the user could change.
  Future<void> warnIfPublicKeyBelowRecommended() =>
      _publicKeySizeWarned[this] ??= _warnIfPublicKeyBelowRecommended();

  Future<void> _warnIfPublicKeyBelowRecommended() async {
    final pem = await resolvePublicKeyPem();
    if (pem == null) return;
    final bits = codeSigner.publicKeyBits(pem);
    if (bits == null || bits >= recommendedPublicKeyBits) return;
    logger.warn(
      'Your patch-signing key is $bits-bit RSA. We recommend RSA keys of at '
      'least $recommendedPublicKeyBits bits. A release keeps the key it was '
      'built with, so to change keys, make a new release with a new key: '
      '$docsUrl/code-push/guides/patch-signing/',
    );
  }

  /// Whether a release signs its patches (`--patch-signing`, on by default):
  /// with the customer's key if one is passed, else a Shorebird-managed key.
  bool get patchSigningEnabled =>
      this[CommonArguments.patchSigningArg.name] == true;

  /// Get the public key from either file or command, base64-encoded in
  /// [encoding].
  ///
  /// Returns null if no public key is configured.
  Future<String?> getEncodedPublicKey({
    required PatchPublicKeyEncoding encoding,
  }) async {
    try {
      final pem = await resolvePublicKeyPem();
      if (pem == null) return null;
      return codeSigner.base64PublicKeyFromPem(pem, encoding: encoding);
    } on ProcessException catch (e) {
      logger
        ..err(
          'Failed to run '
          '--${CommonArguments.publicKeyCmd.name}: ${e.message}',
        )
        ..info(
          'Run the command in your shell to see why it fails; it must print '
          'a PEM-encoded public key to stdout and exit 0.',
        );
      throw ProcessExit(ExitCode.software.code);
    } on InvalidPublicKeyException catch (e) {
      _logInvalidPublicKey(e.message);
      throw ProcessExit(ExitCode.software.code);
    } on FormatException catch (e) {
      _logInvalidPublicKey('is not a valid public key: ${e.message}');
      throw ProcessExit(ExitCode.software.code);
      // Malformed PEM content causes ASN1 parsing errors (RangeError, etc.)
      // ignore: avoid_catching_errors
    } on Error catch (e) {
      // ASN1 parsing errors for malformed PEM content
      _logInvalidPublicKey('is not a valid public key: $e');
      throw ProcessExit(ExitCode.software.code);
    }
  }

  /// Reports a malformed public key, naming whichever option supplied it.
  void _logInvalidPublicKey(String problem) {
    if (file(CommonArguments.publicKeyArg.name) != null) {
      logger
        ..err('The --${CommonArguments.publicKeyArg.name} file $problem')
        ..info('The file must contain only a PEM-encoded public key.');
    } else {
      logger
        ..err('The --${CommonArguments.publicKeyCmd.name} output $problem')
        ..info(
          'The command must print only a PEM-encoded public key to stdout.',
        );
    }
  }
}

/// Extension on [ArgResults] for Apple-only arguments shared by
/// `shorebird release` and `shorebird patch`.
extension AppleArgs on ArgResults {
  /// Whether to sign the Apple app bundle with Apple code signing
  /// (`--codesign`, on by default).
  ///
  /// Unrelated to [CodeSign], which handles Shorebird patch signing keys.
  bool get appleCodesign => this['codesign'] == true;

  /// Validates the `--export-options-plist` file, if one was passed.
  ///
  /// Logs an error and exits with [ExitCode.usage] if the plist would make
  /// Xcode rewrite the build number. See [assertValidExportOptionsPlist].
  void assertValidExportOptionsPlistArg() {
    final exportOptionsPlistFile = file(
      CommonArguments.exportOptionsPlistArg.name,
    );
    if (exportOptionsPlistFile == null) return;
    try {
      assertValidExportOptionsPlist(exportOptionsPlistFile);
    } on InvalidExportOptionsPlistException catch (error) {
      logger.err(error.message);
      throw ProcessExit(ExitCode.usage.code);
    }
  }
}

/// Extension on [ArgResults] to provide file related extensions.
extension FileArgs on ArgResults {
  /// Returns a [File] from the argument [name] or null if the argument was not
  /// provided.
  File? file(String name) {
    final path = this[name] as String?;
    if (path == null) {
      return null;
    }
    return File(path);
  }
}

/// Extension on [ArgResults] to provide forwarded arguments.
extension ForwardedArgs on ArgResults {
  bool _isPositionalArgPlatform(String arg) =>
      ReleaseType.values.any((target) => target.cliName == arg);

  /// All parsed args with the given name. Because of multi-options, there may
  /// be multiple values for a single name, so we return a potentially empty
  /// [Iterable<String>] instead of a [String?].
  Iterable<String> _argsNamed(String name) {
    if (!wasParsed(name)) {
      return [];
    }

    final value = this[name];
    if (value is List) {
      return value.map((a) => '--$name=$a');
    } else {
      return ['--$name=$value'];
    }
  }

  /// Returns `['--$name']` when the boolean flag [name] was parsed and is
  /// `true`, or an empty iterable otherwise.
  Iterable<String> _flagNamed(String name) {
    if (!wasParsed(name)) {
      return [];
    }
    final value = this[name] as bool;
    return value ? ['--$name'] : [];
  }

  /// The [FlutterBuildOption] as it was passed. Commands that read
  /// [forwardedArgs] register these with
  /// [FlutterBuildOptionsArgParser.addFlutterBuildOptions].
  Iterable<String> _flutterBuildArgs(FlutterBuildOption option) {
    final name = option.name;
    if (!wasParsed(name)) return [];
    final value = this[name];
    return switch (value) {
      true => ['--$name'],
      false => ['--no-$name'],
      _ => (value as List<String>).map((v) => '--$name=$v'),
    };
  }

  /// A list of arguments parsed by Shorebird commands that will be forwarded
  /// to the underlying Flutter commands (that is, placed after `--`).
  List<String> get forwardedArgs {
    final List<String> forwarded;
    if (rest.isNotEmpty && _isPositionalArgPlatform(rest.first)) {
      // A `.dart` positional after the platform is passed as `--target` by
      // the command, so it must not also be forwarded.
      forwarded = rest.skip(positionalTarget == null ? 1 : 2).toList();
    } else {
      forwarded = rest.toList();
    }

    forwarded.addAll([
      ..._argsNamed(CommonArguments.dartDefineArg.name),
      ..._argsNamed(CommonArguments.dartDefineFromFileArg.name),
      ..._argsNamed(CommonArguments.buildNameArg.name),
      ..._argsNamed(CommonArguments.buildNumberArg.name),
      ..._argsNamed(CommonArguments.splitDebugInfoArg.name),
      ..._argsNamed(CommonArguments.exportMethodArg.name),
      ..._argsNamed(CommonArguments.exportOptionsPlistArg.name),
      ..._flagNamed(CommonArguments.obfuscateArg.name),
      for (final option in flutterBuildOptions) ..._flutterBuildArgs(option),
    ]);

    return forwarded;
  }
}
