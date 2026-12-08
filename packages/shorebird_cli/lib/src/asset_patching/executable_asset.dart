import 'dart:typed_data';

// Asset patches carry data only. Native libraries, DEX bytecode and Apple
// frameworks change only in a release, so a changed asset that is executable
// code is refused before upload.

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

/// Finds executable code in a file fed to it in chunks: an ELF, Mach-O or
/// Android bytecode file, or an archive (a zip at any offset, as Android's
/// zip reader finds one) with an entry [executablePathReason] refuses, such
/// as `classes.dex` or `lib/arm64-v8a/libapp.so`, or whose stored data is
/// itself one of those binaries.
///
/// This catches binaries shipped as they are, not code a patch rebuilds from
/// other data (compressed, encoded or nested archives) at runtime.
class ExecutableCodeScanner {
  /// Most zip entry name bytes read per file. Real archives hold far less;
  /// overlapping fake headers, each naming up to 64 KiB, would otherwise cost
  /// about 64 KiB of work per byte scanned.
  static const maxNameBytes = 8 << 20;

  final _head = <int>[];
  var _nameBytes = 0;
  Uint8List _carry = Uint8List(0);
  String? _reason;

  /// Why the bytes added so far are executable code, or null.
  String? get reason => _reason;

  /// Scans the next [chunk] of the file.
  void add(List<int> chunk) {
    if (_reason != null || chunk.isEmpty) return;
    if (_head.length < 8) {
      _head.addAll(chunk.take(8 - _head.length));
      if (_head.length == 8) _reason = _magicReason(_head);
    }
    final buf = Uint8List(_carry.length + chunk.length)
      ..setAll(0, _carry)
      ..setAll(_carry.length, chunk);
    final data = ByteData.sublistView(buf);
    int u16(int at) => data.getUint16(at, Endian.little);
    // The first header whose fields run past this chunk; it is read again
    // with the next one. A header that never completes is not one, so the
    // scan goes on past it either way.
    var pending = buf.length;
    for (var i = 0; i + 4 <= buf.length && _reason == null; i++) {
      if (buf[i] != 0x50 || buf[i + 1] != 0x4b) continue;
      final bool local;
      if (buf[i + 2] == 0x03 && buf[i + 3] == 0x04) {
        local = true;
      } else if (buf[i + 2] == 0x01 && buf[i + 3] == 0x02) {
        local = false;
      } else {
        continue;
      }
      final nameAt = i + (local ? 30 : 46);
      if (nameAt > buf.length) {
        pending = pending < i ? pending : i;
        continue;
      }
      final nameEnd = nameAt + u16(i + (local ? 26 : 28));
      if (nameEnd > buf.length) {
        pending = pending < i ? pending : i;
        continue;
      }
      _nameBytes += nameEnd - nameAt;
      if (_nameBytes > maxNameBytes) {
        _reason = 'it holds more zip entry names than can be checked';
        break;
      }
      final name = String.fromCharCodes(buf, nameAt, nameEnd);
      if (executablePathReason(name.replaceAll(r'\', '/')) != null) {
        _reason = 'it is an archive containing $name';
      } else if (local) {
        // A stored entry can be loaded in place, whatever its name.
        final dataAt = nameEnd + u16(i + 28);
        if (dataAt + 8 > buf.length) {
          pending = pending < i ? pending : i;
        } else if (_magicReason(buf.sublist(dataAt, dataAt + 8)) != null) {
          _reason = 'it is an archive whose entry $name is a binary';
        }
      }
    }
    // A pending header spans at most 30 bytes, two 65535-byte fields and 8
    // bytes of data, so the carry stays bounded. Keep the last 3 bytes too,
    // which may start a signature.
    final keep = buf.length < 3 ? 0 : buf.length - 3;
    _carry = Uint8List.sublistView(buf, pending < keep ? pending : keep);
  }

  // Android bytecode files: a 4-byte tag, a 3-digit version and a NUL.
  static const _bytecodeTags = {
    'dex\n': 'it is Android DEX bytecode',
    'dey\n': 'it is Android optimized DEX bytecode',
    'cdex': 'it is Android compact DEX bytecode',
    'vdex': 'it is Android verified DEX bytecode',
  };

  static bool _isDigit(int b) => b >= 0x30 && b <= 0x39;

  static String? _magicReason(List<int> b) {
    final magic = b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
    switch (magic) {
      case 0x7f454c46:
        return 'it is an ELF binary (native code)';
      case 0xfeedface || 0xfeedfacf || 0xcefaedfe || 0xcffaedfe:
        return 'it is a Mach-O binary (native code)';
      case 0xcafebabe || 0xcafebabf:
        return 'it is a Mach-O universal binary or Java class file';
    }
    if (_isDigit(b[4]) && _isDigit(b[5]) && _isDigit(b[6]) && b[7] == 0) {
      return _bytecodeTags[String.fromCharCodes(b, 0, 4)];
    }
    return null;
  }
}
