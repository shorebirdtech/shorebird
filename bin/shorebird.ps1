# cspell:words ARCHITEW LASTEXITCODE
# This is the windows equivalent of the `third_party/flutter/bin/internal/shared.sh` script:
# installs the CLI publish_cli.yaml built for this commit to `bin/cache/shorebird.exe`, or
# compiles `shorebird_cli/bin/shorebird_cli.dart` to `bin/cache/shorebird.snapshot`

$ErrorActionPreference = "Stop"

# We are running from $shorebirdRootDir\bin
$shorebirdBinDir = (Get-Item $PSScriptRoot).FullName
$shorebirdRootDir = (Get-Item $shorebirdBinDir\..\).FullName
$flutterVersion = Get-Content "$shorebirdBinDir\internal\flutter.version"
$shorebirdCacheDir = [IO.Path]::Combine($shorebirdRootDir, "bin", "cache")
$shorebirdCliDir = [IO.Path]::Combine($shorebirdRootDir, "packages", "shorebird_cli")
# shorebird.bat builds the same dart and snapshot paths; keep them in sync.
$snapshotPath = [IO.Path]::Combine($shorebirdCacheDir, "shorebird.snapshot")
$stampPath = [IO.Path]::Combine($shorebirdCacheDir, "shorebird.stamp")
# The CLI publish_cli.yaml builds for each stable commit, and the commit it's
# for. Only one of the two stamps exists at a time, so shorebird.bat runs the
# binary when its stamp does.
$prebuiltPath = [IO.Path]::Combine($shorebirdCacheDir, "shorebird.exe")
$prebuiltStampPath = [IO.Path]::Combine($shorebirdCacheDir, "shorebird-cli.stamp")
$flutterPath = [IO.Path]::Combine($shorebirdCacheDir, "flutter", $flutterVersion)
$flutter = [IO.Path]::Combine($shorebirdCacheDir, "flutter", $flutterVersion, "bin", "flutter.bat")
$shorebirdScript = [IO.Path]::Combine($shorebirdCliDir, "bin", "shorebird.dart")
$dart = [IO.Path]::Combine($flutterPath, "bin", "cache", "dart-sdk", "bin", "dart.exe")

# Executes $command and redirects as much output to $null as possible.
#
# This is a workaround for old versions of Powershell treating any write to
# the Error stream with $ErrorActionPreference = "Stop" as a terminating error.
# This is fixed in Powershell 7.1.
# 
# See https://github.com/PowerShell/PowerShell/issues/4002 for more info.
function Invoke-SilentlyIfNeeded($command) {
    $isErrorStreamIssueFixed = $PSVersionTable.PSVersion -ge [version]'7.1'
    if ($isErrorStreamIssueFixed) {
        # Execute the command with no redirection.
        & $command
    }
    else {
        # Otherwise redirect everything _but_ the Error stream to $null. See
        # https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_output_streams?view=powershell-7.3#long-description
        # for a description of these streams.
        & $command  1> $null 3> $null 4> $null 5> $null 6> $null
    }
}

function Test-GitInstalled {
    if (Get-Command git -ErrorAction SilentlyContinue) {
        Write-Debug "Git is installed."
    }
    else {
        [Console]::Error.WriteLine("No git installation detected. Git is required to use shorebird.")
        exit 1
    }
}

function Test-ShorebirdNeedsUpdate {
    Write-Debug "Checking whether shorebird needs to be rebuilt"

    # Invalidate cache if:
    #  * snapshotFile is not a file, or
    #  * stampFile is not a file, or
    #  * stampFile is an empty file, or
    #  * Contents of stampFile contains a different git hash than HEAD, or
    #  * pubspec.yaml last modified after pubspec.lock
    $snapshotFile = [System.IO.FileInfo] $snapshotPath
    $stampFile = [System.IO.FileInfo] $stampPath
    $pubspecFile = [System.IO.FileInfo] "$shorebirdCliDir\pubspec.yaml"
    $pubspecLockFile = [System.IO.FileInfo] "$shorebirdRootDir\pubspec.lock"

    Push-Location $shorebirdRootDir
    $compileKey = & { git rev-parse HEAD } -split
    Pop-Location

    if (!$snapshotFile.Exists) {
        Write-Debug "snapshot file does not exist, shorebird needs update"
        return $true
    }

    if (!$stampFile.Exists) {
        Write-Debug "stamp file does not exist at $($stampFile), shorebird needs update"
        return $true
    }

    if ($stampFile.Length -eq 0) {
        Write-Debug "stamp file is empty, shorebird needs update"
        return $true
    }

    $stampFileContents = Get-Content $stampFile
    if ($stampFileContents -ne $compileKey) {
        Write-Debug "contents of stamp file do not match compile key ($($stampFileContents) vs $($compileKey)), shorebird needs update"
        return $true
    }

    if ($pubspecFile.LastWriteTime -gt $pubspecLockFile.LastWriteTime) {
        Write-Debug "pubspec.yaml updated more recently than pubspec.lock, shorebird needs update"
        return $true
    }

    Write-Debug "shorebird does not need update"
    return $false
}

function Test-PrebuiltIsCurrent($revision) {
    if (!(Test-Path $prebuiltPath) -or !(Test-Path $prebuiltStampPath)) {
        return $false
    }
    # [string]: an empty stamp reads as $null.
    return ([string](Get-Content $prebuiltStampPath -Raw)).Trim() -eq $revision
}

# Installs the CLI that publish_cli.yaml built for this commit (every commit
# pushed to stable has one): a ~5.5 MB download in place of cloning the pinned
# Flutter and compiling the CLI with its Dart SDK. Returns $false, leaving
# today's path to build it, when there is none to use: a commit with no
# binaries (main, a branch, a fork), local changes to what it's built from, a
# platform it isn't built for, no curl.exe, a failed download, or a binary that
# doesn't start. Its messages go to stderr itself: its output is the result.
function Install-PrebuiltCli($revision) {
    if (!$revision) { return $false }
    # Native commands' stderr must not stop the script (Windows PowerShell
    # treats it as an error under "Stop"); each step's result is checked.
    $ErrorActionPreference = "Continue"
    $ProgressPreference = "SilentlyContinue"

    $arch = $env:PROCESSOR_ARCHITEW6432
    if (!$arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    if ($arch -ne "AMD64") { return $false }
    if (!(Get-Command curl.exe -ErrorAction SilentlyContinue)) { return $false }

    # The binary is the commit as published: with local changes, build those.
    # FullName ends in a backslash, which Windows PowerShell would pass as an
    # escaped quote inside a quoted (spaced) path.
    $changes = git -C "$($shorebirdRootDir.TrimEnd('\'))" status --porcelain -- bin packages third_party pubspec.yaml pubspec.lock 2> $null
    if ($LASTEXITCODE -ne 0 -or $changes) { return $false }

    # Keep the default and the trailing slash handling in sync with
    # ShorebirdEnv.downloadUrl.
    $downloadUrl = 'https://download.shorebird.dev'
    if ($env:SHOREBIRD_DOWNLOAD_URL) { $downloadUrl = $env:SHOREBIRD_DOWNLOAD_URL }
    $url = "$($downloadUrl.TrimEnd('/'))/shorebird-cli/$revision/shorebird-windows-x64.zip"
    # Its own directory per run: nothing locks two cold runs apart on Windows.
    $tmp = [IO.Path]::Combine($shorebirdCacheDir, "shorebird-cli.$([guid]::NewGuid()).tmp")
    $zip = [IO.Path]::Combine($tmp, "cli.zip")
    try {
        New-Item -ItemType Directory -Path $tmp -Force -ErrorAction Stop | Out-Null

        # The checksum first, quietly: a commit with no binaries gets a 404
        # here, and building it is the normal path for one, not an error.
        curl.exe --fail --silent --location --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 30 --output "$zip.sha256" "$url.sha256" 2> $null
        if ($LASTEXITCODE -ne 0) { return $false }
        [Console]::Error.WriteLine("Downloading Shorebird...")
        curl.exe --fail --silent --location --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 30 --output "$zip" "$url" 2> $null
        if ($LASTEXITCODE -ne 0) {
            [Console]::Error.WriteLine("Couldn't download $url; building Shorebird instead.")
            return $false
        }
        $expected = ((Get-Content "$zip.sha256" -Raw).Trim() -split '\s+')[0]
        $actual = (Get-FileHash -Algorithm SHA256 -Path $zip -ErrorAction Stop).Hash
        if (!$expected -or $actual -ne $expected) {
            [Console]::Error.WriteLine("$url doesn't match its checksum; building Shorebird instead.")
            return $false
        }
        # Its output is discarded: a failed one writes an assembly object
        # first, which would make this function's result truthy.
        $null = Expand-Archive -Path $zip -DestinationPath $tmp -Force -ErrorAction Stop
        $exe = [IO.Path]::Combine($tmp, "shorebird.exe")
        if (!(Test-Path $exe)) {
            [Console]::Error.WriteLine("$url has no shorebird.exe; building Shorebird instead.")
            return $false
        }

        # During `shorebird upgrade` the old binary is running, so Windows won't
        # let us overwrite or delete it, only rename it. Each gets its own name:
        # one moved aside earlier may still be running too.
        if (Test-Path $prebuiltPath) {
            Move-Item $prebuiltPath "$prebuiltPath.$([guid]::NewGuid()).old" -ErrorAction Stop
        }
        # The CLI finds its install from its own path, so it's checked in place.
        Move-Item $exe $prebuiltPath -ErrorAction Stop
        Remove-Item "$prebuiltPath.*.old" -ErrorAction SilentlyContinue
        & $prebuiltPath --version *> $null
        if ($LASTEXITCODE -ne 0) {
            [Console]::Error.WriteLine("The downloaded Shorebird didn't start; building it instead.")
            Remove-Item $prebuiltPath -ErrorAction SilentlyContinue
            return $false
        }
        Remove-Item $stampPath -ErrorAction SilentlyContinue
        Set-Content -Path $prebuiltStampPath -Value $revision -ErrorAction Stop
        return $true
    }
    catch {
        [Console]::Error.WriteLine("Couldn't install the downloaded Shorebird ($_); building it instead.")
        return $false
    }
    finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Update-Flutter {
    Write-Output "Updating Flutter..."

    if (!(Test-Path $flutterPath)) {
        # Keep the default in sync with defaultFlutterGitUrl in
        # shorebird_env.dart.
        $flutterGitUrl = 'https://github.com/shorebirdtech/flutter.git'
        if ($env:SHOREBIRD_FLUTTER_GIT_URL) {
            $flutterGitUrl = $env:SHOREBIRD_FLUTTER_GIT_URL
        }
        # Flutter has paths over Windows' 260-character limit. Setting
        # core.longpaths in the clone's own config lets the checkout write
        # them without a machine-wide (admin) git setting.
        Invoke-SilentlyIfNeeded {
            git clone --filter=tree:0 --config core.longpaths=true "$flutterGitUrl" --no-checkout "$flutterPath"
        }
    }
    else {
        Invoke-SilentlyIfNeeded {
            git -C "$flutterPath" fetch
        }
    }

    Invoke-SilentlyIfNeeded {
        # Check out on a local `stable` branch so flutter_tools uses stable
        # feature-flag defaults instead of `[user-branch]`, and clear any
        # cached version file from an earlier detached checkout before
        # `--version` runs.
        git -C "$flutterPath" checkout -B stable "$flutterVersion"
    }
    $flutterVersionFile = [IO.Path]::Combine($flutterPath, "bin", "cache", "flutter.version.json")
    Remove-Item $flutterVersionFile -Force -ErrorAction SilentlyContinue

    # Set FLUTTER_STORAGE_BASE_URL to Shorebird's download host and execute a
    # `flutter` command to trigger a download of Dart, etc. Keep the default and
    # the trailing slash handling in sync with ShorebirdEnv.downloadUrl.
    if ($env:SHOREBIRD_DOWNLOAD_URL) {
        $env:FLUTTER_STORAGE_BASE_URL = $env:SHOREBIRD_DOWNLOAD_URL.TrimEnd('/');
    }
    else {
        $env:FLUTTER_STORAGE_BASE_URL = 'https://download.shorebird.dev';
    }
    & $flutter --version
    Remove-Item Env:\FLUTTER_STORAGE_BASE_URL
}

function Update-Shorebird {
    Push-Location $shorebirdRootDir
    $compileKey = & { git rev-parse HEAD } -split
    Pop-Location
 
    Write-Output "Rebuilding shorebird..."

    Update-Flutter

    Push-Location $shorebirdCliDir
    # Install exactly the versions and bytes in the checked-in pubspec.lock, so
    # every install runs the dependencies we tested. The lockfile names pub.dev
    # as each package's source, so with a mirror (PUB_HOSTED_URL) pub can't use
    # it at all; resolve those installs as before.
    $pubGetArgs = @('pub', 'get')
    if (!$env:PUB_HOSTED_URL -or $env:PUB_HOSTED_URL.TrimEnd('/') -eq 'https://pub.dev') {
        $pubGetArgs += '--enforce-lockfile'
    }
    & $dart @pubGetArgs
    $pubGetExitCode = $LASTEXITCODE
    Pop-Location
    if ($pubGetExitCode -eq 65) {
        Write-Output "Error: Couldn't install the exact packages in Shorebird's pubspec.lock: a pubspec.yaml in $shorebirdRootDir changed, or a downloaded package's hash doesn't match the lockfile. Undo any local changes there (git -C `"$shorebirdRootDir`" status) and run shorebird again. If there are none, report it at https://github.com/shorebirdtech/shorebird/issues."
        exit $pubGetExitCode
    }
    elseif ($pubGetExitCode -ne 0) {
        Write-Output "Command 'pub get' failed, giving up."
        exit $pubGetExitCode
    }
    # pub get may not update pubspec.lock's mtime if dependencies are unchanged,
    # which would cause the pubspec.yaml -gt pubspec.lock check to keep
    # triggering a rebuild on every invocation.
    (Get-Item "$shorebirdRootDir/pubspec.lock").LastWriteTime = Get-Date

    Write-Output "Compiling shorebird..."

    # Compile our snapshot
    # We invoke `$SNAPSHOT_PATH completion` to trigger the "completion" command, which
    # avoids executing as much of our code as possible. We do this because running
    # the script here (instead of from the compiled snapshot) invalidates a lot of
    # assumptions we make about the cwd in the shorebird_cli tool.
    #
    # Compile to a temporary file and move it into place: during
    # `shorebird upgrade` the running CLI has the old snapshot mapped, so
    # Windows won't let us overwrite or delete it, only rename it.
    $snapshotTmpPath = "$snapshotPath.tmp"
    & $dart --verbosity=error --disable-dart-dev --snapshot="$snapshotTmpPath" `
        --snapshot-kind="app-jit" --packages="$shorebirdRootDir/.dart_tool/package_config.json" `
        --no-enable-mirrors "$shorebirdScript" completion > $null
    $compileExitCode = $LASTEXITCODE
    if ($compileExitCode -ne 0) {
        Write-Output "Compiling shorebird failed, giving up."
        exit $compileExitCode
    }
    # Each old snapshot gets its own name: one moved aside by an earlier
    # rebuild may still be mapped by a shorebird that hasn't exited.
    if (Test-Path $snapshotPath) {
        Move-Item $snapshotPath "$snapshotPath.$([guid]::NewGuid()).old"
    }
    Move-Item $snapshotTmpPath $snapshotPath
    # Old snapshots still mapped are removed by a later rebuild.
    Remove-Item "$snapshotPath.*.old" -ErrorAction SilentlyContinue
    Remove-Item "$prebuiltPath.*.old" -ErrorAction SilentlyContinue

    Write-Debug "writing $compileKey to $stampPath"
    Remove-Item $prebuiltStampPath -ErrorAction SilentlyContinue
    Set-Content -Path $stampPath -Value $compileKey
}

# PowerShell drops the first `--` from a script's arguments: in
# `shorebird release android -- --dart-define=FOO=bar`, $args holds `release`,
# `android` and `--dart-define=FOO=bar`. shorebird needs the `--` to tell its
# own options from the ones it passes to Flutter, so put it back, at the place
# the command's source text shows. Arguments after `--` are all positional, so
# each element of the source after it is one argument, counted from the end.
#
# `powershell -File` keeps `--` and has no source text (shorebird.bat runs dart
# itself and doesn't come through here); anything this can't match to its
# source (a splat, a line continued onto the next line in Windows PowerShell)
# is passed on as it came.
function Restore-EndOfOptions($arguments, $invocation) {
    # Statement holds the whole statement (PowerShell 7.4+); Line, only the
    # first line of it. Read Statement through PSObject: older versions don't
    # have it, and under Set-StrictMode reading a missing property throws.
    $source = $null
    $statement = $invocation.PSObject.Properties['Statement']
    if ($statement) { $source = $statement.Value }
    if (!$source) { $source = $invocation.Line }
    if (!$source -or $source.TrimEnd().EndsWith('`')) { return $arguments }

    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$errors)
    if ($errors.Count -gt 0) { return $arguments }

    # Find this command in the statement: by name, or by the call operator
    # (`& $path`) when that's how it was run.
    $commands = @($ast.FindAll({
                param($node)
                if ($node -isnot [System.Management.Automation.Language.CommandAst]) { return $false }
                if ($invocation.InvocationName -in '&', '.') {
                    return $node.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown
                }
                return $node.CommandElements[0].Extent.Text -eq $invocation.InvocationName
            }, $true))
    if ($commands.Count -ne 1) { return $arguments }

    $elements = $commands[0].CommandElements
    $separator = -1
    for ($i = 1; $i -lt $elements.Count; $i++) {
        if ($elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $elements[$i].Extent.Text -eq '--') {
            $separator = $i
            break
        }
    }
    if ($separator -lt 0) { return $arguments }

    $after = @($elements | Select-Object -Skip ($separator + 1))
    if ($after.Count -gt $arguments.Count) { return $arguments }
    $at = $arguments.Count - $after.Count
    for ($i = 0; $i -lt $after.Count; $i++) {
        $element = $after[$i]
        if ($element -is [System.Management.Automation.Language.VariableExpressionAst] -and $element.Splatted) {
            return $arguments
        }
        if ($element -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $element.Value -cne $arguments[$at + $i]) {
            return $arguments
        }
    }
    # Insert by index: the pipeline (Select-Object) would drop $null arguments
    # and shift where `--` goes.
    $restored = [System.Collections.ArrayList]::new($arguments)
    $restored.Insert($at, '--')
    return $restored.ToArray()
}

Test-GitInstalled

$shorebirdArgs = @(Restore-EndOfOptions $args $MyInvocation)

# Setup output (its messages, git, flutter --version, pub get) goes to stderr,
# so stdout is only the command's own: `$(shorebird flutter path)` and `--json`
# read it. Write-Host would go to stdout under `powershell -File`.
Push-Location $shorebirdRootDir
$revision = "$(& { git rev-parse HEAD })".Trim()
Pop-Location
if (!(Test-PrebuiltIsCurrent $revision) -and (Test-ShorebirdNeedsUpdate)) {
    if (!(Install-PrebuiltCli $revision)) {
        Update-Shorebird | ForEach-Object { [Console]::Error.WriteLine($_) }
    }
}

# shorebird.bat runs the snapshot itself, so cmd's arguments reach dart as typed.
if ($env:SHOREBIRD_SETUP_ONLY) {
    exit 0
}

if (Test-PrebuiltIsCurrent $revision) {
    & $prebuiltPath $shorebirdArgs
    exit $LASTEXITCODE
}

& $dart --disable-dart-dev --packages="$shorebirdRootDir\.dart_tool\package_config.json" "$snapshotPath" $shorebirdArgs
# Exit with the CLI's exit code; otherwise powershell -File exits 0.
exit $LASTEXITCODE
