// cspell:words FFFD
import 'dart:convert';

import 'package:shorebird_cli/src/extensions/byte_stream.dart';
import 'package:test/test.dart';

void main() {
  group('asLines', () {
    test('splits lines that span chunks', () {
      final stream = Stream.fromIterable([
        utf8.encode('one\ntw'),
        utf8.encode('o\r\nthree'),
      ]);
      expect(
        stream.asLines(),
        emitsInOrder(['one', 'two', 'three', emitsDone]),
      );
    });

    test('reassembles a character split across chunks', () {
      final bytes = utf8.encode('é');
      final stream = Stream.fromIterable([
        [bytes.first],
        [bytes.last],
      ]);
      expect(stream.asLines(), emitsInOrder(['é', emitsDone]));
    });

    test('replaces malformed bytes and keeps going', () {
      final stream = Stream.value([
        ...utf8.encode('a'),
        0xFF,
        ...utf8.encode('b\nnext'),
      ]);
      expect(stream.asLines(), emitsInOrder(['a\u{FFFD}b', 'next', emitsDone]));
    });
  });
}
