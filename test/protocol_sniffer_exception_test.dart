import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/listener.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/channel/channel_dispatcher.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/mqtt/protocol_sniffer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('protocol sniffer forwards handshake errors to the HTTP event listener', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final client = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    final peer = await server.first;
    final channel = Channel(peer);
    final listener = _RecordingListener();
    final context = ChannelContext()
      ..host = HostAndPort.host('broadcast.chat.bilibili.com', 443)
      ..clientChannel = channel
      ..listener = listener;
    final httpHandler = HttpProxyChannelHandler(listener: listener, interceptors: []);
    final sniffer = ProtocolSniffer(
      context.host!,
      context.host!.domain,
      HttpRequestCodec(),
      HttpResponseCodec(),
      httpHandler,
    );
    channel.dispatcher.channelHandle(RawCodec(), sniffer);

    try {
      channel.dispatcher.exceptionCaught(
        context,
        channel,
        const HandshakeException('Connection terminated during handshake'),
      );

      expect(listener.requests, hasLength(1));
      expect(listener.requests.single.method, HttpMethod.connect);
      expect(listener.responses, hasLength(1));
      expect(listener.responses.single.status.code, -2);
      expect(listener.responses.single.request, same(listener.requests.single));
    } finally {
      client.destroy();
      peer.destroy();
      await server.close();
    }
  });
}

class _RecordingListener extends EventListener {
  final requests = <HttpRequest>[];
  final responses = <HttpResponse>[];

  @override
  void onRequest(Channel channel, HttpRequest request) {
    requests.add(request);
  }

  @override
  void onResponse(ChannelContext channelContext, HttpResponse response) {
    responses.add(response);
  }
}
