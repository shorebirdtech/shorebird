import 'dart:convert';

/// Decodes the output of a process, such as its stdout or stderr.
extension DecodeLines on Stream<List<int>> {
  /// Decodes this stream as UTF-8 and splits it into lines.
  ///
  /// Apps and devices can print bytes that aren't valid UTF-8. Those become
  /// U+FFFD rather than an error, which would end the CLI.
  Stream<String> asLines() =>
      // `bind` rather than `transform`, which throws on a Stream<Uint8List>.
      const Utf8Decoder(
        allowMalformed: true,
      ).bind(this).transform(const LineSplitter());
}
