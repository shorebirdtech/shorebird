import 'dart:typed_data';

// Asset patches carry data only. Native libraries, DEX bytecode and Apple
// frameworks change only in a release, so a changed asset that is executable
// code is refused here; the Shorebird API applies the same rules on commit.

final _versionedSharedObject = RegExp(r'\.so(\.\d+)+$');

const _executableExtensions = <String, String>{
  '.so': 'a native library',
  '.dylib': 'a native library',
  '.dex': 'Android DEX bytecode',
  '.odex': 'Android optimized DEX bytecode',
  '.oat': 'Android compiled code',
  '.jar': 'a Java archive',
  '.apk': 'an Android app package',
  '.aab': 'an Android app bundle',
};

/// Why [path] (a `/`-separated asset or archive entry path) names executable
/// code by its name, or null when it does not.
String? executablePathReason(String path) {
  final segments = path.toLowerCase().split('/');
  for (final dir in segments.take(segments.length - 1)) {
    if (dir.endsWith('.framework') || dir.endsWith('.xcframework')) {
      return 'it is inside an Apple framework bundle';
    }
  }
  final name = segments.last;
  if (name.endsWith('.framework') || name.endsWith('.xcframework')) {
    return 'it is an Apple framework bundle';
  }
  for (final MapEntry(key: ext, value: what) in _executableExtensions.entries) {
    if (name.endsWith(ext)) return 'its $ext extension marks $what';
  }
  if (_versionedSharedObject.hasMatch(name)) {
    return 'its .so extension marks a native library';
  }
  return null;
}

/// Why [bytes] are executable code by their content, or null when they are
/// not. See [ExecutableCodeScanner].
String? executableContentReason(List<int> bytes) =>
    (ExecutableCodeScanner()..add(bytes)).reason;

/// Finds executable code in a file fed to it in chunks, holding at most one
/// zip header's worth of bytes between them: an ELF, Mach-O or DEX file, or
/// an archive (a zip at any offset, as Android's zip reader finds one) with
/// an entry [executablePathReason] refuses, such as `classes.dex` or
/// `lib/arm64-v8a/libfoo.so`.
class ExecutableCodeScanner {
  final _head = <int>[];
  Uint8List _carry = Uint8List(0);
  String? _reason;

  /// Why the bytes added so far are executable code, or null.
  String? get reason => _reason;

  /// Scans the next [chunk] of the file.
  void add(List<int> chunk) {
    if (_reason != null || chunk.isEmpty) return;
    if (_head.length < 4) {
      _head.addAll(chunk.take(4 - _head.length));
      if (_head.length == 4) _reason = _magicReason(_head);
    }
    final buf = Uint8List(_carry.length + chunk.length)
      ..setAll(0, _carry)
      ..setAll(_carry.length, chunk);
    final data = ByteData.sublistView(buf);
    var i = 0;
    for (; i < buf.length && _reason == null; i++) {
      if (buf[i] != 0x50) continue;
      if (i + 4 > buf.length) break;
      if (buf[i + 1] != 0x4b) continue;
      final int nameLengthAt;
      final int nameAt;
      if (buf[i + 2] == 0x03 && buf[i + 3] == 0x04) {
        (nameLengthAt, nameAt) = (i + 26, i + 30);
      } else if (buf[i + 2] == 0x01 && buf[i + 3] == 0x02) {
        (nameLengthAt, nameAt) = (i + 28, i + 46);
      } else {
        continue;
      }
      if (nameAt > buf.length) break;
      final nameEnd = nameAt + data.getUint16(nameLengthAt, Endian.little);
      if (nameEnd > buf.length) break;
      final name = String.fromCharCodes(buf, nameAt, nameEnd);
      if (executablePathReason(name.replaceAll(r'\', '/')) != null) {
        _reason = 'it is an archive containing $name';
      }
    }
    // Keep the incomplete header the scan stopped at, if any: at most 46
    // bytes and a 65535-byte name, so the carry stays bounded.
    _carry = Uint8List.sublistView(buf, i);
  }

  static String? _magicReason(List<int> b) {
    final magic = b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
    return switch (magic) {
      0x7f454c46 => 'it is an ELF binary (native code)',
      0xfeedface ||
      0xfeedfacf ||
      0xcefaedfe ||
      0xcffaedfe => 'it is a Mach-O binary (native code)',
      0xcafebabe ||
      0xcafebabf => 'it is a Mach-O universal binary or Java class file',
      0x6465780a => 'it is Android DEX bytecode', // "dex\n"
      0x6465790a => 'it is Android optimized DEX bytecode', // "dey\n"
      _ => null,
    };
  }
}
