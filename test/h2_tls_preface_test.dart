import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/http/h2/hpack/hpack.dart';

const _preface = 'PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n';

List<int> _frame(int type, int flags, int stream, List<int> body) => [
  body.length >> 16,
  (body.length >> 8) & 255,
  body.length & 255,
  type,
  flags,
  (stream >> 24) & 127,
  (stream >> 16) & 255,
  (stream >> 8) & 255,
  stream & 255,
  ...body,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory work;
  late Server proxy;
  SecureServerSocket? origin;
  late SecurityContext originContext;
  late int proxyPort;
  late int originPort;
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final sockets = <Socket>[];

  setUpAll(() async {
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), (call) async {
      return {'computerName': 'test', 'numberOfCores': 1, 'systemMemoryInMegabytes': 1024, 'deviceId': 'test'};
    });
    work = await Directory.systemTemp.createTemp('proxypin-h2-tls-preface-');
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
      ..usePrivateKey('${work.path}/key.pem')
      ..setAlpnProtocols(['h2'], true);

    final config = Configuration.fromJson({
      'enableSsl': true,
      'enableSocks5': false,
      'enableSystemProxy': false,
      'enabledHttp2': true,
    });
    proxy = Server(config);
    proxy.initChannel((channel) {
      channel.dispatcher.channelHandle(HttpServerCodec(), HttpProxyChannelHandler(interceptors: []));
    });
    proxyPort = (await proxy.bind(0)).port;
  });

  tearDown(() async {
    await origin?.close();
    origin = null;
  });

  tearDownAll(() async {
    for (final socket in sockets) {
      socket.destroy();
    }
    await proxy.stop();
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), null);
    await work.delete(recursive: true);
  });

  test('transparent TLS h2 preserves the client preface before the first upstream HEADERS', () async {
    final firstBytes = Completer<List<int>>();
    final requestHeaders = Completer<Map<String, String>>();
    final clientResponseDone = Completer<void>();
    final upstreamErrors = <Object>[];

    final server = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, originContext);
    origin = server;
    originPort = server.port;
    server.listen((socket) {
      final prefix = <int>[];
      final frames = <int>[];
      final decoder = HPackDecoder();
      var prefaceChecked = false;

      socket.listen((incoming) {
        try {
          List<int> bytes = incoming;
          if (!prefaceChecked) {
            prefix.addAll(bytes);
            if (prefix.length < _preface.length) return;
            firstBytes.complete(prefix.sublist(0, _preface.length));
            expect(prefix.sublist(0, _preface.length), ascii.encode(_preface));
            prefaceChecked = true;
            bytes = prefix.sublist(_preface.length);
            socket.add(_frame(4, 0, 0, []));
          }

          frames.addAll(bytes);
          while (frames.length >= 9) {
            final length = (frames[0] << 16) | (frames[1] << 8) | frames[2];
            if (frames.length < length + 9) break;
            final type = frames[3];
            final flags = frames[4];
            final stream = ((frames[5] & 127) << 24) | (frames[6] << 16) | (frames[7] << 8) | frames[8];
            final payload = frames.sublist(9, length + 9);
            frames.removeRange(0, length + 9);

            if (type == 4 && flags == 0) socket.add(_frame(4, 1, 0, []));
            if (type == 1) {
              requestHeaders.complete({
                for (final header in decoder.decode(payload)) header.nameString: header.valueString,
              });
              socket.add(_frame(1, 4, stream, HPackEncoder().encode([Header.ascii(':status', '200')])));
              socket.add(_frame(0, 1, stream, utf8.encode('ok')));
            }
          }
        } catch (error) {
          upstreamErrors.add(error);
        }
      }, onError: upstreamErrors.add);
    }, onError: upstreamErrors.add);

    final raw = await Socket.connect(InternetAddress.loopbackIPv4, proxyPort);
    sockets.add(raw);
    final secure = await SecureSocket.secure(
      raw,
      host: 'localhost',
      supportedProtocols: ['h2'],
      onBadCertificate: (_) => true,
    );
    sockets.add(secure);

    final frames = <int>[];
    final responseBody = <int>[];
    secure.listen((data) {
      frames.addAll(data);
      while (frames.length >= 9) {
        final length = (frames[0] << 16) | (frames[1] << 8) | frames[2];
        if (frames.length < length + 9) break;
        final type = frames[3];
        final flags = frames[4];
        final stream = ((frames[5] & 127) << 24) | (frames[6] << 16) | (frames[7] << 8) | frames[8];
        final payload = frames.sublist(9, length + 9);
        frames.removeRange(0, length + 9);
        if (type == 4 && flags == 0) secure.add(_frame(4, 1, 0, []));
        if (type == 0 && stream == 1) responseBody.addAll(payload);
        if ((type == 0 || type == 1) && stream == 1 && (flags & 1) != 0 && !clientResponseDone.isCompleted) {
          clientResponseDone.complete();
        }
      }
    });

    secure.add(ascii.encode(_preface));
    secure.add(_frame(4, 0, 0, []));
    secure.add(
      _frame(
        1,
        5,
        1,
        HPackEncoder().encode([
          Header.ascii(':method', 'GET'),
          Header.ascii(':scheme', 'https'),
          Header.ascii(':authority', 'localhost:$originPort'),
          Header.ascii(':path', '/preface'),
        ]),
      ),
    );
    await secure.flush();

    expect(await firstBytes.future.timeout(const Duration(seconds: 5)), ascii.encode(_preface));
    await requestHeaders.future.timeout(const Duration(seconds: 5));
    await clientResponseDone.future.timeout(const Duration(seconds: 5));
    expect(utf8.decode(responseBody), 'ok');
    expect(upstreamErrors, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 25)));
}
