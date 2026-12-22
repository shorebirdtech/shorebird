# Release Notes

<!--
cspell:words pubspec erickzanardo xcframeworks cupertino codesign codecov rkishan appbundle proto tlsv kingdomseed Peetee Aditya serde bipatch GLES lipo impellerc cmdline symbolicate VoiceOver OverlayPortal Reorderable XCUITest rustls webpki xcconfig boringssl NSURLSession HttpURLConnection DWARF dSYM notarization ContextMenuButtonKind monorepos symlinked GHSA
 -->

## 1.6.160 (December 22, 2026)

- ❓ Chore: bump shorebird_ci to 0.3.6 and regenerate CI workflows
- ❓ Chore: prepare for release 1.6.159
- ❓ Feat(shorebird_cli): add --patch-group to patch lifecycle commands
- ❓ Feat(shorebird_cli): forward nativeFingerprint and nativeCache in v14
- ❓ Feat(shorebird_cli): add sequential 2-phase --patch-group to patch
- ❓ Test(e2e): add-to-app engine built but never run keeps its patch
- ❓ Fix(e2e): poll Android log dumps instead of following logcat
- ❓ Ci(e2e): drop the stable cli leg on a dispatch from a branch
- ❓ Test(e2e): require a never-run add-to-app engine to check for updates,
  behind a flag
- ❓ Test(e2e): late run, second engine, crash recovery and failed load must
  still get the next patch
- ❓ Fix(shorebird_cli): sort build folder names in the multiple-kernels error
- ❓ Chore: make Flutter 3.50.3 the CLI's default Flutter
- ❓ Chore: release Flutter 3.50.3-rc7
- ❓ Feat(shorebird): wire zone observer and isolate error coexistence
- ❓ Ci(shorebird): pull actionlint through mirror.gcr.io, not Docker Hub
- ❓ Feat(shorebird): add machine-bound NativeShellManifest verifier
- ❓ Ci: use an sdkmanager that checks its downloads
- ❓ Feat(shorebird): add Android native fingerprint walker and signals
- ❓ Feat(shorebird): add zero-decompression artifact shell digest helper
- ❓ Feat(shorebird): add Apple native tree fingerprinting and signals
- ❓ Feat(shorebird): add NativeShellCacheStore with locking and 5 GB LRU
- ❓ Feat(shorebird): emit native fingerprint and shell hash in traces
- ❓ Feat(shorebird): add streaming Android native shell zip rewriter
- ❓ Feat(shorebird): add Apple APFS shell restorer and codesign verifier
- ❓ Refactor(shorebird): one launch state machine in the engine Updater
- ❓ Feat(shorebird): add --shorebird-native-cache flag and coordinator
- ❓ Feat(shorebird): add Android native shell signing helper
- ❓ Feat(shorebird): add Apple native shell swapper
- ❓ Ci(shorebird): download the Metal Toolchain when an iOS build node lacks it
- ❓ Feat(shorebird): add Android native shell swapper
- ❓ Feat(shorebird): expose native cache hooks and zip ABI guard
- ❓ Fix(shorebird): choose the patch a process runs once, code and assets
  together
- ❓ Fix(shorebird): check for updates once the engine is built, run or not
- ❓ Feat(shorebird): add native build cache session helper
- ❓ Feat(shorebird): wire native build cache into iOS builds
- ❓ Feat(shorebird): wire native build cache into Android builds
- ❓ Feat(shorebird): wire native build cache into macOS builds
- ❓ Fix(shorebird): overwrite stale macOS .app_filename on cache hit
- ❓ Fix(shorebird): unblock macOS and iOS native build cache hits
- ❓ Chore: bump Dart to fd202ea
- ❓ Fix(shorebird): raise timeout on multi-process NativeShellCacheStore test
- ❓ Fix(shorebird): resolve pub workspace package_config and cwd in cache store
  test
- ❓ Fix(updater): walk through Dart arm64 FFI exit frames
- ❓ Fix(updater): detect kernel sigaction resets and block SA_NODEFER
- ❓ Fix(updater): write crash record before chaining and preserve errno
- ❓ Chore(deps): bump github/codeql-action/upload-sarif from 4.39.5 to 4.39.6 in
  the gh-deps group across 1 directory
- ❓ Fix(updater): standard HTTP resume; a whole download is never resumed past
  its end
- ❓ Feat(updater): require https for every URL the updater fetches
- ❓ Fix(updater): fail a ureq request after 60 s without progress
- ❓ Fix(updater): one update at a time per app across processes, so a concurrent
  install can't mark a patch bad
- ❓ Docs: boot state machine describes the cross-process locks
- ❓ Docs: add the updater trust model
- ❓ Feat(vm): expose has_error_listener and guarded zone error observer
- ❓ Fix(aot_tools): make afterClassTable optional in DebugBundle
- ❓ Fix(vm): key selector hash on normalized library URI
- ❓ Fix(vm): hash pre-tree-shake canonical selector root member
- ❓ Fix(vm): wire microtask loop in DartAPI_SetUncaughtZoneErrorObserver

Flutter 3.50.3 and Dart 3.14.3.

## 1.6.159 (December 17, 2026)

- ✨ `shorebird patch` skips assets matching `assets.ignore`, stops before upload
  when changed assets exceed `assets.max_size_bytes`, warns above
  `assets.warn_size_bytes`, and lists per-asset size changes and skipped native
  files
- 🐛 `shorebird login` on Windows opens the whole sign-in URL instead of one cut
  off at the first `&`, so sign-in completes
- 🐛 On Windows, looking up a Flutter revision that isn't installed no longer
  runs a slow `git fetch` every time
- 🐛 Building with a Flutter commit that has no release version shows `Flutter
  revision <hash>` instead of `null` or `unknown`

Flutter 3.50.3 and Dart 3.14.3 are unchanged from 1.6.158.

## 1.6.158 (December 16, 2026)

- ✨ The first build on a new Flutter version downloads far less: only the
  artifacts for the platform being built, without Flutter's internal Android
  files unless a plugin needs them, plus a smaller Dart SDK download
- ✨ Crash reports keep up to 64 frames, capture uncaught exceptions in
  background isolates, and name host app frames on Android, whose arm64 release
  builds now keep frame pointers for native unwinding
- 🐛 iOS apps launched before the device's first unlock capture crashes once it
  unlocks
- 🐛 Patched iOS and macOS apps no longer hang or slow down when patch code
  calls unchanged Dart functions
- 🐛 Fixed a crash, sometimes at launch, in iOS apps when an error unwinds out of
  an FFI call, even with no patch installed (#4549)
- 🐛 Asset patches no longer fail when Flutter regenerates
  `NativeAssetsManifest.json`
- 🐛 Uploads rejected with a generic HTTP 413 show the server's error instead of
  a misleading asset size limit message

Flutter 3.50.3 and Dart 3.14.3.

## 1.6.157 (December 15, 2026)

- ✨ Crash reports show source file and line for Dart frames, and name more
  frames from iOS and macOS dSYMs, including Dart stubs and host app code
- ✨ Native crashes are reported with the crashed thread's stack instead of being
  dropped
- 🐛 Android release builds on Flutter 3.50.x no longer turn on HCPP by default,
  matching stock Flutter stable
- 🐛 `shorebird patch --dry-run` checks every target instead of stopping after
  the first, and patching releases on different Flutter versions in one run no
  longer reuses build state between them
- 🐛 Long builds and retried requests no longer fail on an access token that
  expired mid-command
- 🐛 `shorebird flutter versions list` shows Flutter versions published since
  your last fetch
- 🐛 Devices re-download a cached patch whose file was cut short instead of
  marking the patch bad

Flutter 3.50.3 and Dart 3.14.3.

## 1.6.156 (December 8, 2026)

- ✨ When asset patching is enabled, asset patches can carry up to 100 MiB of
  changed assets, up from 5 MiB
- ✨ iOS and macOS releases upload a symbol index from their dSYMs when crash
  reporting is enabled, so native crash frames are symbolicated
- 🐛 `.so`, `.dex` and framework files shipped as Flutter assets no longer flag
  native changes
- 🐛 The `Podfile.lock` warning shows before the native change prompt, and in CI
  before the patch fails
- 🐛 `shorebird patch ios` and `shorebird patch macos` no longer flag native
  changes for unchanged exported functions or rebuilt `__DATE__` and `__TIME__`
  strings
- 🔧 When asset patching is enabled, `shorebird patch` always ships changed
  `flutter_assets` on asset-capable releases, and the hidden `--no-assets` flag
  is gone
- 🔧 `shorebird patch ios`, `shorebird patch macos` and `shorebird patch
  ios-framework` in CI warn and continue on native changes unless `Podfile.lock`
  also changed

Flutter 3.50.2 and Dart 3.14.2 are unchanged from 1.6.155.

## 1.6.155 (December 6, 2026)

- ✨ `shorebird release --no-upload` saves a release manifest, `--export-dir`
  copies the build and its manifest into a folder you can move, and `shorebird
  release --upload-from` publishes it later from any machine, even after
  re-signing
- ✨ `shorebird release` builds with the `flutter_version` pinned in
  `shorebird.yaml`, says which Flutter it uses, and warns when the `flutter` on
  your PATH is a different version
- ✨ Shorebird's `bin` now includes `flutter` and `dart` that run your project's
  pinned Flutter, or fall back to another Flutter on your PATH when there's no
  pin
- 🐛 Dart crash reports name the right release or patch for each frame, and stub
  frames near the top no longer push out deeper Dart frames

Flutter 3.50.2 and Dart 3.14.2.

## 1.6.154 (December 4, 2026)

- ✨ Apple Silicon-only macOS apps can be released and patched without the
  `com.apple.security.cs.allow-unsigned-executable-memory` entitlement, as macOS
  arm64 patches now run through the interpreter like iOS
- ✨ Apps with `crash_reporting: true` in `shorebird.yaml` capture native crashes
  and unhandled Dart exceptions on devices and report them on the next launch
- ✨ iOS and macOS release and patch builds are faster
- 🐛 `shorebird patch macos` no longer fails on Apple Silicon-only releases
- 🐛 Devices that switch to a track with a lower patch and back boot the higher
  patch again

Flutter 3.50.1 and Dart 3.14.0.

## 1.6.153 (December 4, 2026)

- ✨ `shorebird account billing` shows your plan and overage settings, `shorebird
  account billing update` changes patch overage, app overage and the monthly
  spend cap, and `shorebird account billing portal` opens Stripe's billing
  portal
- ✨ `shorebird releases production` shows whether a release is production on
  Android and iOS, and `--set` marks it production, not production or automatic
- ✨ `shorebird release` and `shorebird patch` upload a symbol index for crash
  symbolication without needing `--split-debug-info`
- 🐛 `--verbose` works with `--json`, with verbose logs on stderr and only the
  JSON on stdout
- 🐛 `shorebird patch ios` and `shorebird patch macos` no longer flag native
  changes when a rebuild moves or reorders constants and data pointers
- 🔧 `shorebird release` warns when the patch-signing key is under 3072-bit RSA
- 🔧 `shorebird usage` at the install limit points plan owners to `shorebird
  account billing update` instead of the console

Flutter 3.50.1 and Dart 3.14.0 are unchanged from 1.6.152.

## 1.6.152 (December 1, 2026)

- ✨ iOS and macOS patches that remove a call, branch, class or tear-off keep
  more of the release's unchanged code linked, so less of the app runs slower
  after patching
- ✨ iOS releases are smaller and `shorebird patch ios` builds faster
- 🐛 `shorebird patch ios`, `shorebird patch macos` and `shorebird patch
  ios-framework` in CI warn and continue on Xcode layout shifts with no native
  change, instead of failing, when `Podfile.lock` and framework versions match
  the release's
- 🐛 iOS apps with no patch installed run virtual calls, closures and dynamic
  calls faster, closer to stock Flutter

Flutter 3.50.1 and Dart 3.14.0.

## 1.6.151 (December 1, 2026)

Flutter 3.50.1 and Dart 3.14.0 are unchanged from 1.6.150.

## 1.6.150 (December 1, 2026)

- ✨ `shorebird patch` gives patches for different platforms built from the same
  commit one shared patch number, with `--patch-key` to choose the link key and
  `--no-link` to opt out, and `--json` reports each platform's link result
- ✨ `shorebird patches rollback`, `rollforward`, `set-track`, `rollout` and
  `info` act on every platform under a patch number, with `--platforms` to pick
  some, and `shorebird patches list` shows one line per patch number with its
  platforms
- ✨ `shorebird release` and `shorebird patch` upload a symbol index for crash
  symbolication when crash reporting is enabled for the app
- 🐛 `shorebird patch ios` and `shorebird patch macos` no longer flag native
  changes when a rebuild shifts the app's data sections
- 🐛 An interrupted `shorebird preview` no longer leaves partial downloads that
  later runs reuse
- 🐛 Windows installs fall back to building the CLI when the prebuilt CLI fails
  to unzip, instead of failing at startup
- 🔧 `shorebird flutter path` no longer downloads a missing Flutter, and exits
  with a hint to run `shorebird flutter precache` instead

Flutter 3.50.1 and Dart 3.14.0 are unchanged from 1.6.149.

## 1.6.149 (November 23, 2026)

- ✨ The first run after an install or `shorebird upgrade` downloads a
  prebuilt Shorebird CLI on macOS, Linux and Windows x64 instead of cloning
  Flutter and compiling the CLI, and installs the CLI's own Flutter only when
  a command uses it, so a cold CI run that builds with `--flutter-version`
  no longer downloads two Flutters
- ✨ `shorebird flutter path` prints the directory of the Flutter Shorebird
  builds with, with `--flutter-version` to pick a version installed by
  `shorebird flutter precache` and `--json` for the path and revision
- 🐛 Setup output on the first run after an install or `shorebird upgrade` goes
  to stderr, so `$(shorebird ...)` captures only the command's output

Flutter 3.50.1 and Dart 3.14.0 are unchanged from 1.6.148.

## 1.6.148 (November 23, 2026)

- ✨ `shorebird flutter precache` installs a Flutter version and the artifacts
  Android and iOS releases and patches download, ahead of any build, with
  `--flutter-version` to pick the version
- 🐛 `shorebird release macos` and `shorebird patch macos` refuse
  `--no-codesign` before building, with a hint pointing at Xcode's signing
  settings, instead of failing partway through the build

Flutter 3.50.1 and Dart 3.14.0 are unchanged from 1.6.147.

## 1.6.147 (November 23, 2026)

- ✨ `shorebird usage` adds a line for installs from other organizations sharing
  the plan, so the app rows add up to the total
- 🐛 `shorebird patch ios` and `shorebird patch macos` no longer flag native
  changes when a relink only moves Swift type names

Flutter 3.50.1 and Dart 3.14.0 are unchanged from 1.6.146.

## 1.6.146 (November 20, 2026)

- 🐦 Flutter 3.50.1 / Dart 3.14.0 support
  - Fix Android builds silently omitting dotfile assets such as `.env` or
    underscore-prefixed asset folders
  - Fix Android Gradle configuration failing with plugins and custom or
    app-only `buildType` settings
  - Fix Android `--split-per-abi` builds assigning identical `versionCode`s
    when `versionCode` is set only in `AndroidManifest.xml`
- ✨ Archive and unarchive apps from the CLI with `shorebird apps archive` and
  `shorebird apps unarchive`, and pass `--include-archived` to `shorebird apps
  list` to show archived apps
- 🐛 `shorebird release aar` and `shorebird release ios-framework` with
  `--flavor` now build the module with that flavor's app ID so the module
  checks for patches under the right app
- 🐛 `shorebird patch ios` and `shorebird patch macos` no longer flag native
  changes when Xcode lays out GOT slots differently between builds
- 🐛 `shorebird patch android` no longer flags native changes when non-loaded
  ELF sections such as `.comment` differ across NDK builds
- 🐛 Improved linking of large Android patches, so they are smaller to download
  and run faster, for releases made with this version

## 1.6.145 (November 20, 2026)

- 🐛 Improved linking of large iOS patches, so they run faster
- 🐛 Devices keep their client ID when the updater's state file is damaged or
  was written by another updater version
- 🐛 `toByteData` no longer fails on `decodeImageFromPixelsSync` images under
  Impeller
- 🔧 iOS patches of large apps are smaller to download and use less memory at
  launch, for releases made with this version

Flutter 3.50.0 and Dart 3.14.0.

## 1.6.144 (November 18, 2026)

- 🐦 Flutter 3.50.0 / Dart 3.14.0
- 🐛 Improved Apple patch linking by copying `App.sm.link` next to the patch
  snapshots

## 1.6.143 (November 18, 2026)

- 🐦 Flutter 3.47.9 / Dart 3.13.7, with an updated Shorebird engine that fixes
  patches of `--obfuscate` releases: a patch could reuse an obfuscated name the
  release already used, so it could call the wrong method or read the wrong
  field. A patch builds with its release's Flutter, so make a new release with
  this version to get the fix
- ✨ Ramp a patch's rollout on a schedule with `--rollout-steps` on `shorebird
  patch`, `shorebird patches set-track` and `shorebird patches rollout`,
  optionally pausing on weekends with `--pause-weekends` and `--timezone`
- ✨ `shorebird release windows` and `shorebird patch windows` handle Windows
  arm64 builds on Flutter 3.47.9 or later. Run them on an arm64 machine to add
  an arm64 build to a release, and `shorebird preview` on arm64 runs it
- ✨ `shorebird patch windows --add-to-patch=<n>` adds this machine's
  architecture to an existing patch, so one fix for x64 and arm64 shares one
  patch number, track and rollout

## 1.6.142 (November 17, 2026)

- ✨ `shorebird release` warns when the release version has a build number but no
  version name (such as `+4280`), which usually means an empty `--build-name` or
  `versionName`
- 🔧 `shorebird release aar` and `shorebird release ios-framework` treat
  `--release-version` as the module build's own version and build it into the
  module on Flutter 3.47.9 or later, where it may only use letters, digits, `.`,
  `_`, `+` and `-`, up to 128 characters. With an earlier Flutter it must still
  equal the host app's version

Flutter 3.47.9 and Dart 3.13.7 are unchanged from 1.6.141.

## 1.6.141 (November 17, 2026)

- 🐛 Patches that crash while their code loads at launch are now rolled back,
  in addition to patches that crash during startup
- 🐛 Improved linking of obfuscated iOS patches
- 🐛 Creating a release or patch no longer fails with "already exists" after a
  dropped connection
- 🐛 `shorebird patch` reports a damaged zip instead of using it

The fixes outside the CLI also reach anyone building with
`--flutter-version=3.47.9`.

## 1.6.140 (November 13, 2026)

- ✨ `shorebird patch --share-debug-info` shares the patch's debug bundle
  (`build/patch-debug.zip`, written by iOS and macOS patches) with Shorebird,
  and failed patches share it automatically when your organization's setting
  asks
- 🐛 Patches with `--obfuscate` and `--split-debug-info` on iOS and macOS no
  longer risk crashing the app at launch
  ([#4407](https://github.com/shorebirdtech/shorebird/issues/4407)), for
  releases built on Flutter 3.47.9 at revision `6f0092351b` or later. A patch
  runs on its release's engine, so re-release apps built on an earlier
  revision (`shorebird releases info --release-version <version>` shows it)

The fixes outside the CLI also reach anyone building with
`--flutter-version=3.47.9`.

## 1.6.139 (November 12, 2026)

- ✨ Roll a patch out to a share of a track's devices with `--rollout` on
  `shorebird patch`, `shorebird patches set-track` and `shorebird patches
  promote`, and raise it with `shorebird patches rollout`. `shorebird patches
  list` and `shorebird patches info` show partial rollouts
- ✨ `shorebird patch` checks iOS and macOS native code for changes again,
  ignoring build noise such as UUIDs, signature padding and asset rendition IDs,
  and only notes a `Podfile.lock` change when the binaries are identical
- ✨ Android `shorebird patch` warns about changes to native `.so` libraries, and
  ignores rotated Sentry and Crashlytics build IDs
- ✨ When Android dependency versions differ from the release's, `shorebird
  patch` prints a Gradle `strictly()` constraint you can paste to build with the
  release's versions
- ✨ `shorebird release --no-patch-signing`, and patches to releases built
  without signing, stop before building when your enterprise requires patch
  signing
- 🐛 iOS releases archived from Xcode or fastlane after `shorebird release`
  match the CLI's build, so patches apply to them
- 🐛 iOS releases built with `--split-debug-info` or `--obfuscate` no longer
  lose most of their patch linking, and other iOS releases link patches a little
  better
- 🐛 Android apps start with the release's code instead of failing to launch
  when a patch can't be loaded
- 🐛 Patched iOS apps no longer risk crashing during garbage collection after
  resuming async code
- 🐛 A corrupt download or a patch for the wrong base is reported as a corrupt
  patch instead of a disk write error
- 🐛 Shorebird commands work on Windows when your user profile path has spaces
- 🐛 `shorebird flutter versions list` lists only full Flutter releases, newest
  first
- 🐛 Flutter side versions such as `3.47.9-sb.1` pass the CLI's Flutter version
  checks and report their own name in `flutter --version`
- 🐛 The low link percentage warning links to the docs section that explains it,
  and `--min-link-percentage` failures show the percentage to one decimal place
- 🐛 The Android patch warning for releases on Flutter 3.24.1 and older links to
  the docs instead of a dead issue page
- 🔧 iOS apps are about 3 MiB smaller, as Flutter.framework no longer exports
  the updater's internals
- 🔧 Debug builds no longer include the updater, so
  `package:shorebird_code_push` reports it unavailable, as on stock Flutter
- 🔧 When `shorebird patch` stops because its flags differ from the release's,
  `--json` reports `interactive_prompt_required`, and declining the prompt
  prints `Aborting.` and exits 1 instead of 64
- 🔧 `shorebird release` and `shorebird patch` report each run's outcome,
  failure reason and timing for Enterprise build history, without logs, paths or
  dart-define values

The fixes outside the CLI also reach anyone building with
`--flutter-version=3.47.9`.

## 1.6.138 (November 6, 2026)

- ✨ `shorebird patch` stops when its dart-defines or target differ from the
  release's
- ✨ Updates can run once iOS unlocks protected data
- 🐛 Xcode 27 keeps the debug map for Shorebird iOS builds
- 🐛 Android Gradle Plugin can strip `libapp.so` again
- 🐛 macOS apps no longer crash when `shorebird.yaml` can't be read
- 🐛 `--no-codesign` iOS build failures show xcodebuild's output
- 🐛 Xcode rebuilds keep the public key used to sign patches
- 🐛 Installed patches are kept when the updater's state file can't be read
- 🐛 The updater's state files are safe across processes
- 🐛 Update failure messages lead with the root cause, and failed requests keep
  the server's error code and message
- 🐛 Android `shorebird patch` no longer warns that patches may be uninstalled
  on the Flutter 3.24.1 revision that already has the fix
- 🔧 `patch_verification` now defaults to `install_only`

The fixes outside the CLI also reach anyone building with
`--flutter-version=3.47.9`.

## 1.6.137 (November 4, 2026)

- ✨ `shorebird release` and `shorebird patch` accept common `flutter build`
  options without `--`, such as `--no-tree-shake-icons`, `--no-pub`,
  `-P`/`--android-project-arg` and `--enable-experiment`. `--` still works for
  everything, and an unknown option's error shows your command with it moved
  after `--`
- ✨ `-D` works as the short form of `--dart-define`
- 🐛 Obfuscated iOS and iOS framework patches built without
  `--split-debug-info` now save the patch's own symbols to the default
  directory, `build/shorebird/symbols`
- 🐛 `shorebird patch` with no `--release-version` that can't prompt (CI,
  `--json`) always rebuilds with the release's settings, so an obfuscated release no longer gets
  an unobfuscated patch
- 🔧 `--dart-define` values keep their commas, as in `flutter build`.
  `--dart-define=A=1,B=2` used to set `A` and `B`; it now sets `A` to `1,B=2`.
  Repeat the flag to pass several defines
- 🔧 Guessing the release version in `shorebird patch` is deprecated and will be
  removed in a release after January 1, 2027. Pass `--release-version=<version>`
  or `--release-version=latest`. Until then, guessing takes an extra build
- 🔧 CI sign-in hints point at service account keys instead of personal API keys

## 1.6.136 (November 2, 2026)

- ✨ Add `shorebird enterprise` for enterprise owners, admins and billing
  managers: `get`, `members`, `guests`, `orgs list`, `apps list`,
  `audit-log`, `usage` and `service-accounts list`
- 🐛 Stop running `flutter pub get` with the Flutter on your PATH after builds.
  This fixes Xcode's Product > Archive failing after `shorebird release`, and
  concurrent builds on the same Flutter picking up each other's kernel
- 🔧 With a Dart-Code (VS Code) extension older than v3.140, VS Code can pick
  Shorebird's Flutter after a Shorebird build; run `flutter pub get` to switch
  back

## 1.6.135 (November 2, 2026)

- 🐦 Flutter 3.47.9 / Dart 3.13.7 support
  - Exit cleanly with an actionable error when a Windows path exceeds MAX_PATH
  - Fix the StateError when native assets compile under pub workspaces,
    monorepos or symlinked directories
  - Add the extensible ContextMenuButtonKind so packages can add selection
    menu actions without breaking exhaustive switches
- 🔧 Apple patches now fail when they link below 20%. Pass
  `--min-link-percentage=0` to accept any link percentage, as before
- 🔧 `shorebird apps delete` opens the app's settings in the console instead of
  deleting the app
- 🔧 `shorebird auth token` rejects arguments and points key verbs at
  `shorebird tokens`
- 🔧 `shorebird preview` uninstalls the Android app instead of clearing its
  data, so anything the app kept outside its data paths goes too
- ✨ Manage organizations from the CLI: `shorebird orgs list`, `get`, `create`
  and `update`
- ✨ Manage members from the CLI: `shorebird members list`, `add`, `set-role`
  and `remove`
- ✨ Add `shorebird service-accounts`, including `trust`
- ✨ Add `shorebird audit-log` and `shorebird usage`, with `audit-log --since`
  taking how long ago (7d, 24h)
- ✨ `shorebird tokens` and `shorebird account sessions` print the list;
  `tokens`, `account sessions`, `account delete` and `logout --all` open the
  console
- ✨ Print the server's notices after patch and release, as GitHub Actions
  warning annotations when running there
- ✨ Ask for the track when `shorebird patch` has no `--track`
- ✨ Warn when patching a release built on a Flutter revision with a known
  problem
- ✨ Warn when the iOS `--split-debug-info` dSYM has no DWARF
- ✨ Name the canonical command when a run goes through an alias
- ✨ Add the host CPU architecture to the User-Agent
- ✨ Route updater HTTP through the platform stack: NSURLSession on iOS and
  macOS, HttpURLConnection on Android, with BoringSSL signature checks
  everywhere
- ✨ Send every patch event through one queue, removed only once the server
  has it
- 🐛 Use the app.dill Flutter copied for Apple builds, and pick the build's
  own kernel when another build runs
- 🐛 Report blocked asset and native diffs as errors when the CLI can't prompt
- 🐛 Check every platform before patching any
- 🐛 Honor a user-provided `--save-obfuscation-map`
- 🐛 Fail patch early when a signed release gets no key
- 🐛 Find the app bundle when `base.archivesName` renames it
- 🐛 Catch an Apple `--flavor` with no Xcode scheme before building
- 🐛 `shorebird upgrade` sets up the new version before it exits, on Windows too
- 🐛 `shorebird init` detects only buildable flavors with several flavor
  dimensions
- 🐛 Show the macOS re-signing note only for engines without the fix, and point
  macOS release output at the notarization docs
- 🐛 Say that `shorebird preview` can't use iOS simulators, say why the device
  rejected the app, and tell apart apps with the same name
- 🐛 Explain when an Android version name can't match any iOS release
- 🐛 Name the next step for missing apps, releases and failed downloads
- 🐛 Don't suggest `--app-id` in `shorebird patch`'s no-releases hint
- 🐛 Don't warn about link details on Flutter versions without aot_tools
  link_metadata
- 🐛 Report release and patch errors in the CLI's newer error style
- 🐛 Install the CLI's dependencies with `pub get --enforce-lockfile`
- 🐛 Don't report the launch start when iOS configures the updater
- 🐛 Hold the resolved base VM snapshot instead of re-resolving
- 🐛 Build the updater for aarch64-apple-ios-sim on arm64 simulator engines
- 🐛 Report a download cut off mid-body as a network failure, keeping the
  underlying network error
- 🐛 Roll zip to 9.0.5 for GHSA-m665-v7pm-7grj

## 1.6.134 (October 27, 2026)

- ✨ Warn when patching an install_only release whose Flutter skips signature
  checks
- ✨ Detect more CI providers (Codemagic, Xcode Cloud, Appcircle, Semaphore,
  Harness, Drone, Woodpecker)
- ✨ Reuse release artifacts downloaded by earlier patches
- ✨ Build Android patches only for the release's architectures
- ✨ Report boot-time patch validation failures, signature refusals as
  invalid_signature
- ✨ Reserve a trailing cid window on popular rows
- ✨ Count base dispatch table offsets kept on a patch
- 🐛 Clone Flutter with core.longpaths on Windows
- 🐛 Don't say the build succeeded when the post-build pub get fails
- 🐛 Say a GitHub OIDC 5xx is GitHub's error, not a permissions problem
- 🐛 Say a GitHub OIDC refusal is a rejected request token, not missing
  permissions
- 🐛 Activate DD only where the base already did
- 🐛 Skip PcOffsetOf's bound for discarded code in every build
- 🐛 Match test names exactly; 'Prefix*' selects a group
- 🐛 Restore the native snapshot loader; attribute the arm64 AOT status skips
- 🐛 Call DLRT_ExitSafepoint on the clang stack
- 🐛 Read the simulator's registers only while the thread simulates
- 🐛 Keep future-listener frames whose closure Code was discarded
- 🐛 Drop the fork's disassembler_mutex_

Flutter 3.47.8 and Dart 3.13.7 are unchanged from 1.6.133.

## 1.6.133 (October 25, 2026)

- 🐦 Flutter 3.47.8 / Dart 3.13.7 support
- 🐛 Trust Android 14+'s updatable root certificates in dart:io
- 🐛 Roll BoringSSL to block compromised intermediate certificates and fix
  X.509 path validation
- 🐛 Boot the release when a desktop patch fails to load
- 🐛 Pass Windows patch paths as UTF-8
- 🐛 Always regenerate Generated.xcconfig in flutter build ios-framework
- 🐛 Handle broken symlinks and existing files when creating plugin symlinks
- 🐛 Guard against a missing VM service in debugDumpFocusTree and
  debugDumpLayerTree

## 1.6.132 (October 25, 2026)

- ✨ Refuse install_only on Flutter builds that skip its signature check
- ✨ Add Release.platforms keyed by platform, deprecate platformStatuses, and
  move the CLI to it
- ✨ Sign patches with a Shorebird-managed key by default; pass
  --no-patch-signing to release with unsigned patches
- ✨ Derive the auth service and console from the code push server
- 🐛 Refuse a private key passed as the public key, without printing it
- 🐛 Link the console for the API host in OIDC sign-in hints
- 🐛 Don't print 'Cancelled' when flutter versions list succeeds
- 🐛 Show the app's startup logs in shorebird preview on Android
- 🐛 Pass shorebird's exit code through the Windows launcher
- 🐛 Forward all arguments through bin/shorebird.bat
- 🐛 Keep -- when PowerShell runs shorebird.ps1
- 🐛 Return dart's exit code from shorebird.bat under cmd /c
- 🐛 Bump rustls, rustls-webpki and rand for security advisories
- 🐛 Report updater paths relative to its directories in failure events
- 🐛 Verify patch signatures at install time in install_only mode
- 🐛 Skip Android flavor detection in init when the Android SDK or Java is
  missing
- 🐛 Forward --no-codesign to flutter build ios-framework
- 🐛 Regenerate the module's Xcode properties when they name another Flutter

Flutter 3.47.7 and Dart 3.13.5 are unchanged from 1.6.131.

## 1.6.131 (October 23, 2026)

- ✨ `shorebird login` sends your browser to a styled page once the login
  completes.
- ✨ `SHOREBIRD_DOWNLOAD_URL` points Flutter and engine tool downloads at a
  mirror, with separate overrides for the Flutter git URL and bundletool.
- ✨ New Android and iOS releases require Flutter 3.24.0 or later.
- ✨ When the server returns 426, the CLI prints the server's message instead
  of a fixed line.
- 🐛 Options before the platform now parse, so
  `shorebird patch --release-version=1.0.0+1 android` works instead of failing
  with `Invalid argument(s)`. `shorebird patch rollback` points at
  `shorebird patches rollback`, and a version passed where a target belongs is
  reported as a usage error.
- 🐛 `shorebird release ios-framework --target` is honored instead of silently
  building `lib/main.dart`.
- 🐛 `shorebird preview` waits for a paired iOS device to become reachable
  instead of exiting when the screen is locked.
- 🐛 `shorebird init` only offers organizations you can create apps in, and a
  new flavor is created in the existing app's organization.
- 🐛 `shorebird doctor` probes the hosts the CLI actually uses.
- 🐛 A yes/no prompt asks again when the answer is not recognized.
- 🐛 Releasing an iOS framework into `release/` keeps the AAR.
- 🐛 The temp directory `libapp.so` is extracted into from an `.aab` is cleaned
  up.
- 🐛 The `ios-framework` release instructions point at a section that exists.
- 🔧 `patches`, `releases`, `apps` and `releases get-apks` carry example
  invocations in their help.
- 🔧 The per-install `client_id` no longer appears in the patch check log line.
- 🔧 Refreshed the TLS root certificates the updater trusts.
- 🔧 bundletool updated to 1.18.3, with a weekly check for new versions.

Flutter 3.47.7 and Dart 3.13.5 are unchanged from 1.6.130.

## 1.6.130 (October 17, 2026)

- ✨ `shorebird invitations list`, `accept` and `decline` manage the
  invitations sent to you.
- ✨ Bare `shorebird account` shows who you are, your plan and which
  credential is active (login session, `SHOREBIRD_TOKEN` or GitHub Actions
  OIDC). `account whoami` shows the same.
- ✨ `shorebird auth status` shows the active credential and who it acts as.
  `shorebird auth token` prints the current access token.
- ✨ `shorebird account update --name` changes your display name.
  `shorebird account notifications` shows your email setting, and
  `--email on|off` changes it.
- ✨ `shorebird patches promote` is no longer hidden. It sets a patch's track,
  `stable` by default, and accepts the same flags and `--json` as
  `shorebird patches set-track`.
- ✨ `--channel` is accepted as another name for `--track` on `patch`,
  `preview`, `patches set-track` and `patches promote`.
- ✨ `shorebird api` takes the HTTP method before the endpoint
  (`shorebird api GET /apps`), and `--paginate` follows every page of a list
  and prints one merged response.
- ✨ When an Android patch is blocked by Java or Kotlin changes, the output
  now names the classes, methods and fields that each changed method's
  differing instructions reference, so a dependency bump can be read off the
  failure. `shorebird patch --show-dex-diff` prints every changed method and
  instruction in full, including string constants.
- ✨ `shorebird api --jq` supports array and string slices (`.[1:3]`,
  `.[2:]`, `.[:-1]`).
- 🐛 Prompts no longer crash with `No terminal attached to stdout` when stdin
  is a terminal but stdout cannot show a prompt (output redirected to
  `/dev/null`, or a PTY with no window size). The command behaves as
  non-interactive instead, and asks for `--yes` or `--confirm-name` where a
  confirmation is needed.
- 🐛 Declining a prompt no longer prints the generic "re-run with --verbose"
  failure text.
- 🐛 `shorebird doctor` and `shorebird upgrade` on a Shorebird checkout at a
  commit, a tag or a branch with no upstream now say how to get back on
  `stable` (`git -C <shorebird> checkout stable`, then `shorebird upgrade`)
  instead of failing with a git error.
- 🔧 `shorebird api` treats an endpoint that repeats `/api/v1` as the route
  under it, and says so on stderr.
- 🔧 `shorebird account apps` no longer lists apps. It prints
  `shorebird apps list` and exits 64. Use `shorebird apps list` instead.
- 🔧 `shorebird api` explains a 405 response when `-f`/`-F` fields switched
  the default method to POST, and suggests `--method GET`.
- 🔧 Every request the CLI makes sends a
  `User-Agent: shorebird-cli/<version> (<os>; dart <version>)` header.
- 🔧 The hidden `--confirm` flag is removed from `shorebird release` and
  `shorebird patch`. Neither command prompts for confirmation. Passing
  `--confirm` is now a usage error (exit 64). `--no-confirm` is still accepted
  and does nothing, so existing scripts keep working.

## 1.6.129 (October 16, 2026)

- ✨ `shorebird api` sends an authenticated request to the Shorebird API and
  prints the response, with `--jq` to filter it.
- ✨ `shorebird metrics` shows patch installs, downloads, adoption, active
  devices and the other metrics the console shows under Insights.
- ✨ `shorebird releases delete` deletes a release, or one platform of it with
  `--platform`.
- ✨ On GitHub Actions, the CLI can sign in with the job's OIDC token instead
  of a stored `SHOREBIRD_TOKEN`: grant the job `id-token: write`, set
  `SHOREBIRD_PROJECT_ID`, and add a trust rule for the workflow to a service
  account in that project.
- 🐛 Apple builds (`ios`, `ios-framework`, `macos`) no longer delete the
  project's whole `.dart_tool` directory, so `build_runner` caches and native
  asset outputs survive a Shorebird build.
- 🐛 Apple patches no longer leave copies of the app's binaries in the system
  temp directory.
- 🐛 AAR releases and patches skip architectures without `libapp.so`, as
  Android does.
- 🐛 iOS framework, Linux and Windows patches check the release's minimum
  Flutter version before downloading anything, and every platform's message
  names the command that creates a new release.
- 🐛 Commands run in parallel from one login no longer refresh with a stale
  token: a refresh uses the newest credentials on disk.
- 🐛 Piping output into a reader that exits early (`| head -1`) now exits
  with 141 instead of crashing with a stack trace.
- 🐛 Error and progress messages no longer name temporary paths that are
  deleted before the command finishes.
- 🐛 The release chooser shows one hint for the action being taken, and
  `shorebird patches promote --help` describes `--flavor` accurately.
- 🔧 `shorebird channels delete` and `shorebird releases delete` prompt in a
  terminal and take `-y, --yes` to skip the prompt, which is required when
  not running interactively. `--confirm-name` is deprecated for them.
  `shorebird apps delete` still requires the app's display name, typed at
  the prompt or passed with `--confirm-name`.
- 🔧 Declining a confirmation prompt (delete commands, `patches set-track`,
  and `release` or `patch` with `--confirm`) exits 1 instead of 0.
- 🔧 `--json`: every command writes exactly one envelope to stdout, including
  `--help` and commands with no data. Failed API calls include the server's
  `api_code` and `details`, and text output prints the error code.
- 🔧 `shorebird account whoami` no longer prints `Subscription:`; `Plan:`
  shows the plan level. In `--json`, `plan` is derived from `plan_level`.
- 🔧 `shorebird patch --dd-max-bytes` replaces the
  `SHOREBIRD_PATCH_DD_MAX_BYTES` environment variable.
- 🔧 An OAuth error from the auth service when refreshing a login now always
  asks you to run `shorebird login` again.
- 🔧 `shorebird login` gets your email from the Shorebird API rather than
  from the access token.
- 🔧 A login made with a custom `AUTH_SERVICE_URL` is stored in its own file,
  so it no longer replaces your login to the default auth service.
- 🔧 `shorebird account orgs --help` lists every role.

## 1.6.128 (October 11, 2026)

- 🐦 Flutter 3.47.7 / Dart 3.13.5, with an updated Shorebird engine
- 🐛 macOS: patches now install on apps that were re-signed after release
  (Developer ID or Mac App Store). Create a new release with this version to
  pick up the fix; releases built with earlier versions keep the old
  behavior.
- 🐛 `shorebird patch` now honors `--public-key-cmd` when building the patch,
  and runs the command once per patch instead of once per architecture.
- 🐛 An unknown `--flavor` is now an error instead of silently acting on the
  default app.
- 🐛 `shorebird release` clears `build/<platform>/shorebird/` before building
  on every platform, so files from an earlier build are not uploaded with a
  new release.
- 🐛 Flavored macOS patches read the release version from the flavor's build.
- 🐛 iOS framework patches honor `SHOREBIRD_PATCH_DD_MAX_BYTES`.
- 🐛 Releases on iOS, iOS framework, macOS and Linux continue when an
  artifact already exists, as Android and Windows did.
- 🐛 `shorebird release`, `shorebird patch` and `shorebird preview` no longer
  leave copies of the app in the system temp directory.
- 🐛 Expired or revoked credentials are the only auth errors treated as
  "logged out"; a malformed credentials file no longer crashes every
  command, and it is now written owner-only (0600).
- 🐛 `shorebird doctor --fix` shows every remaining issue after a fix, and the
  fixable count is accurate. The INTERNET permission check handles
  `tools:node` attributes.
- 🐛 `shorebird patch aar` without `--release-version` in a non-interactive
  shell fails up front instead of crashing after building.
- 🐛 Ctrl-C works again after `shorebird preview` launches an iOS app.
- 🔧 `--json`: every failing command writes an error envelope, and failed
  preconditions (not logged in, not initialized) report
  `precondition_failed` with a hint. `patches set-track`, `rollback` and
  `rollforward` report `changed`.
- 🔧 `shorebird patches set-track` succeeds when the patch is already on that
  track.
- 🔧 `shorebird preview` takes `--flavor`, like other app commands.
- 🔧 `shorebird channels delete` refuses `stable`, `beta` and `staging` before
  contacting the server.
- 🔧 `shorebird patches promote` is hidden from help; use
  `shorebird patches set-track`.

## 1.6.127 (October 10, 2026)

- 🐛 `shorebird login` no longer crashes with
  `Bad state: read(ScopedRef<Browser>)` on 1.6.126.
- 🐛 `shorebird patch linux` now runs the same checks as other platforms
  (logged in, project initialized, `doctor`, host OS) before building.
- 🐛 `shorebird patch linux` now builds with `--target` and arguments passed
  after `--`, so the patch matches the release it targets.
- 🐛 `shorebird doctor --verbose` no longer crashes when the Gradle version
  lookup fails; it shows Gradle as not detected.
- 🐛 `shorebird patches set-track` and `shorebird patches promote` report an
  invalid patch number as a usage error instead of crashing.

## 1.6.126 (October 9, 2026)

- 🐦 Flutter 3.47.7 / Dart 3.13.5 support
  - iOS: fix accessibility frames for `OverlayPortal`, which were shrunk by
    the device pixel ratio and anchored top-left, so VoiceOver focus and
    XCUITest taps missed the visible controls.
  - iOS: fix VoiceOver focus jumping to the top left of the screen in a
    `ReorderableListView`.
- ✨ `shorebird login` opens your browser, and falls back to a device code
  when no browser can be opened.
- ✨ Unused Flutter installs, engine artifacts and previews are now pruned
  automatically, so they stop piling up across upgrades and
  `--flutter-version` builds. `shorebird cache clean --unused` prunes without
  clearing the rest of the cache.
- 🐛 macOS patches are now diffed against the Dart snapshot regions.
- 🐛 `shorebird preview` streams iOS app logs with `devicectl --console`.

## 1.6.125 (October 8, 2026)

- ⚠️ Google and Microsoft sign-in and `shorebird login:ci` tokens are no
  longer supported (the server stopped accepting them on October 1). Run
  `shorebird login` to sign in again, and use an API key (`sb_api_...`) in
  `SHOREBIRD_TOKEN` for CI.
- 🔒 `shorebird login` now uses standard OAuth with PKCE and `state`, and
  `shorebird logout` revokes the session on the server.
- ✨ `shorebird release` and `shorebird patch` support `--json`.
- ✨ Warn when an iOS app extension's version does not match the app's.
- 🐛 Android: patching an obfuscated release built with Flutter older than
  3.41.2 no longer fails with "Unrecognized flags: load_obfuscation_map".
- 🐛 `shorebird login` now signs you in again when your stored credentials
  have expired, instead of reporting that you are already logged in.
- 🐛 Errors from `init`, `patch`, `preview` and the validators now name the
  next step to take. `shorebird patch --force` points to
  `--allow-native-diffs` and `--allow-asset-diffs`.

## 1.6.124 (October 2, 2026)

- 🐦 Flutter 3.47.6 / Dart 3.13.5 support
  - Windows: fix a hang in production apps.
- ✨ A patch with DEX diffs now names the dependency version changes behind
  them.
- 🐛 The Apple differ now closes its archive streams.

## 1.6.123 (September 21, 2026)

- 🐦 Flutter 3.47.5 / Dart 3.13.4 support
  - iOS: fix an occasional crash when debugging on physical iOS 27 devices.
  - Widget Previewer: fix a crash when re-expanding a preview group.
  - Handle a Dart Development Service startup failure instead of crashing
    with an unhandled FormatException.
  - Roll `package:dds` to 5.4.0.
- ✨ `--flutter-version` now accepts `fvm` and `system`.
- 🐛 iOS `--split-debug-info` now writes a Mach-O dSYM, so symbol servers
  ingest it and Dart frames symbolicate in production. Previously the file
  was an ELF with no debug ID, and uploads reported finding nothing while
  exiting cleanly.

## 1.6.122 (September 16, 2026)

- 🐦 Flutter 3.47.4 / Dart 3.13.3 support
  - iOS: warn when Device Support Symbols are missing instead of failing
    partway through a build.
  - iOS: native assets now require iOS 15, raised from iOS 13.
  - Windows: handle Application Control and security policy execution
    blocks instead of failing.
  - Fix a crash on non-JSON messages in the test stream parsers.
  - Drop a redundant `--enable-experiment=record-use` flag.
- 🐛 A device whose patch fails to load now checks for a replacement patch on
  that same launch. Previously the failure report suppressed the check, so the
  device ran base code and stayed on the bad patch until the next launch.
- 🐛 Patch checks now report the patch the device is running, so Mission
  Control attributes each device to the right patch. Update delivery is
  unchanged, since the server does not read that field when serving a patch.
- 🐛 An install can no longer retire a patch while that patch is still
  booting for the first time.

## 1.6.121 (September 14, 2026)

- 🐦 Flutter 3.47.3 / Dart 3.13.3 support
  - Android: fix license detection for cmdline-tools 23.0 and newer.
  - iOS/macOS: handle a missing Xcode gracefully in `getInfo` and
    `buildMacOS` instead of failing hard.
  - Fix `Actions.handler` not forwarding the intent type to `maybeFind`.
  - Denylist B-series PowerVR GPUs from Vulkan.
  - Windows: fix Dart cross-compilation.
- ✨ New `shorebird apps` commands: list, rename, delete and transfer.
- ✨ New `shorebird channels` commands: create, list and delete.
- ✨ `shorebird account whoami` now shows your plan level.
- 🔧 `--shorebird-trace` now covers aar, ios-framework and desktop builds.
- 🐛 Report when a patch is missing `libapp.so` instead of failing opaquely.
- 🐛 iOS patcher errors now name the next step to take.
- 🐛 Signing-flag mistakes are reported as usage errors that name the flag.
- 🐛 Ignore asset catalog toolchain versions when diffing assets.
- 🐛 Point users at plugins that reference the legacy `flutter.jar`.
- 🐛 Keep a pubspec comment with its key during `shorebird init`.
- 🐛 Build traces now measure download time.

## 1.6.120 (August 28, 2026)

- 🐦 Flutter 3.47.2 / Dart 3.13.2 support
  - iOS/macOS: always update Swift package dependencies, and remove the Xcode
    environment when building Swift tools in the pre-action.
  - Windows: fix hot reload failing on mtime truncation.
  - Fix crashes in the symbolize command on stream errors and during VM
    service connection.
  - Fix a crash migrating flow-style exclude lists in `analysis_options.yaml`.
  - Forward `--build-name` and `--build-number` to the desktop `version.json`.
  - Linux: read heading text through the AtkText interface, fix a GList leak
    in FlTouchManager.
  - Roll libpng to 1.6.58.
- ✨ New `shorebird patches rollback` and `shorebird patches rollforward`
  commands.
- 🐛 Stop reporting layered icons as changed assets.

## 1.6.119 (August 21, 2026)

- 🐦 Flutter 3.47.1 / Dart 3.13.1 support
  - iOS/macOS: fix a Swift Package Manager race condition during parallel
    Xcode builds.
  - Android: fix the tool misreading the ADB device list by parsing
    connection state rather than column position.
  - Windows: fix an `impellerc` crash on Unicode paths when compiling
    shaders.
  - Fix hot reload for workspace member packages under `lib/`.
  - Validate plugin class and package identifiers, preventing injection
    into `GeneratedPluginRegistrant`.

## 1.6.118 (August 18, 2026)

- 🐦 Flutter 3.47.0 / Dart 3.13.0 support
  - 💥 Android: Gradle 8.14, AGP 8.11.1 and Kotlin 2.2.20 are now required,
    not recommended. Builds that previously warned will now fail. Java 17
    remains the minimum, unchanged. Pass
    `-- --android-skip-build-dependency-validation` to bypass temporarily.
- 📉 Better patch link percentages, with the largest gains on obfuscated
  builds and on patches that shift dynamic dispatch.
- 🔧 Updater (rolled into the Flutter 3.47 engine):
  - Mark a patch bad and fall forward to the next one when it fails to load,
    instead of silently running base code and retrying it every launch.
- 🐛 Link failures now name the checks that actually ran (Dart SDK version,
  build features) instead of the stale --dart-define/--obfuscate hint.

## 1.6.117 (August 14, 2026)

- 🐦 Flutter 3.44.9 / Dart 3.12.2 support
  - iOS: fix a crash on patch boot when loading a patched snapshot.
  - iOS: fix a crash in patched apps at call sites that switch between
    base and patch code.
  - Fix a null dereference in patched code aborting the process instead
    of throwing.
  - Reduce patch artifact size and memory use when creating patches for
    large apps.

## 1.6.116 (August 7, 2026)

- 🐦 Flutter 3.44.9 / Dart 3.12.2 support
  - iOS: fix the Flutter CLI hanging when a debugged app crashes. LLDB now
    detaches and prints a stack trace on process stop, so crashing tests
    report instead of hanging.

## 1.6.115 (July 28, 2026)

- 🐦 Flutter 3.44.8 / Dart 3.12.2 support
  - Android: fix a startup crash on vendor-modified devices caused by the
    accessibility bridge failing during initialization.
  - iOS/macOS: fix framework builds failing under Xcode 27 due to a `lipo`
    architecture verification error.

## 1.6.114 (July 20, 2026)

- 🐦 Flutter 3.44.7 / Dart 3.12.2 support
  - Android: fix a file descriptor leak that could crash apps using external
    textures (e.g. video) on some GPUs such as Arm Mali.

## 1.6.113 (July 10, 2026)

- 🐛 Fix `--shorebird-trace` build tracing being silently disabled even on
  Flutter versions that support it, caused by probing plain `flutter build -h`
  output where the flag is hidden.

## 1.6.112 (July 10, 2026)

- 🐦 Flutter 3.44.6 / Dart 3.12.2 support
  - Linux: fix a crash when building asset bundles with native assets enabled
    but without a native app build directory (missing `CMakeCache.txt`).
  - Android: fix a crash when running instrumented tests.

## 1.6.111 (July 7, 2026)

- 🐦 Flutter 3.44.5 / Dart 3.12.2 support
  - Android: fix `libapp.so` sometimes missing from the APK or app bundle when
    building with flavors, or with older app templates combined with certain
    plugins.
  - Impeller: fix text shadows rendering in the wrong position, separate from
    the text.
  - Impeller (Vulkan): fix a crash during app shutdown or rotation on some
    Android devices.
  - Android: silence spurious Built-in Kotlin migration warnings when building
    with AGP below 9.
- 🐛 Updater: report the currently running patch number instead of the last
  booted patch.

## 1.6.110 (June 25, 2026)

- 🐦 Flutter 3.44.4 / Dart 3.12.2 support
  - Linux: fix bounds checking in `FlAccessibleTextField`.

## 1.6.109 (June 22, 2026)

- 🐦 Flutter 3.44.3 / Dart 3.12.2 support
  - Fix a potential buffer overflow in the animated PNG decoder when parsing
    malformed fdAT chunks.
  - Swift Package Manager: fix crashes from concurrent directory/file/symlink
    creation when building iOS or macOS apps.
  - Impeller (OpenGL ES): fix a texture resource leak by ensuring the
    TextureGLES destructor releases all objects it holds, including its sync
    fence.
  - Print a trace when skipping flavor-specific and platform-specific assets.

## 1.6.108 (June 12, 2026)

- 🐦 Flutter 3.44.2 / Dart 3.12.2 support
  - Swift Package Manager: fix remote package dependencies sometimes failing
    to download when building iOS or macOS apps, and silence spurious SwiftPM
    warnings on non-Apple builds.
  - Android: fix system bars unexpectedly staying invisible when switching to
    edge-to-edge mode.
  - The `flutter` tool now exits gracefully instead of crashing when the
    widget-preview DTD connection is lost or fails at startup.

## 1.6.107 (June 5, 2026)

- 🐛 Fix arm64 FFI callback crashers affecting async and isolate-group-bound
  callbacks (follow-up to the 1.6.105 FFI fixes).
- 🐛 Android: read `libapp.so` from the `.aab` instead of the Gradle strip task
  output.
- 🐛 Fix a potential `gen_snapshot` crash.

## 1.6.106 (June 1, 2026)

- 🐦 Flutter 3.44.1 / Dart 3.12.1 support
  - The `flutter` tool now prints a descriptive error instead of crashing when
    the analysis server exits unexpectedly, or when it fails to connect to a
    Chrome instance on Windows.
  - Dart 3.12.1: ignore socket deletion errors on shutdown; preserve
    ThreadLocal values when a VM thread is reclaimed.

## 1.6.105 (May 22, 2026)

- 🐛 Fix FFI crashers on iOS and Android.

## 1.6.104 (May 22, 2026)

- 🐛 Fix FFI-related crashers.

## 1.6.103 (May 20, 2026)

- 🐛 Fix iOS release/patch crashers.
- 🐛 Android: handle missing-arch `libapp.so` gracefully.
- 🔧 Surface `flutter precache` failures.

## 1.6.102 (May 19, 2026)

- 🐛 macOS: fix `shorebird release --platforms macos` failing with "could not find an analyze_snapshot binary whose --sdk_version matches gen_snapshot". DD activation is skipped on macOS for now (patches will compute DD on the fly when applied, matching pre-1.6.99 behavior). iOS / Android / Linux / Windows are unaffected.

## 1.6.101 (May 19, 2026)

- 🐦 Flutter 3.44.0 / Dart 3.12.0 support
  - 💥 Android: AGP now strips `libapp.so` and emits `libapp.so.sym` (for Play Console crash symbolication). If your `android/app/build.gradle(.kts)` contains a legacy `packaging.jniLibs.keepDebugSymbols.add("**/libapp.so")` line, remove it — `shorebird doctor` flags it for you.
- 🔧 Updater (rolled into Flutter 3.44 engine):
  - 📉 mmap `libapp.so` out of the APK instead of buffering in RAM (Android memory win)
  - Enhanced patch-apply diagnostic events

## 1.6.100 (May 16, 2026)

- 🐦 Refreshed Flutter 3.41.9 engine pin with a fix for exception-related crashes
- 💥 BREAKING: `shorebird login:ci` now hard-errors. Use API keys instead.

## 1.6.99 (May 15, 2026)

- 📉 Link percentage improvements (for Flutter 3.41.9)
  - 💥 Contain the blast radius of unlinking caused by small code changes.
- 🔧 Updater (rolled into Flutter 3.41.9 engine):
  - Enhanced logging and diagnostics for patch-apply errors
- ✨ New `shorebird account apps` subcommand
- 🐛 Fix: `isInteractive` falls back to `stdioType` for unsized PTYs
- ⏪ Reverted the 1.6.98 `--flavor` forward for `flutter build aar` / `flutter build ios-framework`

## 1.6.98 (May 7, 2026)

- ✨ New `account` command: `shorebird account whoami` and `shorebird account orgs`
- ✨ New `patches list` and `patches info` commands; `set-track` gains `--json`
- ✨ Hint at unreachable iOS 17+ devices instead of silently falling back to ios-deploy
- 🔧 Updater (rolled into Flutter 3.41.9 engine):
  - Android: mmap `libapp.so` out of the APK instead of buffering in RAM
  - Internal C API split (Dart-stable vs engine surfaces) and per-patch lifecycle state machine refactor
- 🐛 Fix: forward `--flavor` to `flutter build aar` and `flutter build ios-framework`

## 1.6.97 (May 5, 2026)

- ✨ New `releases list` and `releases info` commands
- ✨ Protocol: include `current_patch_number` in `PatchCheckRequest`
- 🔧 Updater (rolled into Flutter 3.41.9 engine):
  - Patch survives server-driven rollback
  - Skip refetch when prior download is already complete on disk
- 🐛 Fix: download arm64 patch binary on Apple Silicon
- 🐛 Fix: ignore non-deterministic UUIDs in `Assets.car` diff
- 🐛 Fix: improve help text and add input validation for agentic use

## 1.6.96 (April 30, 2026)

- 🐦 Support for Flutter 3.41.9
  - Fixes a potential integer overflow when handling some animated PNG files
- ✨ Non-interactive mode hardening (`--no-input` flag, non-TTY detection)
  - Prompts fail fast with per-site hints instead of blocking on stdin
  - Spinners replaced with static `Starting / Done` lines; ANSI escapes suppressed
  - Parse-time errors now emit JSON envelopes under `--json`

## 1.6.95 (April 29, 2026)

- 🩺 Doctor: allow `FLUTTER_TARGET` override (commonly customized for flavor-specific entry points) and downgrade other `FLUTTER_*` build setting overrides from error to warning

## 1.6.94 (April 28, 2026)

- 🐦 Support for Flutter 3.41.8
  - Fixes iOS profile mode failing to connect to the Dart VM
  - Updater: enrich patch install failure messages with diagnostics
  - Updater: smaller binary via `panic=abort` and dropped backtrace features
  - Updater: atomic state writes and surface flush errors in disk_io
  - shorebird_code_push v2.0.6
- ✨ Add `--json` output mode for agentic CLI consumption
- 🩺 Doctor: detect hard-coded `FLUTTER_*` build settings in `Runner.xcodeproj/project.pbxproj` (covers both standard apps and Flutter modules)

## 1.6.93 (April 21, 2026)

- 🐦 Support for Flutter 3.41.7 & Dart 3.11.5
- 🔧 Updater: resumable downloads with streaming to disk
- 🔧 Updater: replace serde_yaml with hand-rolled parser for smaller binary
- 🔧 Updater: graceful handling of concurrent updates and SHOREBIRD_NO_UPDATE
- ✨ Capture build trace + privacy-safe summary on release
- ✨ Hint at --dart-define/--obfuscate mismatch on link failure
- ✨ Reject ExportOptions.plist with manageAppVersionAndBuildNumber
- ✨ Include snapshots in patch debug dump
- 🐛 Fix: only pass --shorebird-trace to build commands that support it
- 🐛 Fix: detect --obfuscate and --split-debug-info after --
- 🐛 Fix: fetch latest refs before resolving --flutter-version

## 1.6.92 (March 26, 2026)

- 🐦 Support for Flutter 3.41.6 & Dart 3.11.4

## 1.6.91 (March 25, 2026)

- 🔐 Support API keys for authentication ([docs](https://docs.shorebird.dev/account/api-keys/))
  - `login:ci` command has been deprecated
  - Create API keys through the [web console](https://console.shorebird.dev)

## 1.6.90 (March 24, 2026)

- 🐦 Support for Flutter 3.41.5 & Dart 3.11.3
- ✨ Add semantic DEX diffing to suppress false native change warnings
- ✨ Suggest cache clean in build failure recommendations
- 🔐 Revoke sessions on CLI logout
- ⚠️ Warn that preview reinstalls the app on mobile
- 🤫 Suppress Gradle welcome message during init
- 🐛 Fix: select correct executable in Windows preview
- 🐛 Fix: show friendly error message when GitHub is down
- 🐛 Fix: list orgs and exit gracefully when init is non-interactive
- 🐛 Fix: resolve JWT issuer from ShorebirdEnv instead of from Auth URL

## 1.6.89 (March 18, 2026)

- 🐛 Fix: roll back Flutter 3.41.4 to address increased link times
- 🍎 Add `.pkg` distribution warning to macOS post-release instructions
- 🧹 Remove Plan model from protocol package

## 1.6.88 (March 13, 2026)

- 📉 Link percentage improvements (for Flutter 3.41.4)
- 🔍 Improved debug dumps for obfuscated patches (for Flutter 3.41.4)
- 🐛 Fix: invalidate bootstrap stamp when Flutter version changes
- 🐛 Fix: clean stale obfuscation map from supplement directory

## 1.6.87 (March 5, 2026)

- 🔐 `shorebird login` now uses the new Shorebird auth service.

## 1.6.86 (March 4, 2026)

- 🐦 Support for Flutter 3.41.4

## 1.6.85 (March 2, 2026)

- 🐦 Support for Flutter 3.41.3

## 1.6.84 (February 27, 2026)

- ✨ Add `--obfuscate` support to the `release` command (starting with Flutter 3.41.2)
- ✨ Add `--confirm` flag to `release` and `patch` commands
- 🔐 Support RSA JWK key stores for Shorebird auth
- 🐛 Fix: use forward slashes in AAB ZIP entries on Windows
- 🍎 Fix: add dSYM artifact proxy patterns for new filenames

## 1.6.83 (February 20, 2026)

- 🐦 Support for Flutter 3.41.2
- ✨ Add AuthProvider to code push protocol

## 1.6.82 (February 13, 2026)

- 🐦 Support for Flutter 3.41.1

## 1.6.81 (February 11, 2026)

- 🐦 Support for Flutter 3.41.0
- ✨ Add `--public-key-cmd` and `--sign-cmd` support for external signing tools
- ✨ Add features param to code push protocol
- 🐛 Fix: support PKCS#1 private key format for patch signing

## 1.6.80 (February 3, 2026)

- 🐦 Support for Flutter 3.38.9

## 1.6.79 (February 3, 2026)

- 🐦‍⬛ Fix regression in Flutter 3.38.7. readCurrentPatch returning null: shorebird#3488
- 🐛 Fix: `--flutter-version=hash` stopped working.
- 🐛 Fix: stop unnecessary rebuild on every CLI invocation.
- 🍎 Improve error displayed for malformed plist files.
- 🍧 Allow adding flavors without resetting base app_id.
- ✨ Improve release selection UX with date display and truncation.
- 📝 Don't reformat AndroidManifest.xml when modifying it.
- ⚠️ Warn if `patch_verification` is in shorebird.yaml but `public-key-path` is not set.

## 1.6.78 (January 26, 2026)

- ⚙️ Fix: using FlutterEngineGroup could cause patches to fail.

## 1.6.77 (January 16, 2026)

- 🐦 Support for Flutter 3.38.7
- ⏱️ Support patch_verification: install_only for faster boot of very large patches.

## 1.6.76 (January 11, 2026)

- 🐦 Support for Flutter 3.38.6

## 1.6.75 (January 6, 2026)

- 🐛 Re-enable Flutter 3.38.5 as default (iOS crasher fixed).
- ✅ Remove y/N confirmation from both `shorebird patch` and `shorebird release`.
- 🍎 Asset changes on iOS now show a Assets.car diff.

## 1.6.74 (December 29, 2025)

- 🔄 Temporarily roll back to 3.38.4 while we investigate a crash on iOS.

## 1.6.73 (December 19, 2025)

- 🐦 Hotfix for 3.38.5 to fix an issue where releases with rolled back patches
  were not always updating properly.
- 🛤️ Added `shorebird patches set-track` command, which lets you put a given
  patch number on any track you'd like.

## 1.6.72 (December 16, 2025)

- 🐦 Support for Flutter 3.38.5

## 1.6.71 (December 5, 2025)

- 🐦 Support for Flutter 3.38.4
- 🩹 Handle unsupported Flutter versions more gracefully, thanks @EclipseAditya!

## 1.6.70 (November 26, 2025)

- 🩹 Fix Shorebird builds with Dart hooks and Dart 3.10.0 and 3.10.1.

## 1.6.69 (November 24, 2025)

- 🐦 Support for Flutter 3.38.3

## 1.6.68 (November 24, 2025)

- 🐦 Support for Flutter 3.38.2
- 📈 Better analytics for improved customer support

## 1.6.67 (November 17, 2025)

- 🐦 Support for Flutter 3.38.1

## 1.6.66 (October 27, 2025)

- 🐦 Support for Flutter 3.35.7
- 🩹 Fix broken troubleshooting links
- 🧹 Various dependency upgrades

## 1.6.65 (October 14, 2025)

- 🐦 Support for Flutter 3.35.6
- 🍧 Enable flavor support for single platforms by warning instead of erroring
  when no flavor is provided to an app that supports flavors.
- 🔎 Handle missing shorebird.yaml file gracefully when promoting a patch
  (thanks @Peetee06!)

## 1.6.64 (October 9, 2025)

- 🐞 fix: only validate patches on boot. This improves startup time and
  performance for apps that use patch signing.

## 1.6.63 (September 30, 2025)

- 🪟 fix: use correct executable on windows when multiple executables are generated (thanks @kingdomseed!)

## 1.6.62 (September 29, 2025)

- 🐦 Support for Flutter 3.35.5

## 1.6.61 (September 23, 2025)

- 🐞 Fix bug where Flutter 3.35.4 would incorrectly use Dart 3.9.0

## 1.6.60 (September 17, 2025)

- 🐛 Fix platform flavor support check

## 1.6.59 (September 17, 2025)

- 🐦 Support for Flutter 3.35.4
- 🍧 Better handling for platforms that don't support flavors
- 🧹 Various dependency upgrades

## 1.6.58 (September 5, 2025)

- 🐦 Support for Flutter 3.35.3

## 1.6.57 (August 26, 2025)

- 🐦 Support for Flutter 3.35.2

## 1.6.56 (August 6, 2025)

- 🐛 Fixes a bug where `shorebird preview` fails due to unavailable iOS devices

## 1.6.55 (July 25, 2025)

- 🐦 Support for Flutter 3.32.8

## 1.6.54 (July 25, 2025)

- Performance improvements for very large (50k+ function) applications
  - Multi-second reduction in patch load time (startup speed)
  - Multi-minute reduction in patch compile time.
  - Small reduction in patch memory use and disk space requirements.

Apps need to make a new release with Flutter 3.32.7 or later to benefit from
these improvements.

## 1.6.53 (July 24, 2025)

- ⚡️ fail fast if existing release already exists
  - only applies when specifying `--build-name` (and optionally `--build-number`)

## 1.6.52 (July 17, 2025)

- 🐦 Support for Flutter 3.32.7
- 📈 Increase minimum link percentage threshold to 90%

## 1.6.51 (July 15, 2025)

- 🪟 Fixes a Windows bug where large build identifiers (the `4` in `1.2.3+4`)
  would be misreported due to overflow. You are only affected if you publish
  Windows desktop apps and use build identifiers greater than 65,525 (2^16 - 1).

## 1.6.50 (July 10, 2025)

- 🐦 Support for Flutter 3.32.6
- 📦 Update bundletool from 1.17.1 to 1.18.1
- 🧹 Remove legacy, deprecated `shorebird run` command

## 1.6.49 (June 26, 2025)

- 🐦 Support for Flutter 3.32.5
- 🧹 Various dependency upgrades

## 1.6.48 (June 19, 2025)

- 🪟 Forward `--target` and additional args to build step on Windows

## 1.6.47 (June 17, 2025)

- 🐦 Add app_id to patch path on desktop targets

## 1.6.46 (June 17, 2025)

- ✨ Add new `shorebird create` command

## 1.6.45 (June 16, 2025)

- 🐦 Support for Flutter 3.32.4
- 🧹 Various dependency upgrades

## 1.6.44 (June 12, 2025)

- 🐦 Support for Flutter 3.32.3
- 🧹 Various dependency upgrades

## 1.6.43 (June 5, 2025)

- 🐦 Support for Flutter 3.32.2
- 🩹 Fix crashes present in 3.32.1

## 1.6.42 (June 4, 2025)

- 📈 iOS linking improvements
- 🩹 Fix crashes on non-arm64 platforms

## 1.6.41 (May 30, 2025)

- 🐦 Support for Flutter 3.32.1
- 🍎 Upload podfile lock hashes for iOS and macOS

## 1.6.40 (May 29, 2025)

- 📈 iOS linking improvements (especially when using `--split-debug-info`)
- 🛤️ Support for custom update tracks

## 1.6.39 (May 27, 2025)

- 🐦 Support for Flutter 3.32.0

## 1.6.38 (May 16, 2025)

- ✅ No intended changes. Last expected release before Flutter 3.32.0.

## 1.6.37 (May 13, 2025)

- 👀 `shorebird preview` deprecate `--staging` in favor of `--track=staging`
- 🧹 Various dependency upgrades

## 1.6.36 (April 23, 2025)

- 💯 show release download progress in `shorebird preview`
- 🪵 diagnostic improvements for low linking edge cases on iOS
- 🧹 Various dependency upgrades

## 1.6.35 (April 23, 2025)

- 🪵 improve debug logs in cases where patches have low link percentages
- 🧹 Various dependency upgrades

## 1.6.34 (April 16, 2025)

- 📚 Fix several broken docs links

## 1.6.33 (April 15, 2025)

- 🐦 Support for Flutter 3.29.3
- 🍧 Fix `shorebird init` flavor case sensitivity
- 🧹 Various dependency upgrades

## 1.6.32 (March 27, 2025)

- 🪧 Add `shorebird release` build failure recommendations
- 🐧 Fix `shorebird release linux` not forwarding all build args
- 🐛 Fix diff generation due to whitespace in paths on windows

## 1.6.31 (March 26, 2025)

- 🚀 iOS patch performance improvements (sorted field table)
- 🧹 Remove outdated note from `shorebird release` output

## 1.6.30 (March 24, 2025)

- 🐛 Fix using older Flutter versions that do not include `flutter config`
- 🪟 Fix build failures caused by whitespace in paths on windows
- 🧹 Various dependency upgrades

## 1.6.29 (March 18, 2025)

- 🪵 improve `gradlew` logs during `shorebird init`
- 🧼 sanitize executable paths on windows
- 📦 fix `bundletool` execution on windows

## 1.6.28 (March 17, 2025)

- ⚙️ add `shorebird flutter config` command
- 🪟 `shorebird release windows` should support `--flutter-version=<hash>`
- 🧹 Various dependency upgrades

## 1.6.27 (March 15, 2025)

- 🩹 Fix error in `shorebird release windows` when no `--flutter-version` is specified.

## 1.6.26 (March 14, 2025)

- 🐦 Support for Flutter 3.29.2
- ✨ `shorebird release` supports `--flutter-version=latest`
- ⚠️ Show warning when running `shorebird patch` without an explicit `--release-version`
- 🧹 Various dependency upgrades

## 1.6.25 (March 12, 2025)

- ☕️ Use `jdk-dir` override from `flutter config` if specified
- 🔐 Add patch signing support for hybrid apps (`aar` and `ios-framework`)

## 1.6.24 (March 12, 2025)

- 🛠️ Stream `flutter build` logs during `shorebird release` and `shorebird patch`
- ⚠️ Improve `flutter build` errors during `shorebird release` and `shorebird patch`
- 🧹 Various dependency upgrades

## 1.6.23 (March 10, 2025)

- 🍎 Fix async ffi crashes (seen in package:cupertino_http)

## 1.6.22 (March 7, 2025)

- 🐦 Support for Flutter 3.29.1
- 🧹 Various dependency upgrades

## 1.6.21 (March 7, 2025)

- 🎯 Fix iOS patching errors due to Dart SDK hash mismatches

## 1.6.20 (February 27, 2025)

- 🐚 Fix `powershell` execution on Windows due to whitespace in file paths
- 🧹 Various dependency upgrades

## 1.6.19 (February 19, 2025)

- 📝 Fix `shorebird release` descriptions for `--build-name` and `--build-number`

## 1.6.18 (February 18, 2025)

- ↩️ Fix rollbacks when automatic updates are disabled

## 1.6.17 (February 14, 2025)

- 🐦 Support for Flutter 3.29.0

## 1.6.16 (February 12, 2025)

- 🩹 Updates package:shorebird_code_push integration to apply rollbacks when
  checking for patches.

## 1.6.15 (February 12, 2025)

- 🎯 Fix iOS compilation crash due to incorrect object pool detection
- ℹ Improve error messages for certain recognized issues
- 📦 Improve handling of archiving failures

## 1.6.14 (February 7, 2025)

- 🪵 Improved logging for patch downloads and applications.

## 1.6.13 (February 7, 2025)

- 🩹 Fixes an issue with iOS patching on Flutter 3.27.4 (missing
  analyze_snapshot_arm64)
- 🖥️ Desktop platforms are now out of beta!

## 1.6.12 (February 6, 2025)

- 🐦 Support for Flutter 3.27.4

## 1.6.11 (February 5, 2025)

- 🛡️ Add `--min-link-percentage` to patch command
- 📦 Export patch debug information when running in Codemagic CI/CD

## 1.6.10 (February 4, 2025)

- 🪟 Fix a bug where `pkg:shorebird_code_push` was not working for Windows
  apps
- 🧩 Improve handling of missing platforms in `shorebird patch`
- 🤖 Improve handling of malformed CI tokens

## 1.6.9 (February 3, 2025)

- 🩹 Write patch debug info when running `shorebird patch ios-framework`

## 1.6.8 (January 31, 2025)

- 🐧 Linux support is now in beta!
- 🍎 macOS preview supports staged patches
- 🪟 Windows preview supports staged patches

## 1.6.7 (January 27, 2025)

- 🍎 Shorebird macOS apps can now run on Intel Macs!
- 🏃 macOS patches now run at full speed (there is no longer a performance
  impact for patched code).

## 1.6.6 (January 23, 2025)

- 🪟 Remove native change detection from Windows because builds are not stable
  between machines.

## 1.6.5 (January 22, 2025)

- 🐦 Support for Flutter 3.27.3
- 🍡 Add flavor support to macOS
- 🕵 Improvements to `shorebird preview`
- 🗓️ Add support for `shorebird patch [platform] --release-version=latest` to
  patch the most recently updated release.

## 1.6.4 (January 16, 2025)

- 🔐 Add support for signed patches on Windows
- ✨ `shorebird patch` releases list should filter by specified platform
- 👀 Fix various `shorebird preview` errors on macOS (`ditto`)
- 🧑‍🔧 Improve error message when running `shorebird release macos` on an unsupported Flutter project

## 1.6.3 (January 14, 2025)

- 🐦 Support for Flutter 3.27.2
- 🩹 Fix `shorebird release` entitlement validation when `plist` contains comments

## 1.6.2 (January 14, 2025)

- 🔎 Detect native changes in Windows patches
- 👀 Fix `shorebird preview` on Android systems with no hardware keys

## 1.6.1 (January 13, 2025)

- 🤖 Fix link rendering in CI environments

## 1.6.0 (January 9, 2025)

- 🪟 Windows beta support!

## 1.5.5 (January 6, 2025)

- 🔐 Add custom keystore support to `shorebird preview`
- 🧑‍⚕️ `shorebird doctor` verifies lock files are tracked in source control
- 🧹 Remove flutter version check from `shorebird doctor`

## 1.5.4 (December 20, 2024)

- ✨ Add `--no-confirm` flag to `shorebird release` and `shorebird patch`
- 🩹 Fix bug which caused incompatibility with package:shorebird_code_push v1.x
- 🪵 Improve logging for failed `shorebird release ios` commands.

## 1.5.3 (December 17, 2024)

- 🐦 Support for Flutter 3.27.1
- 📂 Fix too many open files issue (downgraded pkg:archive)

## 1.5.2 (December 17, 2024)

- 🩹 Fix iOS patching bug where gen_snapshot was not found

## 1.5.1 (December 16, 2024)

- 🍎 macOS Desktop beta

## 1.5.0 (December 13, 2024)

- 🐦 Support for Flutter 3.27.0

## 1.4.16 (December 9, 2024)

- 🍎 iOS linker improvements (additional class table improvements)
- 🖥️ Additional preparation for MacOS support

## 1.4.15 (December 6, 2024)

- 🐛 Fix bug (edge case) where `shorebird release ios` can upload stale supplement artifacts

## 1.4.14 (December 5, 2024)

- 🍎 iOS linker improvements (improved class table sort)
- 🖥️ Prepare for MacOS support
- 🍄 Various dependency upgrades

## 1.4.13 (November 20, 2024)

- 🍎 Provide more build status updates for iOS release and patch
- 👀 Improve error messages for iOS preview

## 1.4.12 (November 14, 2024)

- 🍎 Remove logic to provide custom ExportOptions.plist to iOS builds. This was
  in place to prevent Xcode from changing build numbers post-build, which
  confuses Shorebird. This no longer seems to be an issue, and the
  ExportOptions.plist behavior was causing issues with apps using extensions
  (see https://github.com/shorebirdtech/shorebird/issues/1956). If you see
  a different version of your app in App Store Connect than in your Shorebird
  release, this is likely caused by this change, and you should let us know.

## 1.4.11 (November 14, 2024)

- 🐦 Support for Flutter 3.24.5

## 1.4.10 (November 8, 2024)

- 🛠️ Fix Updater issuer where older patches would be used if state failed to deserialize (https://github.com/shorebirdtech/shorebird/issues/2612)

## 1.4.9 (November 4, 2024)

- 📦 Release new Flutter 3.24.4 revision to support `package:shorebird_code_push` rewrite (v2.0.0-dev.1)
- 🦀 Improved logs in the Shorebird Updater
- 🧑‍🔧 Fix gradle version detection in `shorebird doctor`

## 1.4.8 (October 29, 2024)

- 📦 Add `shorebird releases get-apk` command
- 🛠️ Fix error handling when building ipa fails using Xcode 16
- 🐌 Add warning when windows artifact download is slower than expected

## 1.4.7 (October 28, 2024)

- 🐦 Support for Flutter 3.24.4
- 🪵 Include gradle tasks when releasing android

## 1.4.6 (October 24, 2024)

- 🍧 Fix issue with `shorebird release ios` where flavored apps would sometimes
  upload the incorrect binary.

## 1.4.5 (October 23, 2024)

- 🧑‍🔧 Fix bug when patching with `--split-debug-info` on iOS
  - `shorebird release` and `shorebird patch` now have first party support for `--split-debug-info`
- 🪵 Do not output error message when `-h` flag is passed

## 1.4.4 (October 22, 2024)

- 📈 Add download progress to patch commands

## 1.4.3 (October 21, 2024)

- 🧑‍⚕️ Fix `shorebird doctor -v` download speed test on Windows
- 🍎 Enforce minimum Flutter version for `shorebird release ios-framework`

## 1.4.2 (October 18, 2024)

- 📦 Include artifact download speed test in `shorebird doctor -v`

## 1.4.1 (October 15, 2024)

- 🪵 Improve progress logs for artifact uploads
- 🛜 Add various URL reachability checks to `shorebird doctor`
- 👨‍🔧 Fix bug which caused unnecessary artifact downloads on windows

## 1.4.0 (October 9, 2024)

- 🏢 Support for organizations! (Sharing groups of apps with groups of people.)

## 1.3.5 (September 30, 2024)

- 🪵 Improve AOT Tools logging and exception reporting
- 🏢 Preparation for organizations support

## 1.3.4 (September 24, 2024)

- 🪵 Improve logging for link failures
- 🛜 Add api.shorebird.dev validator to `shorebird doctor`
- 🍄 Upgrade bundletool to 1.17.1

## 1.3.3 (September 12, 2024)

- 🐦 Support for Flutter 3.24.3

## 1.3.2 (September 4, 2024)

- 🐦 Support for Flutter 3.24.2

## 1.3.1 (September 4, 2024)

- 🔧 Fix an issue where certain packages could interact poorly with the
  Shorebird updater, causing patches to be unexpectedly uninstalled. See
  https://docs.shorebird.dev/getting-started/flutter-version/#flutter-version-notes
  for more information.
- 🔗 Remove link percentage from `shorebird patch ios` summary logs.
- #️⃣ Fix issue where `shorebird release ios` would not accept git commit hashes
  for the `--flutter-version` argument.

## 1.3.0 (August 28, 2024)

- ❗️**BREAKING** Remove deprecated `shorebird build` commands
- 📉 Reduce FFI memory usage
- ✨ Show progress when updating cached artifacts
- 🗒️ Include `shorebird.yaml` in diagnostic metadata

## 1.2.2 (August 21, 2024)

- 🐦 Support for Flutter 3.24.1
- 📈 Improve iOS patch performance (exclude selector offsets from op hash)

## 1.2.1 (August 19, 2024)

- 📈 Improve iOS patch performance (exclude static field loads from op hash)

## 1.2.0 (August 8, 2024)

- 🐦 Support for Flutter 3.24.0

## 1.1.27 (August 6, 2024)

- 📈 Improve iOS patch performance (fix gdt detection for orri)

## 1.1.26 (August 1, 2024)

- 📈 Improve iOS patch performance (exclude snapshot padding)

## 1.1.25 (July 29, 2024)

- 📈 Improve iOS patch performance (tolerate duplicate code objects)

## 1.1.24 (July 26, 2024)

- 📈 Improve iOS patch performance

## 1.1.23 (July 26, 2024)

- 👾 Fix issue where a space in the path to a Flutter project would cause iOS
  patching to fail.
- 🛗 Fix issue that would cause `shorebird_code_push` to incorrectly report that
  a new patch was available for download.
- #️⃣ Update release command's `flutter-version` argument to accept Flutter
  revisions (git commit hashes) in addition to version numbers.

## 1.1.22 (July 23, 2024)

- 📈 Improve iOS patch performance

## 1.1.21 (July 23, 2024)

- 🛞 Update API contract with server to support patch rollbacks.

## 1.1.20 (July 18, 2024)

- 🐦 Support for Flutter 3.22.3

## 1.1.19 (July 15, 2024)

- 📦 Fix a bug where artifacts (aot_tools.dill, bundletool.jar) could sometimes get corrupted by an interrupted download.
- 🚨 Better usage exception handling
- ✨ Display human readable Flutter versions (e.g. 3.22.2) in addition to Flutter version hashes in more places.
- 🪵 Better error logging on Windows
- 📊 Improve linker diagnostics

## 1.1.18 (July 11, 2024)

- 🩹 Fix `shorebird release android` when using older Flutter versions
- 🔎 Include flutter revision in release and patch metadata

## 1.1.17 (July 10, 2024)

- 📈 Improve iOS patch performance
- 🍄 Add `shorebird patches promote` command

## 1.1.16 (July 9, 2024)

- 🍎 Fix an issue where iOS patches would sometimes exhibit incorrect behavior (e.g scrolling, animations, lerping issues)
- 🔗 Consolidate docs.shorebird.dev links in CLI

## 1.1.15 (July 3, 2024)

- ✨ Add `--display-name` to `shorebird init`

## 1.1.14 (July 3, 2024)

- 📈 Improve iOS patch performance (GDT sort)
- 🤖 Add JetBrains Toolbox Android Studio detection for Linux
- 🩹 Always respect `--build-name` and `--build-number` args

## 1.1.13 (June 26, 2024)

- 🍧 Fix an issue where iOS app extensions were incorrectly recognized as flavors.
- 🪵 Improve error messaging when a release is not previewable.
- 🏢 Ensure patch builds use the same version number as the release to prevent
  spurious "native changes" warnings.

## 1.1.12 (June 19, 2024)

- 🩹 fix iOS patches rendering issues (black screen)
- 🔎 fix iOS native assets detection
- 👀 fix `shorebird preview` using stale artifacts
- 🗑️ fix `shorebird cache clear` bug
- 🍧 add flavor validation
- 🤖 add gradlew version to `shorebird doctor`
- 🪵 improve logging

## 1.1.11 (June 11, 2024)

🫴 Fixes a bug in iOS where try/catch blocks could be ignored after patching.
🏎️ Improves iOS patch performance by 10-15%.
🚫 Disable Flutter 3.22.1 and earlier for iOS.

We found and fixed a bug in the Dart runtime, whereby sometimes "catch" blocks
would be ignored after applying a Shorebird patch. This bug has been present in
all versions of Shorebird Flutter for iOS prior to 3.22.2. This bug did not
affect Android.

After careful evaluation we decided this try/catch issue was severe enough that
we would be remiss to allow continued use of older versions of Flutter for iOS
releases. We have therefore decided to only support Flutter 3.22.2 and later
for iOS releases at this time.

## 1.1.10 (June 6, 2024)

- 🔒 Support for signed patches (beta)
- 🐦 Support for Flutter 3.22.2
- ✍️ Write linker debug info when linking fails
- 📈 Improve iOS patch performance

Patch signing allows customers to configure Shorebird apps to require
cryptographically signed patches. This is another level of security
for businesses which require such. More information:
https://shorebird.dev/blog/patch-signing-beta/
https://docs.shorebird.dev/guides/patch-signing/

## 1.1.9 (June 3, 2024)

- 🧑‍⚕️ Adds logs directory path and more info about Java version to `shorebird doctor` output
- 🍧 Support Android flavors that start with multiple uppercase letters
- 🩺 Improves `shorebird doctor` messaging when system Flutter version is different than Shorebird Flutter version
- 🪵 Improves quality of log output
- ⏫ Tells you when new versions of Shorebird are available
- 🎯 Better handling of `--dart-define` and `--dart-define-from-file` (both work before and after -- now)
- 🥒 Better locating app.dill when patching iOS releases
- 🔗 Improve iOS patch speed

## 1.1.8 (May 28, 2024)

- 🐦 Support for Flutter 3.22.1

## 1.1.7 (May 28, 2024)

- Updates patch command to prompt for release version.
- Adds the ability to sign patches. Read more at https://docs.shorebird.dev/guides/patch-signing

## 1.1.6 (May 15, 2024)

- 🩹 Reverts a windows powershell fix for exporting `FLUTTER_STORAGE_BASE_URL`

## 1.1.5 (May 15, 2024)

- 🐦 Upgrade to Flutter 3.22.0 and Dart 3.4.0
- 💾 Pre-cache Flutter assets when switching revisions
- 🪵 Improvements to exception logs

## 1.1.4 (May 14, 2024)

- 🩹 Fixes `Could not find an option named "dump-debug-info"` for older versions of Flutter.

## 1.1.3 (May 13, 2024)

- 🩹 Fix `shorebird patch` not always installing required Flutter version.

## 1.1.2 (May 10, 2024)

- 🩹 Fix `shorebird release` not forwarding args after `--` to `Flutter`.

## 1.1.1 (May 10, 2024)

- 🩹 Fix `shorebird release` to support `--artifact` and `--export-method`.

## 1.1.0 (May 9, 2024)

- ♊ `shorebird release` and `shorebird patch` now accept `--platforms` to
  specify which platforms to release or patch. This allows you to release or
  patch multiple platforms in a single command.
  For example, `shorebird release --platforms android,ios` will release to both Android and iOS platforms.
- 🏜️ `shorebird release` now supports `--dry-run` like `shorebird patch`.
- 🪲 `shorebird` commands now save a file with debug info which can be manually
  / optionally sent to our team for help debugging any issue you encounter.

Multiple platform support required an extensive re-write of the release and
patch commands. If you encounter any issues, please let us know!

## 1.0.5 (May 6, 2024)

- 🔗 Improve iOS patch speed when adding/removing classes

## 1.0.4 (April 25, 2024)

- 🩹 Revert "Improve consistency of Shorebird artifact downloads" from 1.0.3 ([#1958](https://github.com/shorebirdtech/shorebird/pull/1958))
  - This introduced a bug which prevented customers from releasing/patching using older Flutter revisions.

## 1.0.3 (April 25, 2024)

- 🐦 Support for Flutter 3.19.6
- 🖨️ Improve logging for patch commands to include Flutter version being used to build
- 💾 Improve consistency of Shorebird artifact downloads
- ✅ Add validation that shorebird.yaml is present in pubspec.yaml assets section
- 🌌 Improved handling of multi-dimensional Android flavors
- 🔗 `--debug-linker` flag added to `patch ios` command to help debug low link percentages

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v1.0.3

## 1.0.2 (April 18, 2024)

- 🍢 Fix a kebab-casing issue with Android Flavors
- 📝 Include Flutter version in patch command logs

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v1.0.2

## 1.0.1 (April 17, 2024)

- 🚀 Improve link percentage by ~10-15% for all iOS patches
- 🩹 Fix potentially incorrect behavior in optimized try/catch on iOS patches
- 🥞 Fix potential crashes when using dwarf stack traces on iOS patches
- 🖇️ Fix potential errors on iOS patches due to link table alignment bug in the snapshot
- 💥 Fix issue where patching a release with multiple platforms built with different flutter versions would crash.
- 🪵 Improve logs to only include stack traces when using `--verbose`
- 🔍 Fix issue where `shorebird init` would not find a `pubspec.yaml` due to malformed values
- ❅ Fix flaky failures when encoding archives (observed in `shorebird preview` on Windows)
- 📝 Include patch instructions after all `release` commands
- 🔗 Link to the Shorebird Console when a release already exists
- 🚉 Support `--target-platforms` on android release and patch commands
- 🍧 Fix `shorebird release android` with camelCase flavor names

This is a required upgrade due to the issue present in all previous `shorebird`
versions where it was possible to create invalid (crashing) patches if the same
release number was used for multiple platforms but built with different Flutter
versions.

Please upgrade using `shorebird upgrade`.

ℹ️ [Shorebird Status](https://docs.shorebird.dev/status) tracks any known issues.

## 1.0.0 (April 8, 2024)

🎉🎉🎉🎉🎉🎉 It's here! 🎉🎉🎉🎉🎉🎉

We’re excited to announce Shorebird 1.0, including stable support for iOS!

🚀 iOS is production-ready!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v1.0.0

## 1.0.0-rc.1 (April 4, 2024)

- ⭐ Fix sync\* to be much faster on iOS.
- 🚫 Removed deprecated (error-prone) --force flag from `shorebird release` and `shorebird patch`.

This release contains all fixes we intended for 1.0. Unless any critical bugs
come in in the next few days, we will release 1.0 next Monday!

Removed support for creating new iOS releases with Flutter versions older than 3.19.5 in `shorebird release ios`
since those versions contain the "beta" and "alpha" iOS engines. Patching
is still possible for any existing iOS releases.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v1.0.0-rc.1

## 0.28.1 (April 3, 2024)

- 🐦 Support for Flutter 3.19.5
- 💥 Fix iOS crash when booting from patch due to a bug in our canonical pc implementation
- 🛣️ Fix hang when creating release with Fastlane
- 💬 Suggest re-running command with --verbose on failure
- 🍦 Detect flavors when running `shorebird preview` for better prompting (@erickzanardo's first contribution! 🎉)

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.28.1

## 0.28.0 (March 28, 2024)

🚀 Apps with a patch applied on iOS run much faster than previously.
💾 `shorebird release` saves XCode Version and OS to console.shorebird.dev
to help diagnose any later issues during patching.

Shorebird's Flutter 3.19.4 contains a re-write of our Dart build pipeline on iOS
which eliminates any slowdowns caused by patching Dart code in most cases. We
built a new mechanism to make patched code build much more similarly to
unpatched code, thus allowing more code sharing between the "patch" and
"release" builds resulting in much faster execution at runtime.

Most patches on iOS should now run at speeds indistinguishable from releases.
If the toolchain detects a case where the patch will run slower, it will
provide a warning. If you see any of these warnings, please let us know!

Note: `shorebird patch ios` now takes a little longer as it has to do
more work when building a patch.

This is probably our last iOS beta before we declare Shorebird Code Push 1.0.
We still have one more slowdown for unpatched builds we need to fix, but we
expect that to only take a couple days and be ready for a 1.0 next week.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.28.0

## 0.27.3 (March 26, 2024)

🪟 Updates the Azure app used for Microsoft login.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.27.3

## 0.27.2 (March 22, 2024)

🐦 Support for Flutter 3.19.4

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.27.2

## 0.27.1 (March 22, 2024)

🪟 Automatically detects a CI environment when running on an Azure pipeline.
👀 Fixes a bug in `shorebird preview` where the command could fail if Flutter
had not downloaded the necessary dependencies.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.27.1

## 0.27.0 (March 21, 2024)

🛑 Removes support for the `--force` flag for release and patch commands (see below)
🚢 Adds --export-options-plist option to `patch ios` command.
🤖 Fixes an issue where some Android builds were not able to find release
artifacts due to a change in the artifact output location (see
https://github.com/shorebirdtech/shorebird/issues/1798).

If you have previously used the `--force` flag for release or patch commands, now
is a good time to revisit whether this is necessary. `--force` is _not_ required
to run Shorebird on CI. If your patches include **known good** native code and/or
asset changes, you can use `--allow-native-diffs` and/or `--allow-asset-diffs`
as an argument to the patch command to bypass warnings. We caution against these,
however, as native code or asset changes can cause crashes or other issues in
your app.

If you have any questions about this change, please feel free to reach out!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.27.0

## 0.26.7 (March 18, 2024)

🐦 Support for Flutter 3.19.3
🩹 Fixes an issue where the wrong version of Flutter was being used for some patches

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.7

## 0.26.6 (March 14, 2024)

📝 Update iOS hybrid app workflow to use signed xcframeworks to comply with
Apple's privacy requirements. Note: this changes the workflow for iOS hybrid
apps that use Shorebird. If you have an iOS hybrid app, please see the updated
documentation at https://docs.shorebird.dev/guides/hybrid-app/ios.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.6

## 0.26.5 (March 13, 2024)

🩹 Fix issue where releases created with `--flutter-version` flag were reporting
incorrect Flutter version, causing `shorebird patch` to later fail. If you've
created a release using `--flutter-version`, you may not be able to patch.
To resolve this, create a new release after upgrading to this version.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.5

## 0.26.4 (March 11, 2024)

🪵 Clearer error messages for cases where shorebird is not properly set up in a project.
🍎 Fix incorrect native code change warning for iOS patches created in different
directory or machine than release.
🩹 Fix issue where patch commands would unnecessarily recompile the app when a
release version is specified.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.4

## 0.26.3 (March 5, 2024)

🧑‍🔬 Record more diagnostic information to help solve problems with patches.
🪵 Improved messaging for expiring CI tokens.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.3

## 0.26.2 (February 29, 2024)

⬇️ Lower required Dart version to 3.0

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.2

## 0.26.1 (February 28, 2024)

🆕 Updated to Flutter 3.19.2.
🪟 Fixed `shorebird patch` failing on some Windows installs (missing .dll).
☁️ Added Microsoft login to `shorebird login`, `shorebird login:ci`, and
console.shorebird.dev.

Microsoft login will show Shorebird as an "unverified" app for a few more
days until our Microsoft Partner Program application completes.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.1

## 0.26.0 (February 15, 2024)

🆕 Updated to Flutter 3.19.0.
🗑 Deprecated `flutter versions use` in favor of `shorebird release --flutter-version`.
💥 Fixed a crash on iOS involving package:dio.

The iOS crasher was caused by a subtle bug in the upstream Dart dill compiler,
triggered by code in `package:dio`, which only executed when parsing json blobs
larger than 50kb. The full fix required changes to upstream Dart which is why
we waited until Flutter 3.19.0 to release this fix.

We're now returning our focus to finishing 1.0. We believe this release to be
stable and safe to use on iOS and Android. Please let us know if you encounter
any issues!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.26.0

## 0.25.2 (February 7, 2024)

💥 Fixes a crash on iOS releases without a patch.
🚑 Now publishing .dSYM files for iOS builds to help with crash reporting, see
https://docs.shorebird.dev/guides/crash-reporting for usage instructions.
🪵 Fixed logs from Shorebird updater not appearing on iOS.

We have received multiple reports of iOS builds crashing at 0xfffffffffffffffe.
https://github.com/shorebirdtech/shorebird/issues/1700
We expect this is a bug in our new iOS engine relating to `async`/`await`, but
have not yet been able to reproduce this ourselves. We would _love_ to work
with you to debug this issue if you are seeing it.

If you see any issues, please let us know!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.25.2

## 0.25.1 (February 5, 2024)

- 🩹 Fixes an issue where our Flutter fork was reporting the incorrect version.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.25.1

## 0.25.0 (February 1, 2024)

🎉🎉🎉 **iOS IS NOW BETA!** 🎉🎉🎉

📰 See our blog post at https://shorebird.dev/blogs/ios-beta/.

This release includes:

- 🐦 Support for Flutter 3.16.9.
- 🦿 iOS hybrid app patches are now much faster (at parity with non-hybrid iOS patches).
- 🩹 Fixes issues where `shorebird patch ios` might not work if an export options plist is required.
- 🗑️ Dropped support for Flutter 3.16.4-3.16.7 on iOS due to crashes discovered in those versions.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.25.0

## 0.24.1 (January 31, 2024)

- iOS release builds now run at full speed. iOS patches remain slower than releases.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.24.1

## 0.24.0 (January 30, 2024)

This is our last planned release before iOS beta. We believe iOS is stable
enough for general use. We plan to release beta later this week once we hear
back from early adopters. iOS releases and patches are still slower than
Android, but they will continue to get faster in the coming weeks.

Please test and let us know if you encounter any issues!

- iOS patches now run ~2x faster.
- Fixed several crashers in the new iOS engine.
- `shorebird -v` now shows all output from underlying commands, not just errors.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.24.0

## 0.23.1 (January 25, 2024)

- 🩹 Fixes iOS patch for Flutter version 3.16.5

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.23.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.23.0 (January 24, 2024)

This release includes a new iOS "linker" which allows running much more code on
the CPU when patching on iOS. Some benchmarks improved 10-50x. We still have
work to do before we declare 1.0, but we're very close now.

This release contains fundamental changes as to how Dart executes and may
still have instabilities we failed to catch in our testing.

We recommend Shorebird users test apps and patches before distributing to users.
`shorebird preview` can be used to test patches before releasing to users:
https://docs.shorebird.dev/guides/staging-patches

If you encounter problems, you can release with an older (known stable) iOS
engine by running: `shorebird flutter versions use 3.16.4`

- 🚀 Enabled new linker on iOS, improving Dart execution after patching.

Known issues:

- Obfuscated iOS builds fail to patch:
  https://github.com/shorebirdtech/shorebird/issues/1619
- Unpatched iOS builds are sometimes _slower_ than patched builds:
  https://github.com/shorebirdtech/shorebird/issues/1661

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.23.0

## 0.22.1 (January 23, 2024)

- 🔍 Adds checks for `flavor` and `target` flags after the `--` separator.
- 🩹 Fixes iOS patch crash when patching with older Flutter versions.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.22.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.22.0 (January 18, 2024)

This release focused on stabilizing the new iOS engine released in 0.20.0.
We've squashed all known crashers. If you're seeing issues, please let us know!

- ⬆️ Updated to Flutter 3.16.7
- 💥 Fixed several crashers found in the new iOS engine.
- ⚖️ Reduced memory usage on iOS by over 30mb.
- 📉 Reduced iOS patch sizes by 10x -- now scale by amount changed rather than the size of the app.
- 🩹 Fixed `shorebird ios-alpha patch` to work with older Flutter versions.
- 🏃 Made `shorebird preview` faster on Android.
- 🔍 Fixed sometimes failing to find `adb` on Windows.
- 🧈 Fixed progress indicator hangs in `patch` command.
- 🍎 Fixed errors in CupertinoSwitch (caused by bad merge with Flutter).

If you encounter problems with the new iOS engine, you can use the older one by
running: `shorebird flutter versions use 3.16.4`

Known issues:

- Obfuscated iOS builds fail to patch:
  https://github.com/shorebirdtech/shorebird/issues/1619

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.22.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.21.1 (January 3, 2024)

- 🩹 Fixes an issue where releasing iOS apps would fail when zipping an archive (https://github.com/shorebirdtech/shorebird/pull/1612)

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.21.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.21.0 (January 2, 2024)

- ⬆️ Updated to Flutter 3.16.5
- 🩹 Fixed iOS patch support for x64 Macs.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.21.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.20.0 (December 20, 2023)

- New Dart VM "mixed-mode" is now enabled by default on iOS.
  - iOS patches now use the release's Dart code (on the CPU) for faster execution when possible.
  - No performance or user visible changes expected. Performance improvements will be coming in future releases.
  - This is a major change to how Dart code is executed on iOS. If you see anything surprising, please let us know!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.20.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.19.1 (December 20, 2023)

- ⬆️ Updated to Flutter 3.16.4
- 🩹 Improved `JDK` lookup and handle empty `JAVA_HOME`
- 👀 `shorebird preview` fixed to only use available platforms
- 🪟 Android Studio path fixes on Windows

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.19.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.19.0 (December 12, 2023)

- ⬆️ Updated to Flutter 3.16.3
- 🧑‍💻 Added support for `--local-engine-host`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.19.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.18.5 (December 11, 2023)

- 🍎 Additional changes for iOS mixed-mode (turned off by default)

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.18.5

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.18.4 (December 8, 2023)

- 🩹 Fixed `shorebird preview` bug when running with flavors (https://github.com/shorebirdtech/shorebird/issues/1542)
- 📲 A bunch of internal cleanup to prepare for iOS!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.18.4

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.18.3 (November 27, 2023)

- 🩹 Fixed `adb` not found when running `shorebird preview`
- 👀 `shorebird preview` defaults to current app
- 🩺 `shorebird doctor` improved `storage` reachability

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.18.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.18.2 (November 21, 2023)

- 🩺 `shorebird doctor`
  - Supports no system Flutter installation
  - Validates that `storage.googleapis.com` is reachable
- ✅ `shorebird --version` checks for updates
- 🚀 `shorebird release` lists the Flutter version

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.18.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.18.1 (November 14, 2023)

- 🚀 `shorebird release` outputs release version

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.18.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.18.0 (November 14, 2023)

- ❌ Remove `shorebird apps create` command
  - Use `shorebird init --force` instead
- 🪹 `shorebird` commands work within child directories
- 🪵 Only show current `adb` logs in `shorebird preview`
- 🍎 Tail logs in `shorebird preview` for iOS 17+
- 📦 `shorebird init` does not prompt when in CI or using `--force`
- 🛠️ `shorebird init` runs validators last
- 🚨 Improve various error messages

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.18.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.17.4 (November 10, 2023)

- 💿 Includes our new custom Dart Virtual Machine "mixed-mode" (not yet enabled)
  - We rewrote how Dart code is executed on iOS in this release. We haven't yet enabled the new faster "mixed-mode" execution so there should be no observable change, but the faster VM is now included and in partial use. Because this was such a large (multi-month!) change, there could be unanticipated changes on iOS devices. If you see anything surprising, please let us know!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.17.4

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.17.3 (November 8, 2023)

- 🗂️ Use multipart file uploads for release and patch artifacts
- 🩹 Only run `flutter pub get` if separate `flutter` installation exists

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.17.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.17.2 (November 3, 2023)

- 🧑‍⚕️ `shorebird doctor` now ignores non-main AndroidManifest.xml files.
- 📦 Added `export-method` option to `shorebird release ios-alpha` command.
- 🔎 Fixed a bug with `shorebird preview` platform selection.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.17.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.17.1 (October 26, 2023)

- ⬆️ Updated to Flutter 3.13.9
- 📝 Turn up verbosity of `-v` flag
- 👀 Print error message when trying to preview iOS on non MacOS host

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.17.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.17.0 (October 20, 2023)

- ⬆️ Updated to Flutter 3.13.8
- 🔨 Removed `shorebird collaborators` in favor of console.shorebird.dev

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.17.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.16.3 (October 17, 2023)

- 🧩 Added `release-version` option to `shorebird patch [android|ios-alpha]` to allow specifying a release version.
- 🩹 Better support for custom Android SDK/java locations.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.16.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.16.2 (October 13, 2023)

- 🍎 Support shorebird preview for iOS 17 devices
- 🧾 Additional pricing tiers for Team plan
- 🎮 https://console.shorebird.dev/account supports managing your subscription
- 🍨 shorebird init now lists flavors it detects

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.16.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.16.1 (October 5, 2023)

- 💥 fix rare crasher seen by large apps
- 🪟 "shorebird preview" fix on windows

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.16.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.16.0 (October 5, 2023)

- 🧯 Support staging and previewing patches before sending to production
  - `shorebird patch android --staging`
  - `shorebird preview --staging`
- 🧹 `shorebird preview` clears app data before installing
- ❗️ `shorebird account downgrade` moved to https://console.shorebird.dev/account

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.16.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.15.2 (October 2, 2023)

- 🐦 Flutter 3.13.6 support!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.15.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.15.1 (September 29, 2023)

- 🔗 Adds link to troubleshooting page when native changes are detected
- 🍎 Fixes issues with the `--no-codesign` flag for `shorebird release ios-alpha`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.15.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.15.0 (September 25, 2023)

**🚨 BREAKING CHANGE - Upgrade Required 🚨**

- 🍄 use upgraded backend to provide more additional metrics for console
- 🧹 internal refactoring of artifact management

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.15.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.11 (September 22, 2023)

- 🐦 Flutter 3.13.5 support!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.11

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.10 (September 20, 2023)

- 🔨 Support XCode projects with names other than "Runner"
- 🍎 Fixed iOS patches sometimes failing to install with download error.
- 🐦 Flutter 3.13.4 support!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.10

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.9 (September 19, 2023)

We've just released Shorebird v0.14.9 🎉

- 🍎 `shorebird release ios-alpha` supports `--no-codesign`
- 🍧 automatically add new flavors if detected by `shorebird init`
- 👀 only list preview-able releases when running `shorebird preview`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.9

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.8 (September 8, 2023)

We've just released Shorebird v0.14.8 🎉

- 🐦 Flutter 3.13.3 support!
- ✨ Automatically switch Flutter revisions on `shorebird patch`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.8

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.7 (September 8, 2023)

We've just released Shorebird v0.14.7 🎉

- 👀 Support `--device-id` for `shorebird preview`
- 🧩 Add patch number to `shorebird patch` output
- 🚨 Add error reporting to updater

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.7

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.6 (August 31, 2023)

We've just released Shorebird v0.14.6 🎉

- 🐦 Flutter 3.13.2 support!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.6

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.5 (August 30, 2023)

We've just released Shorebird v0.14.5 🎉

- 🩹 Hotfix for iOS crashes

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.5

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.4 (August 25, 2023)

We've just released Shorebird v0.14.4 🎉

- 🐦 Flutter 3.13.1 support!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.4

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.3 (August 24, 2023)

We've just released Shorebird v0.14.3 🎉

This is a hotfix for android build failures which was only partially addressed in 0.14.2

- 🐦 updates our Flutter revision to include an Android build fix

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.2 (August 23, 2023)

We've just released Shorebird v0.14.2 🎉

This is a small update to 0.14.0 that includes minor improvements:

- 🐦 updates our Flutter revision to include an Android build fix

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.1 (August 23, 2023)

We've just released Shorebird v0.14.1 🎉

This is a small update to 0.14.0 that includes minor improvements:

- 🔎 better logging for patch commands

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.14.0 (August 23, 2023)

We've just released Shorebird v0.14.0 🎉

- 🐦 Flutter 3.13.0 support!

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.14.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.13.2 (August 21, 2023)

We've just released Shorebird v0.13.2 🎉

- 👩‍⚕️ fix for `shorebird doctor` flutter version check
- 🐦 skipped flutter upgrade checks when completing builds

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.13.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.13.1 (August 18, 2023)

We've just released Shorebird v0.13.1 🎉

- 🩹 hotfix `shorebird.yaml` (de)serialization issue when using `auto_update`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.13.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.13.0 (August 17, 2023)

We've just released Shorebird v0.13.0 🎉

- 🍎 iOS crash fixes
- 🧩 `shorebird patch` no longer requires specifying a release version
- 🐦 `shorebird flutter versions use` supports passing a commit hash
- 🤖 no prompts when run in continuous integration
- 🩹 `.dart_tool/package_config.json` is reset after builds to resolve VSCode issues
- 🍎 improved iOS asset diffing (`.car` file fixes)
- 🧹 remove deprecated commands
  - `shorebird account upgrade`
  - `shorebird apps list`
  - `shorebird apps delete`
  - `shorebird releases add`
  - `shorebird releases list`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.13.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.12.3 (August 11, 2023)

We've just released Shorebird v0.12.3 🎉

- 🩹 fix script terminating errors on older versions of powershell
- 📝 `shorebird doctor --verbose` includes Android Toolchain information

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.12.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.12.2 (August 10, 2023)

We've just released Shorebird v0.12.2 🎉

- 🗒️ See available Flutter versions using `shorebird flutter versions list`
- 🕹️ Switch Flutter versions using `shorebird flutter versions use <version>`
- 🍎 iOS shows warning when patch includes changes to assets and native code
- 📝 `shorebird --version` includes Flutter version
- 🪟 Windows installer exits on error

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.12.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.12.1 (August 5, 2023)

We've just released Shorebird v0.12.1 🎉

- 🩹 fix for `shorebird release android --artifact apk` where `--split-per-abi` was incorrectly always enabled.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.12.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.12.0 (August 4, 2023)

We've just released Shorebird v0.12.0 🎉

- 📜 `shorebird patch` supports patching releases that used older Flutter versions
- ✅ `shorebird.yaml` exposes `auto_update` which can be used to disable automatic update checks
- 🗂️ `shorebird patch ios-alpha` warns users of asset changes
- 📦 `shorebird release android` supports `--split-per-abi` flag

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.12.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.11.2 (August 1, 2023)

We've just released Shorebird v0.11.2 🎉

- 🧩 Add-to-app support for iOS
  - `shorebird release ios-framework-alpha`
  - `shorebird patch ios-framework-alpha`
  - 📚 See our [new guides](https://docs.shorebird.dev/add-to-app)
- 🍧 Flavor support for iOS
  - `shorebird release ios-alpha --flavor <flavor>`
  - `shorebird patch ios-alpha --flavor <flavor>`
  - 📚 See our [new guides](https://docs.shorebird.dev/flavors)
- 🦀 Improve rust logging to reduce noise

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.11.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.11.1 (July 28, 2023)

We've just released Shorebird v0.11.1 🎉

- 🔄 Add retry logic to networking layer
- 🩹 Improve iOS flavors error until we add support for flavors
- 🧹 Deprecated `apps list`, `apps delete`, `releases list`, and `accounts upgrade` commands
  - This functionality has been moved to console.shorebird.dev

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.11.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.11.0 (July 26, 2023)

We've just released Shorebird v0.11.0 🎉

- 🍎 iOS is now in alpha (!!!)
  - New `shorebird release ios-alpha` and `shorebird patch ios-alpha` commands
  - `shorebird preview` support for iOS
- 🧑‍⚕️ `shorebird init` automatically runs `shorebird doctor` checks and fixes
- 🧹 Remove deprecated `shorebird account create` and `shorebird account usage` commands
  - This functionality has been moved to console.shorebird.dev

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.11.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.10.0 (July 20, 2023)

We've just released Shorebird v0.10.0 🎉

- ✨ `shorebird patch` warns users of incomplete releases
- 📈 New console.shorebird.dev accounts page to view plan and usage info
- 🧹 Remove deprecated `shorebird run` command

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.10.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.9.2 (July 14, 2023)

We've just released Shorebird v0.9.2 🎉

- 🐦 Upgrading to Flutter 3.10.6
- 👀 New `shorebird preview` command
- 🎮 New release of [package:shorebird_code_push](https://pub.dev/packages/shorebird_code_push)
- 🧩 `shorebird patch` allows user to proceed if java/kotlin changes are detected

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.9.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.9.1 (July 10, 2023)

We've just released Shorebird v0.9.1 🎉

- 💵 `shorebird account usage` price fix
- 🪟 `shorebird patch android` windows fix

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.9.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.9.0 (July 7, 2023)

We've just released Shorebird v0.9.0 🎉

- ✨ `shorebird account usage` includes month-to-date cost and tier
- 🔥 `shorebird run --dart-define` support
- 🚰 `shorebird run` forwards `stdin` to Flutter process
- 🖥️ console.shorebird.dev supports app deletion and releases list

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.9.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.8.0 (June 30, 2023)

We've just released Shorebird v0.8.0 🎉

- 🚀 introduce new hobby tier (FREE)
- 🪟 windows installer fixes/improvements
- ⬇️ rename `shorebird subscription cancel` to `shorebird account downgrade`
- 🐛 fix flavor detection issues when running `shorebird init`

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.8.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.7.0 (June 28, 2023)

We've just released Shorebird v0.7.0 🎉

- 🍄 rename `shorebird account subscribe` to `shorebird account upgrade`
- 🐛 don't prompt about asset changes when `--force` is used
- 🤝 `shorebird collaborators list` shows roles

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.7.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.6.0 (June 23, 2023)

We've just released Shorebird v0.6.0 🎉

- 🎮 Released [`package:shorebird_code_push`](https://pub.dev/packages/shorebird_code_push) to control code push from Dart
- 📈 `shorebird account usage` reports per-app update counts since the last billing cycle.
- 📦 `shorebird release android --artifacts apk` generates an `apk` instead of `aab`.
- 📝 `shorebird releases list` and `shorebird apps list` displays sorted by most recent.
- 🩹 Resolved Firebase Cloud Messaging background messages sometimes hanging on Android.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.6.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.5.1 (June 21, 2023)

We've just released Shorebird CLI v0.5.1 🎉

- ✅ release v0 of our [`setup-shorebird` GitHub action](https://github.com/shorebirdtech/setup-shorebird)
- 🔑 New `shorebird login:ci` command to get a `SHOREBIRD_TOKEN` for CI
- 🍎 Additional iOS preparation

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.5.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.5.0 (June 16, 2023)

We've just released Shorebird CLI v0.5.0 🎉

- 🐦 Upgrading to Flutter 3.10.5
- 📈 New Usage Command to show how many patches are installed (`shorebird account usage`)
  - In preparation for usage-based pricing
- 🍎 Additional iOS preparation
- 🧑‍⚕️ `shorebird doctor` supports being run outside of a shorebird project directory

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.5.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.4.5 (June 14, 2023)

We've just released Shorebird CLI v0.4.5 🎉

- Upgrading to Flutter 3.10.4
- Fixed iOS release version detection

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.4.5

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.4.4 (June 12, 2023)

We've just released Shorebird CLI v0.4.4 🎉

- 🩹 Temporarily reverting to Flutter 3.10.3

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.4.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.4.3 (June 10, 2023)

We've just released Shorebird CLI v0.4.3 🎉

✨ The most notable changes are:

- 🩹 Hotfix for issue where `shorebird android release` did not work with build flavors.

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.4.3

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.4.2 (June 9, 2023)

We've just released Shorebird CLI v0.4.2 🎉

✨ The most notable changes are:

- 🐦 Support for Flutter 3.10.4
- 🍎 Additional iOS preparation
- 📈 Codecov is enabled

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.4.2

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.4.1 (June 7, 2023)

We've just released Shorebird CLI v0.4.1 🎉

✨ The most notable changes are:

- 🐦 Support for Flutter 3.10.3
- 🍎 Additional iOS preparation
- 🧹 Refactors to improve consistency of CLI output

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.4.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.4.0 (June 2, 2023)

We've just released Shorebird CLI v0.4.0 🎉

✨ The most notable changes are:

- 🧩 Support for Android Archive Add-To-App workflows
  - `shorebird release aar` and `shorebird patch aar`
- 🐛 Fix uploads for large apps
- 🚨 Breaking Change: `shorebird patch` was renamed to `shorebird patch android` as continued preparation to support iOS

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.4.0

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.3.1 (May 30, 2023)

We've just released Shorebird CLI v0.3.1 🎉

✨ The most notable changes are:

- 📦 Allow resubmitting a release after a partial failure
- 📝 Additional verbose logging `shorebird --verbose`
- ⚠️ Improved error output if artifact uploads fail

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.3.1

As always, you can upgrade using `shorebird upgrade`

Please let us know if we can help!

## 0.3.0 (May 25, 2023)

We've just released Shorebird CLI v0.3.0 🎉

✨ The most notable changes are:

- 🐦 Support for Flutter 3.10.2 and Dart 3.0.2
- 🚨 Breaking Change: `shorebird release` was removed in favor of `shorebird release android` as part of the preparation to support iOS
- ⚠️ `shorebird patch` alerts users of non-patchable changes
- 🩹 Fixed a bug which caused crashes on Android API <28

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.3.0

As always, you can upgrade using shorebird upgrade

Please let us know if we can help!

## 0.2.2 (May 22, 2023)

We've just released Shorebird CLI v0.2.2 🎉

✨ The most notable changes are:

- 🐦 Support for Flutter 3.10.1 and Dart 3.0.1

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.2.2

As always, you can upgrade using shorebird upgrade

Please let us know if we can help!

## 0.2.1 (May 17, 2023)

We've just released Shorebird CLI v0.2.1 🎉

✨ The most notable changes are:

🤝 Added support for managing collaborators (see shorebird collaborators --help)
🍧 Fixed flavors case sensitivity
🧑‍🔧 Fixed rare crash when shorebird was misconfigured

📚 Release notes can be found at https://github.com/shorebirdtech/shorebird/releases/tag/v0.2.1

As always, you can upgrade using shorebird upgrade

Please let us know if we can help!

## 0.2.0 (May 12, 2023)

We've just released v0.2.0 of shorebird 🎉 :shorebird:

✨ Highlights:

- 🐦 Support for Flutter 3.10.0 and Dart 3.0.0
- 🤖 Fixed Android Studio paths on Linux
- 📦 `shorebird release` no longer accepts `--release-version`
  - release versions are derived from build artifacts
- ✅ `shorebird release --force` will skip confirmation prompts (thanks @rkishan516)!

Note: Moving to Dart 3 is breaking. Dart 3 is not able to build apps that run
in Dart 2.x (e.g. apps you released last week) and vice versa. Once you upgrade
to Shorebird 0.2.0, you will not be able to push patches to releases made with
Shorebird 0.1.0 or earlier. You will need to make a new release with Shorebird
0.2.0 to be able to push patches from Shorebird 0.2.0.

We can add support for multiple Flutter versions in the future:
https://github.com/shorebirdtech/shorebird/issues/472
Let us know if that's important to you.

📚 Changelog
https://github.com/shorebirdtech/shorebird/releases/tag/v0.2.0

## 0.1.0 (May 6, 2023)

We've just released v0.1.0 of shorebird 🎉 :shorebird:

✨ Highlights include:

- 🍧 Support for Flavors
- 🗑️ Support for deleting releases and their artifacts (shorebird releases delete)
- 📝 Support for listing releases (shorebird releases list)
- 🧑‍⚕️ Shorebird Doctor can now also apply fixes for some issues (shorebird doctor --fix)

📚 Changelog
https://github.com/shorebirdtech/shorebird/releases/tag/v0.1.0

## 0.0.10

We've just released Shorebird CLI v0.0.10.

We discovered a bug in 0.0.9 that caused releases made from 0.0.9 with
a version name including build number (e.g. `1.0.0+1`) to fail to update.

`shorebird release` would include the build number in the version name,
but the updater client would not include the build number in its request
to the server.

The fix was to make the updater client always also include the build number
which will make "1.0.0+1" and "1.0.0+2" correctly different versions.

What else is new:

- `shorebird run` now supports `-d` to specify a device ID.
- Fixed `shorebird run` on linux x64 when `web` was enabled for the project.
- Fixed Windows install script to work even when IE was not installed.
- Fixed Windows install to add the correct path to the PATH variable.

As always, you can upgrade with `shorebird upgrade`.

Please let us know if we can help!

Eric

## 0.0.9 - Open Beta

Welcome to 0.0.9, big changes ahead!

If you're already using Shorebird, you can upgrade to the latest version
with `shorebird upgrade`.

It no longer requires an invite to use Shorebird. You can create and account
and subscribe to the Open Beta directly from the command line. Instructions
are available at our new docs site: https://docs.shorebird.dev/

What's new:

- New site: https://shorebird.dev/ and docs site: https://docs.shorebird.dev/
- Windows support! https://docs.shorebird.dev now has instructions on how
  to install Shorebird on Windows.
- Updates no longer block launch. When available, updates are still applied
  during app launch, but now on a background thread. This means that your
  development flow to test your patches will involve launching your app
  letting it update in the background, and then re-launching to see the patch
  applied. This change was made to improve the experience for users
  (there is no longer a synchronous network request during app startup) and
  make apps resilient to unreliable networks during launch.

As always, please let us know if you see any issues.

## Announcement for 0.0.8

We've just released Shorebird CLI v0.0.8 🎉

What's new:

- Updated to Flutter 3.7.12.
- Updated Shorebird to use a specific revision of Flutter (rather than
  "latest stable in our fork", making it possible to check out a specific
  version of Shorebird from git and expect it to be able to build binaries
  even months in the future).
- Added (partial) support for Android build numbers.
- Added `shorebird account create` and `shorebird account subscribe` to
  automate our onboarding process for new trusted testers.
- Improved the way we proxy Flutter artifacts (via download.shorebird.dev) to
  greatly improve our speed of releasing new versions of Shorebird.

Let us know if you see any issues!

## Announcement for 0.0.7

We've just released Shorebird CLI v0.0.7 🎉

What's new:

- Fixed our backend to not error for large app releases.
- `shorebird build` is now split into two subcommands:
  - `shorebird build apk` (new)
  - `shorebird build appbundle` (previously `shorebird build`)

Changelog: https://github.com/shorebirdtech/shorebird/releases/tag/v0.0.7

## Announcement for 0.0.6

We're happy to announce Shorebird 0.0.6!

Shorebird should be ready for production apps < 10k users.

You should be able to get test latest via `shorebird upgrade`

What's new:

- Fixed updates to apply when app installed with apk splits (as the Play
  Store does by default). This was our last known production blocking issue.
- `shorebird subscription cancel` now is able to cancel your monthly
  Shorebird subscription. Your Shorebird account will keep working until
  the end of your billing period. After expiration, your apps will continue
  to function normally, just will no longer pull updates from Shorebird.
- `shorebird cache clean` (Thanks @TypicalEgg!) will now clear Shorebird
  caches.
- Install script now pulls down artifacts as part of install.
- Continued improvements to our account handling in preparation for supporting
  self-sign-up.

Known issues:

- Shorebird is still using Flutter 3.7.10. We will update to 3.7.11 right
  after this release:
  https://github.com/shorebirdtech/shorebird/issues/305
- Shorebird does not yet support Android versionCode, only versionName.
  https://github.com/shorebirdtech/shorebird/issues/291

Please try shorebird in production and let us know how we can help!

Eric

## Announcement for 0.0.5

We're happy to announce Shorebird 0.0.5!

TL;DR: Shorebird should be ready for use in production for apps < 10k users.

You should be able to get the latest via `shorebird upgrade`.

What's new:

- Updates should now apply consistently (previously sometimes failed).
  https://github.com/shorebirdtech/shorebird/issues/235. This was our
  last-known production-blocking issue.
- `shorebird doctor` and other commands now are a bit more robust in
  their checks.
- We did a ton of backend work (which shouldn't be visible), mostly
  in terms of testing to make sure we're ready for production. We also
  integrated our backend with Stripe (to make subscription management
  possible).

Known issues:

- Shorebird is still using Flutter 3.7.10. We will update to 3.7.11
  in the next couple days. We've done the previous Flutter updates
  manually, but we're working on automating updates so that Shorebird
  can track Flutter versions as soon as minutes after they are released.
  https://github.com/shorebirdtech/shorebird/issues/236

You can see what we're tracking for 0.0.6 here:
https://github.com/orgs/shorebirdtech/projects/6/views/1

We've also wired up Stripe integration on the backend and will have some
subscription management (including ability to cancel) in our next release.

We expect you all will have requests as you try Shorebird in production
please don't hesitate to let us know! We're standing by to fix/add what
you need to help you be successful.

Please try shorebird in production and let us know how we can help!

Eric

## Announcement for 0.0.4

I'm happy to announce shorebird 0.0.4!

This one's a big one. Unfortunately it's also breaking.

You will both need to re-install shorebird and re-login to shorebird:

```bash
rm -rf ~/.shorebird
curl --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/shorebirdtech/install/main/install.sh -sSf | sh
```

Then you'll want to `shorebird login` and follow the prompts to authenticate
with a Google account.

We believe we've updated our database to mark all trusted testers as paid
accounts after the auth migration, but if you see any issues, please let us
know, and we'll be happy to fix your account right away.

What's new:

- `shorebird` supports Android 32-bit and 64-bit devices!
- `shorebird` works on Linux and Mac-Intel hosts!
- `shorebird login` uses Google OAuth instead of API keys.
- `shorebird doctor` does some basic validation.
- `shorebird account` shows your login status.
- Updated to Flutter 3.7.10.
- We also automated our builds of the Shorebird engine.
  While that won't affect your usage, it did make this release
  possible and will allow us to keep up to date with Flutter more easily as
  well as removing a source of human error in our processes.

As part of adding support for Android arm32 devices as well as Linux and
Mac-Intel hosts, we've changed how `shorebird` uses Flutter. Previously it used
the Flutter SDK already installed on your machine. Now it brings its own copy
of `flutter`. This is due to the fact that our previous method of replacing the
Flutter engine binaries on Android went in through a (hacky) development-only
path, which only supported only a single architecture at a time (hence us
previously limiting `shorebird` only 64-bit Android devices).

Now we use a fork of Flutter. The only change in our fork is the engine version
it tries to fetch. When `shorebird` runs our forked `flutter`, we also tell it
to fetch its engine artifacts from our server (download.shorebird.dev) instead
of Google's (download.flutter.io). download.shorebird.dev knows how to replace
a few Android artifacts with Shorebird enabled ones and proxy all other requests
to Google's servers. This is how we now support all platforms Flutter does
since it's using the same host binaries as an unmodified Flutter SDK.

https://github.com/shorebirdtech/shorebird/blob/main/FORKING_FLUTTER.md has more
information on how we forked Flutter if you're curious.

Known issues:

- We have had reports of patches sometimes failing to apply. We expect to have
  a fix for this early next week.
  https://github.com/shorebirdtech/shorebird/issues/235
- Shorebird itself should work on Windows, but we haven't updated our installer
  script to support it yet. https://github.com/shorebirdtech/install/issues/10

Please try out the new platforms and new auth flow and let us know what you
think.
