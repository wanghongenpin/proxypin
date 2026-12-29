import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/codec.dart';

class _SplitTlsRelay {
  final ServerSocket _server;
  final List<Socket> _sockets = [];

  _SplitTlsRelay._(this._server);

  static Future<_SplitTlsRelay> start(int proxyPort, {required int splitAt, required Duration delay}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final relay = _SplitTlsRelay._(server);
    server.listen((client) async {
      relay._sockets.add(client);
      final upstream = await Socket.connect(InternetAddress.loopbackIPv4, proxyPort);
      relay._sockets.add(upstream);
      var split = false;

      client.listen(
        (data) {
          if (!split && data.isNotEmpty && data[0] == 0x16 && data.length > splitAt) {
            split = true;
            upstream.add(data.sublist(0, splitAt));
            Future.delayed(delay, () {
              if (!upstream.isClosed) upstream.add(data.sublist(splitAt));
            });
          } else {
            upstream.add(data);
          }
        },
        onError: (_) => upstream.destroy(),
        onDone: () => upstream.close(),
      );
      upstream.listen((data) => client.add(data), onError: (_) => client.destroy(), onDone: () => client.close());
    });
    return relay;
  }

  int get port => _server.port;

  Future<void> close() async {
    await _server.close();
    for (final socket in _sockets) {
      socket.destroy();
    }
  }
}

extension on Socket {
  bool get isClosed {
    try {
      remotePort;
      return false;
    } catch (_) {
      return true;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory work;
  late Server proxy;
  late SecurityContext originContext;
  late int proxyPort;
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUpAll(() async {
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), (call) async {
      return {'computerName': 'test', 'numberOfCores': 1, 'systemMemoryInMegabytes': 1024, 'deviceId': 'test'};
    });
    work = await Directory.systemTemp.createTemp('proxypin-tls-fragment-');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => work.path,
    );

    final generated = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-keyout',
      '${work.path}/key.pem',
      '-out',
      '${work.path}/cert.pem',
      '-days',
      '1',
      '-subj',
      '/CN=localhost',
    ]);
    expect(generated.exitCode, 0, reason: generated.stderr.toString());
    originContext = SecurityContext()
      ..useCertificateChain('${work.path}/cert.pem')
      ..usePrivateKey('${work.path}/key.pem');
  });

  tearDownAll(() async {
    await proxy.stop();
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), null);
    await work.delete(recursive: true);
  });

  Future<void> runHttpsRequest({int? splitAt}) async {
    final rawOrigin = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final originPort = rawOrigin.port;
    proxy = Server(
      Configuration.fromJson({
        'enableSsl': true,
        'enableSocks5': false,
        'enableSystemProxy': false,
        'enabledHttp2': false,
        'emudhraChain': 'off',
      }),
    );
    proxy.initChannel((channel) {
      channel.dispatcher.channelHandle(HttpServerCodec(), HttpProxyChannelHandler(interceptors: []));
    });
    proxyPort = (await proxy.bind(0)).port;

    final originAccepted = Completer<Socket>();
    rawOrigin.listen((socket) {
      if (!originAccepted.isCompleted) originAccepted.complete(socket);
    });

    final relay = await _SplitTlsRelay.start(
      proxyPort,
      splitAt: splitAt ?? 1 << 20,
      delay: const Duration(milliseconds: 250),
    );
    Socket? client;
    SecureSocket? secureClient;
    try {
      // Keep the upstream TLS handshake pending while the remaining ClientHello
      // fragment reaches the proxy. A second ssl() call must not upgrade it twice.
      final originHandshake = originAccepted.future.then((socket) async {
        await Future.delayed(const Duration(milliseconds: 500));
        final secureOrigin = await SecureSocket.secureServer(socket, originContext);
        final request = <int>[];
        secureOrigin.listen((data) {
          request.addAll(data);
          if (ascii.decode(request, allowInvalid: true).contains('\r\n\r\n')) {
            secureOrigin.add(utf8.encode('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok'));
            secureOrigin.close();
          }
        }, onError: (_) {});
      });

      client = await Socket.connect(InternetAddress.loopbackIPv4, relay.port);
      final connectResponse = BytesBuilder();
      final connected = Completer<void>();
      final clientSubscription = client.listen(
        (data) {
          if (connected.isCompleted) return;
          connectResponse.add(data);
          final text = ascii.decode(connectResponse.toBytes(), allowInvalid: true);
          final headerEnd = text.indexOf('\r\n\r\n');
          if (headerEnd >= 0) {
            if (!text.startsWith('HTTP/1.1 200')) {
              connected.completeError(StateError('CONNECT failed: $text'));
            } else {
              connected.complete();
            }
          }
        },
        onError: (Object error, StackTrace trace) {
          if (!connected.isCompleted) connected.completeError(error, trace);
        },
      );
      client.add(utf8.encode('CONNECT localhost:$originPort HTTP/1.1\r\nHost: localhost:$originPort\r\n\r\n'));
      await connected.future.timeout(const Duration(seconds: 8));
      clientSubscription.pause();

      secureClient = await SecureSocket.secure(
        client,
        host: 'localhost',
        supportedProtocols: ['http/1.1'],
        onBadCertificate: (_) => true,
      ).timeout(const Duration(seconds: 8));
      secureClient.write('GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n');
      final response = await utf8.decodeStream(secureClient).timeout(const Duration(seconds: 8));

      expect(response, contains('200 OK'));
      expect(response, endsWith('ok'));
      await originHandshake.timeout(const Duration(seconds: 8));
    } finally {
      secureClient?.destroy();
      client?.destroy();
      await relay.close();
      await rawOrigin.close();
      await proxy.stop();
    }
  }

  test('single ClientHello chunk completes through the proxy', () async {
    await runHttpsRequest();
  }, timeout: const Timeout(Duration(seconds: 30)));

  for (final splitAt in [1, 5, 40]) {
    test('ClientHello fragmented at $splitAt bytes completes once', () async {
      await runHttpsRequest(splitAt: splitAt);
    }, timeout: const Timeout(Duration(seconds: 30)));
  }
}
