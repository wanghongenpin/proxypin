import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/http/h2/frame.dart';
import 'package:proxypin/network/http/h2/h2_codec.dart';
import 'package:proxypin/network/http/h2/hpack/hpack.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/byte_buf.dart';

List<int> _frame(FrameType type, int flags, int streamId, [List<int> payload = const []]) {
  return [...FrameHeader(payload.length, type, flags, streamId).encode(), ...payload];
}

List<int> _headers(HPackEncoder encoder, int streamId, List<Header> headers, {int flags = 5}) {
  final block = encoder.encode(headers);
  return _frame(FrameType.headers, flags, streamId, block);
}

HttpRequest _registerRequest(ChannelContext context, int streamId) {
  final request = HttpRequest(HttpMethod.post, '/bilibili.app.viewunite.v1.View/View', protocolVersion: 'HTTP/2');
  context.putStreamRequest(streamId, request);
  return request;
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
  group('HTTP/2 response trailers', () {
    test('parses gRPC trailing HEADERS instead of creating another response', () {
      final context = ChannelContext();
      _registerRequest(context, 1);
      final decoder = Http2ResponseDecoder();
      final hpack = HPackEncoder();
      final body = List<int>.generate(32, (i) => i);

      final result = decoder.decode(
        context,
        ByteBuf([
          ..._headers(hpack, 1, [
            Header.ascii(':status', '200'),
            Header.ascii('content-type', 'application/grpc'),
          ], flags: FrameHeader.flagsEndHeaders),
          ..._frame(FrameType.data, 0, 1, body),
          ..._headers(hpack, 1, [Header.ascii('grpc-status', '0'), Header.ascii('grpc-message', '')]),
        ]),
      );

      expect(result.isDone, isTrue);
      final response = result.data!;
      expect(response.status.code, 200);
      expect(response.body, body);
      expect(response.trailers?.get('grpc-status'), '0');
      expect(response.trailers?.get('grpc-message'), '');
      expect(response.headers.get('grpc-status'), isNull);
    });

    test('encodes trailers after DATA and ends the stream on trailing HEADERS', () {
      final context = ChannelContext();
      final request = _registerRequest(context, 1);
      final decoder = Http2ResponseDecoder();
      final hpack = HPackEncoder();
      final body = [0, 0, 0, 0, 4, 1, 2, 3, 4];

      final decoded = decoder
          .decode(
            context,
            ByteBuf([
              ..._headers(hpack, 1, [Header.ascii(':status', '200')], flags: FrameHeader.flagsEndHeaders),
              ..._frame(FrameType.data, 0, 1, body),
              ..._headers(hpack, 1, [Header.ascii('grpc-status', '0')]),
            ]),
          )
          .data!;

      final encoded = decoder.encode(context, decoded);
      final frames = _splitFrames(encoded);

      expect(frames.map((f) => f.type), [FrameType.headers, FrameType.data, FrameType.headers]);
      expect(frames[0].flags & FrameHeader.flagsEndStream, 0);
      expect(frames[1].flags & FrameHeader.flagsEndStream, 0);
      expect(frames[2].flags & FrameHeader.flagsEndStream, FrameHeader.flagsEndStream);

      final reparsedContext = ChannelContext();
      final reparsedRequest = _registerRequest(reparsedContext, 1);
      final reparsed = Http2ResponseDecoder().decode(reparsedContext, ByteBuf(encoded));
      expect(reparsed.isDone, isTrue);
      expect(reparsed.data?.status.code, 200);
      expect(reparsed.data?.body, body);
      expect(reparsed.data?.request?.requestId, reparsedRequest.requestId);
      expect(reparsed.data?.requestId, reparsedRequest.requestId);
      expect(reparsed.data?.trailers?.get('grpc-status'), '0');
      expect(request.response, same(decoded));
    });

    test('omits empty DATA when an empty-body response has trailers', () {
      final context = ChannelContext();
      _registerRequest(context, 1);
      final decoder = Http2ResponseDecoder();
      final hpack = HPackEncoder();

      final response = decoder
          .decode(
            context,
            ByteBuf([
              ..._headers(hpack, 1, [Header.ascii(':status', '200')], flags: FrameHeader.flagsEndHeaders),
              ..._headers(hpack, 1, [Header.ascii('grpc-status', '0')]),
            ]),
          )
          .data!;

      final frames = _splitFrames(decoder.encode(context, response));
      expect(frames.map((f) => f.type), [FrameType.headers, FrameType.headers]);
      expect(frames[0].flags & FrameHeader.flagsEndStream, 0);
      expect(frames[1].flags & FrameHeader.flagsEndStream, FrameHeader.flagsEndStream);
    });

    test('decodes trailer block split across HEADERS and CONTINUATION', () {
      final context = ChannelContext();
      _registerRequest(context, 1);
      final decoder = Http2ResponseDecoder();
      final hpack = HPackEncoder();
      final trailerBlock = hpack.encode([
        Header.ascii('grpc-status', '2'),
        Header.ascii('grpc-message', 'deadline exceeded'),
        Header.ascii('grpc-status-details-bin', 'CAISB2RlYXRhaW5l'),
      ]);
      final split = trailerBlock.length ~/ 2;

      final result = decoder.decode(
        context,
        ByteBuf([
          ..._headers(hpack, 1, [Header.ascii(':status', '200')], flags: FrameHeader.flagsEndHeaders),
          ..._frame(FrameType.headers, FrameHeader.flagsEndStream, 1, trailerBlock.sublist(0, split)),
          ..._frame(FrameType.continuation, FrameHeader.flagsEndHeaders, 1, trailerBlock.sublist(split)),
        ]),
      );

      expect(result.isDone, isTrue);
      expect(result.data?.status.code, 200);
      expect(result.data?.trailers?.get('grpc-status'), '2');
      expect(result.data?.trailers?.get('grpc-message'), 'deadline exceeded');
    });
  });

  group('HTTP/2 request trailers', () {
    test('accumulates request body and trailers', () {
      final context = ChannelContext();
      final decoder = Http2RequestDecoder();
      final hpack = HPackEncoder();
      final body = [9, 8, 7, 6];

      final result = decoder.decode(
        context,
        ByteBuf([
          ..._headers(hpack, 1, [
            Header.ascii(':method', 'POST'),
            Header.ascii(':scheme', 'https'),
            Header.ascii(':authority', 'grpc.biliapi.net'),
            Header.ascii(':path', '/bilibili.app.viewunite.v1.View/View'),
            Header.ascii('te', 'trailers'),
          ], flags: FrameHeader.flagsEndHeaders),
          ..._frame(FrameType.data, 0, 1, body),
          ..._headers(hpack, 1, [Header.ascii('grpc-status', '0')]),
        ]),
      );

      expect(result.isDone, isTrue);
      expect(result.data?.method, HttpMethod.post);
      expect(result.data?.body, body);
      expect(result.data?.trailers?.get('grpc-status'), '0');
    });

    test('encodes only trailers after a streaming upload already sent its HEADERS', () {
      final context = ChannelContext();
      final decoder = Http2RequestDecoder();
      final hpack = HPackEncoder();

      final initial = decoder.decode(
        context,
        ByteBuf([
          ..._headers(hpack, 1, [
            Header.ascii(':method', 'POST'),
            Header.ascii(':scheme', 'https'),
            Header.ascii(':authority', 'example.test'),
            Header.ascii(':path', '/upload'),
            Header.ascii('content-length', '${Http2Codec.largeBodyThreshold + 1}'),
          ], flags: FrameHeader.flagsEndHeaders),
        ]),
      );
      expect(initial.data?.streamingBody, isTrue);

      final data = decoder.decode(context, ByteBuf(_frame(FrameType.data, 0, 1, [1, 2, 3])));
      expect(data.data, isNull);

      final trailers = decoder.decode(
        context,
        ByteBuf(_headers(hpack, 1, [Header.ascii('x-request-trailer', 'done')])),
      );
      expect(trailers.isDone, isTrue);
      expect(trailers.data?.encodeTrailersOnly, isTrue);
      expect(trailers.data?.trailers?.get('x-request-trailer'), 'done');

      final encoded = Http2RequestDecoder().encode(context, trailers.data!);
      final frames = _splitFrames(encoded);
      expect(frames, hasLength(1));
      expect(frames.single.type, FrameType.headers);
      expect(frames.single.flags & FrameHeader.flagsEndStream, FrameHeader.flagsEndStream);
    });

    test('does not mistake initial HEADERS split by CONTINUATION for trailers', () {
      final context = ChannelContext();
      final decoder = Http2RequestDecoder();
      final hpack = HPackEncoder();
      final block = hpack.encode([
        Header.ascii(':method', 'GET'),
        Header.ascii(':scheme', 'https'),
        Header.ascii(':authority', 'example.test'),
        Header.ascii(':path', '/resource'),
      ]);
      final split = block.length ~/ 2;

      final result = decoder.decode(
        context,
        ByteBuf([
          ..._frame(FrameType.headers, FrameHeader.flagsEndStream, 1, block.sublist(0, split)),
          ..._frame(FrameType.continuation, FrameHeader.flagsEndHeaders, 1, block.sublist(split)),
        ]),
      );

      expect(result.isDone, isTrue);
      expect(result.data?.uri, '/resource');
      expect(result.data?.headers.get(':method'), isNull);
      expect(result.data?.trailers, isNull);
    });
  });
}
