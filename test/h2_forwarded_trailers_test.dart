import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/http/h2/frame.dart';
import 'package:proxypin/network/http/h2/h2_codec.dart';
import 'package:proxypin/network/http/h2/hpack/hpack.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_headers.dart';

List<int> _dataFrame(int streamId, List<int> payload) {
  return FrameHeader(payload.length, FrameType.data, 0, streamId).encode().followedBy(payload).toList();
}

List<({FrameType type, int flags, int streamId, List<int> payload})> _splitFrames(List<int> bytes) {
  final frames = <({FrameType type, int flags, int streamId, List<int> payload})>[];
  var offset = 0;
  while (offset + FrameReader.headerLength <= bytes.length) {
    final length = (bytes[offset] << 16) | (bytes[offset + 1] << 8) | bytes[offset + 2];
    final type = FrameType.values[bytes[offset + 3]];
    final flags = bytes[offset + 4];
    final streamId =
        ((bytes[offset + 5] << 24) | (bytes[offset + 6] << 16) | (bytes[offset + 7] << 8) | bytes[offset + 8]) &
        0x7fffffff;
    final payload = bytes.sublist(offset + 9, offset + 9 + length);
    frames.add((type: type, flags: flags, streamId: streamId, payload: payload));
    offset += 9 + length;
  }
  expect(offset, bytes.length);
  return frames;
}

void main() {
  test('streaming upload trailers wait behind initial HEADERS and buffered DATA', () async {
    for (final copyForForwarding in [false, true]) {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final peerFuture = server.first;
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
      final remote = Channel(socket);
      remote.dispatcher.encoder = Http2RequestDecoder();
      final context = ChannelContext();

      final decodedRequest = HttpRequest(HttpMethod.post, '/upload', protocolVersion: 'HTTP/2')
        ..streamId = 1
        ..hostAndPort = HostAndPort('https://', 'example.com', 443)
        ..streamingBody = true;
      decodedRequest.trailers = HttpHeaders()..add('grpc-status', '0');
      context.putStreamRequest(1, decodedRequest);

      // 模拟初始 HEADERS 尚在拦截器/上游建连中时，DATA 和 trailers 已到达。
      context.bufferPendingHttp2StreamFrame(1, _dataFrame(1, [1, 2, 3, 4]));
      context.bufferPendingHttp2Trailers(1, decodedRequest);
      decodedRequest.encodeTrailersOnly = true;

      final forwardedRequest = copyForForwarding ? decodedRequest.copy() : decodedRequest;
      final peer = await peerFuture;
      final received = BytesBuilder();
      final peerDone = Completer<void>();
      peer.listen(
        (Uint8List data) => received.add(data),
        onDone: peerDone.complete,
        onError: peerDone.completeError,
        cancelOnError: true,
      );

      try {
        await context.writeForwardedRequest(remote, forwardedRequest);
        await socket.close();
        await peerDone.future.timeout(const Duration(seconds: 5));

        final frames = _splitFrames(received.takeBytes());
        expect(frames.map((frame) => frame.type), [
          FrameType.headers,
          FrameType.data,
          FrameType.headers,
        ], reason: copyForForwarding ? 'copied initial request' : 'same decoded request');
        expect(frames[0].flags & FrameHeader.flagsEndStream, 0);
        expect(frames[1].payload, [1, 2, 3, 4]);
        expect(frames[2].flags & FrameHeader.flagsEndStream, FrameHeader.flagsEndStream);

        final hpackDecoder = HPackDecoder();
        final headerBlocks = frames.where((frame) => frame.type == FrameType.headers).map((frame) {
          return hpackDecoder.decode(frame.payload).fold<Map<String, String>>({}, (headers, header) {
            headers[header.nameString] = header.valueString;
            return headers;
          });
        }).toList();
        expect(headerBlocks[0][':method'], 'POST');
        expect(headerBlocks[0][':path'], '/upload');
        expect(headerBlocks[0].containsKey('grpc-status'), isFalse);
        expect(headerBlocks[1]['grpc-status'], '0');
      } finally {
        peer.destroy();
        socket.destroy();
        await server.close();
      }
    }
  });
}
