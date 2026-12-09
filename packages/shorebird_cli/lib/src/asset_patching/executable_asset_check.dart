// cspell:words odex vdex
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// File extensions of executable code: native libraries, Android bytecode
/// and app packages. A patch's assets reach devices without app store
/// review, so a patch must never carry these as Flutter assets.
const Set<String> executableAssetExtensions = {
  '.so',
  '.dex',
  '.odex',
  '.vdex',
  '.oat',
  '.jar',
  '.apk',
  '.aab',
  '.dylib',
};

/// Directory extensions of Apple code bundles. Every file inside one is
/// treated as executable code.
const Set<String> executableBundleExtensions = {'.framework', '.xcframework'};

/// Why the Flutter asset at [key] with [bytes] is executable code, or `null`
/// when it isn't.
///
/// [key] is a canonical `flutter_assets`-relative POSIX path. The check is by
/// name (see [executableAssetExtensions] and [executableBundleExtensions])
/// and by content: ELF, Mach-O (thin or universal), DEX, Java class files,
/// and ZIP archives with entries named as executable code (such as an APK, or
/// a JAR or AAR holding DEX or native libraries).
String? executableAssetReason(String key, Uint8List bytes) {
  final segments = key.toLowerCase().split('/');
  for (final dir in segments.take(segments.length - 1)) {
    final ext = _extension(dir);
    if (executableBundleExtensions.contains(ext)) {
      return 'it is inside a $ext bundle';
    }
  }
  if (_executableExtension(segments.last) case final ext?) {
    return 'its $ext extension marks executable code';
  }
  final kind = _executableContentKind(bytes);
  return kind == null ? null : 'its content is $kind';
}

/// The extension of [name] that marks executable code, if any. A versioned
/// shared library such as `libssl.so.3` counts as `.so`.
String? _executableExtension(String name) {
  final unversioned = name.replaceFirst(_sharedLibraryVersion, '');
  final ext = _extension(unversioned);
  return executableAssetExtensions.contains(ext) ? ext : null;
}

final _sharedLibraryVersion = RegExp(r'(?<=\.so)(\.\d+)+$');

String _extension(String name) {
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot);
}

String? _executableContentKind(Uint8List bytes) {
  if (bytes.length < 4) return null;
  final b = bytes;
  // ELF: 0x7F 'E' 'L' 'F'.
  if (b[0] == 0x7f && b[1] == 0x45 && b[2] == 0x4c && b[3] == 0x46) {
    return 'an ELF binary (a native library or executable)';
  }
  final magic = ByteData.sublistView(b, 0, 4).getUint32(0);
  switch (magic) {
    // Mach-O 32/64-bit, either byte order.
    case 0xfeedface || 0xfeedfacf || 0xcefaedfe || 0xcffaedfe:
      return 'a Mach-O binary (a native library or executable)';
    // Universal (fat) Mach-O, 32/64-bit offsets. 0xCAFEBABE is also the
    // Java class file magic; either way it is executable code.
    case 0xcafebabe || 0xcafebabf || 0xbebafeca || 0xbfbafeca:
      return 'a universal Mach-O binary or Java class file';
  }
  // DEX: "dex\n" followed by a 3-digit version and NUL.
  if (b.length >= 8 &&
      b[0] == 0x64 &&
      b[1] == 0x65 &&
      b[2] == 0x78 &&
      b[3] == 0x0a &&
      b.sublist(4, 7).every((c) => c >= 0x30 && c <= 0x39) &&
      b[7] == 0) {
    return 'Android DEX bytecode';
  }
  // ZIP local file header: "PK\x03\x04".
  if (b[0] == 0x50 && b[1] == 0x4b && b[2] == 0x03 && b[3] == 0x04) {
    final entry = _executableZipEntry(b);
    if (entry != null) {
      return 'a ZIP archive (such as an APK or JAR) holding $entry';
    }
  }
  return null;
}

/// The name of the first entry in the ZIP [bytes] whose extension marks
/// executable code, or `null` when there is none or [bytes] isn't a readable
/// ZIP. Entries are judged by name only, so nothing is decompressed.
String? _executableZipEntry(Uint8List bytes) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } on Object {
    return null;
  }
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final name = file.name.toLowerCase();
    if (_executableExtension(name.split('/').last) != null) {
      return file.name;
    }
  }
  return null;
}
