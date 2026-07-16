import 'dart:convert';
import 'dart:typed_data';

/// Stateful UTF-8 bridge between the dartssh2 byte stream and xterm's
/// String-based `Terminal.write`.
///
/// Incoming SSH data arrives as [Uint8List] chunks that can split a multibyte
/// codepoint across a chunk boundary. A naive per-chunk [utf8.decode] would
/// corrupt such a codepoint, so [decode] feeds each chunk through a chunked
/// UTF-8 decoder that holds any incomplete trailing bytes and emits them only
/// once a later chunk completes the sequence.
class TerminalStreamBridge {
  TerminalStreamBridge() {
    _startConversion();
  }

  // Collects the completed characters emitted during a single [decode] call.
  final StringBuffer _pending = StringBuffer();

  // Byte sink of the active chunked UTF-8 conversion. It buffers an incomplete
  // trailing sequence across [decode] calls until a later chunk completes it.
  late ByteConversionSink _byteSink;

  /// Decodes [chunk], preserving any partial UTF-8 sequence for the next call.
  /// Bytes that complete a codepoint held from a previous call are emitted here.
  String decode(List<int> chunk) {
    _byteSink.add(chunk);
    final String decoded = _pending.toString();
    _pending.clear();
    return decoded;
  }

  /// Wraps [text] as outbound UTF-8 bytes for the SSH stdin channel.
  static Uint8List encode(String text) {
    return Uint8List.fromList(utf8.encode(text));
  }

  /// Drops any buffered partial bytes by starting a fresh chunked conversion,
  /// e.g. on channel teardown. An incomplete trailing sequence is discarded.
  void reset() {
    _startConversion();
  }

  void _startConversion() {
    _pending.clear();
    _byteSink = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_StringBufferSink(_pending));
  }
}

// Forwards decoded string fragments into a shared [StringBuffer] so [decode]
// can drain everything the chunked conversion emitted for one input chunk.
class _StringBufferSink implements Sink<String> {
  _StringBufferSink(this._buffer);

  final StringBuffer _buffer;

  @override
  void add(String data) {
    _buffer.write(data);
  }

  @override
  void close() {}
}
