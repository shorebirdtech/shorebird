// cspell:words varint varints
import 'dart:convert';
import 'dart:typed_data';

/// Reads `android:versionName` and `android:versionCode` from a compiled
/// `AndroidManifest.xml`, without the Android SDK or Java.
///
/// An .apk holds the manifest as Android binary XML; an .aab holds it as the
/// protobuf `aapt.pb.XmlNode` (see aapt2's Resources.proto).
abstract final class AndroidManifestVersion {
  /// The resource IDs of `android:versionCode` and `android:versionName`,
  /// which identify them even when a shrinker removed their names.
  static const _versionCodeId = 0x0101021b;
  static const _versionNameId = 0x0101021c;

  /// The release version `shorebird release` reads from the manifest
  /// [bytes]: `<versionName>+<versionCode>`, as `shorebird release android`
  /// builds it from `bundletool dump manifest`, which prints a missing
  /// attribute as nothing and trims what it prints. So an app with no
  /// versionName is `+<versionCode>`, the release version it already has.
  ///
  /// Throws a [FormatException] if [bytes] is neither format.
  static String releaseVersion(Uint8List bytes) {
    final (:name, :code) = _isBinaryXml(bytes)
        ? _fromBinaryXml(bytes)
        : _fromProto(bytes);
    return '${(name ?? '').trim()}+${(code ?? '').trim()}';
  }

  /// Binary XML starts with a RES_XML_TYPE chunk header (type 0x0003,
  /// header size 8).
  static bool _isBinaryXml(Uint8List bytes) =>
      bytes.length >= 8 &&
      ByteData.sublistView(bytes).getUint32(0, Endian.little) == 0x00080003;

  static ({String? name, String? code}) _fromBinaryXml(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    void check(int end) {
      if (end > bytes.length) {
        throw const FormatException('truncated binary XML');
      }
    }

    var strings = <String>[];
    var resourceIds = <int>[];
    var offset = 8;
    while (offset + 8 <= bytes.length) {
      final type = data.getUint16(offset, Endian.little);
      final headerSize = data.getUint16(offset + 2, Endian.little);
      final size = data.getUint32(offset + 4, Endian.little);
      if (size < 8) throw const FormatException('malformed binary XML');
      check(offset + size);
      switch (type) {
        case 0x0001:
          strings = _stringPool(bytes, offset);
        case 0x0180:
          resourceIds = [
            for (var i = offset + headerSize; i + 4 <= offset + size; i += 4)
              data.getUint32(i, Endian.little),
          ];
        case 0x0102:
          final element = offset + headerSize;
          check(element + 20);
          final name = data.getUint32(element + 4, Endian.little);
          if (name < strings.length && strings[name] == 'manifest') {
            final start = data.getUint16(element + 8, Endian.little);
            final attributeSize = data.getUint16(element + 10, Endian.little);
            final count = data.getUint16(element + 12, Endian.little);
            String? versionName;
            String? versionCode;
            for (var i = 0; i < count; i++) {
              final attribute = element + start + i * attributeSize;
              check(attribute + 20);
              final nameIndex = data.getUint32(attribute + 4, Endian.little);
              final raw = data.getUint32(attribute + 8, Endian.little);
              final dataType = data.getUint8(attribute + 15);
              final value = data.getUint32(attribute + 16, Endian.little);
              final id = nameIndex < resourceIds.length
                  ? resourceIds[nameIndex]
                  : null;
              final attributeName = nameIndex < strings.length
                  ? strings[nameIndex]
                  : null;
              String? text() => switch (dataType) {
                // TYPE_STRING
                0x03 when value < strings.length => strings[value],
                // TYPE_INT_DEC, TYPE_INT_HEX
                0x10 || 0x11 => value.toSigned(32).toString(),
                _ when raw < strings.length => strings[raw],
                _ => null,
              };
              if (id == _versionCodeId || attributeName == 'versionCode') {
                versionCode = text();
              } else if (id == _versionNameId ||
                  attributeName == 'versionName') {
                versionName = text();
              }
            }
            return (name: versionName, code: versionCode);
          }
      }
      offset += size;
    }
    throw const FormatException('the manifest has no <manifest> element');
  }

  /// The strings of the RES_STRING_POOL_TYPE chunk at [chunk].
  static List<String> _stringPool(Uint8List bytes, int chunk) {
    final data = ByteData.sublistView(bytes);
    final count = data.getUint32(chunk + 8, Endian.little);
    final isUtf8 = data.getUint32(chunk + 16, Endian.little) & 0x100 != 0;
    final stringsStart = chunk + data.getUint32(chunk + 20, Endian.little);
    final offsets = chunk + data.getUint16(chunk + 2, Endian.little);
    if (offsets + count * 4 > bytes.length) {
      throw const FormatException('truncated binary XML');
    }
    return [
      for (var i = 0; i < count; i++)
        _poolString(
          bytes,
          stringsStart + data.getUint32(offsets + i * 4, Endian.little),
          isUtf8: isUtf8,
        ),
    ];
  }

  static String _poolString(Uint8List bytes, int at, {required bool isUtf8}) {
    final data = ByteData.sublistView(bytes);
    var offset = at;
    if (isUtf8) {
      // The length in UTF-16 units, then in bytes, each in one or two bytes.
      int length() {
        final first = data.getUint8(offset++);
        if (first & 0x80 == 0) return first;
        return (first & 0x7f) << 8 | data.getUint8(offset++);
      }

      length();
      final byteLength = length();
      if (offset + byteLength > bytes.length) {
        throw const FormatException('truncated binary XML');
      }
      return utf8.decode(
        Uint8List.sublistView(bytes, offset, offset + byteLength),
        allowMalformed: true,
      );
    }
    var length = data.getUint16(offset, Endian.little);
    offset += 2;
    if (length & 0x8000 != 0) {
      length = (length & 0x7fff) << 16 | data.getUint16(offset, Endian.little);
      offset += 2;
    }
    if (offset + length * 2 > bytes.length) {
      throw const FormatException('truncated binary XML');
    }
    return String.fromCharCodes([
      for (var i = 0; i < length; i++)
        data.getUint16(offset + i * 2, Endian.little),
    ]);
  }

  /// Reads the root `XmlNode`: field 1 is its `XmlElement`, whose field 3 is
  /// its name and field 4 its attributes. An `XmlAttribute`'s field 2 is its
  /// name, 3 its value as written, 5 its resource ID and 6 its compiled
  /// `Item` (field 7, `Primitive`; its field 6 is `int_decimal_value`).
  static ({String? name, String? code}) _fromProto(Uint8List bytes) {
    final node = _ProtoMessage(bytes);
    final element = node.message(1);
    if (element == null || element.string(3) != 'manifest') {
      throw const FormatException('the manifest has no <manifest> element');
    }
    String? versionName;
    String? versionCode;
    for (final attribute in element.messages(4)) {
      final id = attribute.varint(5);
      final name = attribute.string(2);
      final value = attribute.string(3);
      if (id == _versionCodeId || name == 'versionCode') {
        versionCode = (value?.isNotEmpty ?? false)
            ? value
            : attribute.message(6)?.message(7)?.varint(6)?.toString();
      } else if (id == _versionNameId || name == 'versionName') {
        versionName = value;
      }
    }
    return (name: versionName, code: versionCode);
  }
}

/// The fields of one protobuf message, enough to read a manifest.
class _ProtoMessage {
  _ProtoMessage(Uint8List bytes) {
    var offset = 0;
    int varint() {
      var result = 0;
      var shift = 0;
      while (true) {
        if (offset >= bytes.length || shift > 63) {
          throw const FormatException('malformed protobuf');
        }
        final byte = bytes[offset++];
        result |= (byte & 0x7f) << shift;
        if (byte & 0x80 == 0) return result;
        shift += 7;
      }
    }

    while (offset < bytes.length) {
      final key = varint();
      final field = key >> 3;
      switch (key & 7) {
        case 0:
          _varints[field] = varint();
        case 1:
          offset += 8;
        case 2:
          final length = varint();
          if (length < 0 || offset + length > bytes.length) {
            throw const FormatException('malformed protobuf');
          }
          (_bytes[field] ??= []).add(
            Uint8List.sublistView(bytes, offset, offset + length),
          );
          offset += length;
        case 5:
          offset += 4;
        default:
          throw const FormatException('malformed protobuf');
      }
    }
    if (offset > bytes.length) {
      throw const FormatException('malformed protobuf');
    }
  }

  final _varints = <int, int>{};
  final _bytes = <int, List<Uint8List>>{};

  int? varint(int field) => _varints[field];

  String? string(int field) {
    final value = _bytes[field]?.firstOrNull;
    return value == null ? null : utf8.decode(value, allowMalformed: true);
  }

  _ProtoMessage? message(int field) {
    final value = _bytes[field]?.firstOrNull;
    return value == null ? null : _ProtoMessage(value);
  }

  Iterable<_ProtoMessage> messages(int field) =>
      (_bytes[field] ?? const []).map(_ProtoMessage.new);
}
