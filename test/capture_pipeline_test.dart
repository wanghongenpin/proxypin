// End-to-end capture tests: a real ProxyServer on an ephemeral port, real local origin servers,
// and an EventListener recording exactly what the proxy captured.
//
// HTTP, HTTPS (TLS interception), HTTPS with interception disabled, WebSocket (ws://) and
// WebSocket over TLS (wss://) are tested separately so a failure points at one pipeline.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:device_info_plus/src/device_info_plus_linux.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/listener.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/websocket.dart';

class _Capture extends EventListener {
  final requests = <HttpRequest>[];
  final responses = <HttpResponse>[];
  final frames = <WebSocketFrame>[];

  @override
  void onRequest(Channel channel, HttpRequest request) => requests.add(request);

  @override
  void onResponse(ChannelContext channelContext, HttpResponse response) => responses.add(response);

  @override
  void onMessage(Channel channel, HttpMessage message, WebSocketFrame frame) => frames.add(frame);

  HttpRequest? requestWithPath(String path) {
    for (final r in requests) {
      if (r.requestUrl.contains(path)) return r;
    }
    return null;
  }

  HttpResponse? responseWithPath(String path) {
    for (final r in responses) {
      if ((r.requestUrl ?? '').contains(path)) return r;
    }
    return null;
  }
}

class _RealHttpOverrides extends HttpOverrides {}

Future<void> _waitFor(bool Function() condition, {Duration timeout = const Duration(seconds: 10), String? what}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for ${what ?? 'condition'}');
    await Future.delayed(const Duration(milliseconds: 50));
  }
}

bool _has(String binary) {
  try {
    return Process.runSync('which', [binary]).exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Unmasked server-to-client frame (payload < 126 bytes).
List<int> _serverFrame(int firstByte, List<int> payload) => [firstByte, payload.length, ...payload];

/// Masked client-to-server text frame (payload < 126 bytes).
List<int> _clientText(String text) {
  final payload = utf8.encode(text);
  const key = [1, 2, 3, 4];
  return [0x81, 0x80 | payload.length, ...key, for (var i = 0; i < payload.length; i++) payload[i] ^ key[i % 4]];
}

const _jsonText = '{"rid":"r-1","uid":"u-1"}';
// RFC 7692 section 7.2.3.1: "Hello" compressed with permessage-deflate (trailing 00 00 ff ff removed).
const _deflatedHello = [0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00];

// The server answers with a mixed-case "Upgrade: WebSocket" token on purpose.
const _handshakeResponse = 'HTTP/1.1 101 Switching Protocols\r\n'
    'Upgrade: WebSocket\r\n'
    'Connection: Upgrade\r\n'
    'Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n';

/// Minimal raw WebSocket origin. When [coalesce] is true the 101 response and the first frames are
/// written in a single TCP write (a server sending a welcome message immediately after the handshake).
void _serveWebSocket(Stream<Socket> sockets, {bool coalesce = false, List<List<int>>? receivedFromClient}) {
  sockets.listen((socket) {
    final request = <int>[];
    var upgraded = false;
    socket.listen((data) async {
      if (!upgraded) {
        request.addAll(data);
        if (!latin1.decode(request).contains('\r\n\r\n')) return;
        upgraded = true;
        final frames = [..._serverFrame(0x81, utf8.encode(_jsonText)), ..._serverFrame(0xC1, _deflatedHello)];
        if (coalesce) {
          socket.add([...utf8.encode(_handshakeResponse), ...frames]);
        } else {
          socket.add(utf8.encode(_handshakeResponse));
          await socket.flush();
          await Future.delayed(const Duration(milliseconds: 200));
          socket.add(frames);
        }
        await socket.flush();
      } else {
        receivedFromClient?.add(data);
      }
    }, onError: (_) {}, onDone: () => socket.destroy());
  }, onError: (_) {});
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory dir;
  late ProxyServer proxy;
  late _Capture capture;
  late SecurityContext originTls;
  late int proxyPort;

  setUpAll(() async {
    if (Platform.isLinux) {
      DeviceInfoPlusLinuxPlugin.registerWith();
    }
    dir = await Directory.systemTemp.createTemp('capture_pipeline');
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (call) async => dir.path);

    if (_has('openssl')) {
      final generated = await Process.run('openssl', [
        'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
        '-keyout', '${dir.path}/key.pem', '-out', '${dir.path}/cert.pem',
        '-days', '1', '-subj', '/CN=localhost',
      ]);
      expect(generated.exitCode, 0, reason: generated.stderr.toString());
      originTls = SecurityContext()
        ..useCertificateChain('${dir.path}/cert.pem')
        ..usePrivateKey('${dir.path}/key.pem');
    }

    final config = Configuration.fromJson({
      'port': 0, // ephemeral port: no clashes with other test files running in parallel
      'enableSsl': true,
      'enableSystemProxy': false,
      'enabledHttp2': false,
    });
    proxy = ProxyServer(config);
    capture = _Capture();
    proxy.addListener(capture);
    await proxy.start();
    proxyPort = proxy.server!.serverSocket.port;
  });

  tearDownAll(() async {
    await proxy.stop();
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    await dir.delete(recursive: true);
  });

  HttpClient newClient() {
    final client = HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RealHttpOverrides());
    client.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort';
    client.badCertificateCallback = (certificate, host, port) => true;
    return client;
  }

  group('HTTP capture', () {
    test('plain HTTP request and response are captured with headers and body', () async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((req) {
        req.response
          ..headers.contentType = ContentType.json
          ..write('{"ok":true}');
        req.response.close();
      });
      final client = newClient();
      try {
        final request = await client.getUrl(Uri.parse('http://127.0.0.1:${origin.port}/http-capture?x=1'));
        request.headers.set('X-Test', 'abc');
        final response = await request.close();
        expect(response.statusCode, 200);
        expect(await response.transform(utf8.decoder).join(), '{"ok":true}');

        await _waitFor(() => capture.responseWithPath('/http-capture') != null, what: 'captured HTTP response');
        final captured = capture.requestWithPath('/http-capture')!;
        expect(captured.method, HttpMethod.get);
        expect(captured.requestUrl, startsWith('http://127.0.0.1:${origin.port}/http-capture'));
        expect(captured.headers.get('X-Test'), 'abc');
        final capturedResponse = capture.responseWithPath('/http-capture')!;
        expect(capturedResponse.status.code, 200);
        expect(utf8.decode(capturedResponse.body!), '{"ok":true}');
      } finally {
        client.close(force: true);
        await origin.close(force: true);
      }
    });
  });

  group('HTTPS capture', () {
    test('TLS interception decodes the HTTPS request and response', () async {
      final origin = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, originTls);
      origin.listen((req) {
        req.response.write('secure-ok');
        req.response.close();
      });
      final client = newClient();
      try {
        final request = await client.getUrl(Uri.parse('https://localhost:${origin.port}/https-capture'));
        final response = await request.close();
        expect(response.statusCode, 200);
        expect(await response.transform(utf8.decoder).join(), 'secure-ok');

        await _waitFor(() => capture.responseWithPath('/https-capture') != null, what: 'captured HTTPS response');
        final captured = capture.requestWithPath('/https-capture')!;
        expect(captured.requestUrl, startsWith('https://'));
        expect(utf8.decode(capture.responseWithPath('/https-capture')!.body!), 'secure-ok');
      } finally {
        client.close(force: true);
        await origin.close(force: true);
      }
    }, skip: _has('openssl') ? false : 'needs openssl');

    test('with HTTPS interception disabled the tunnel works but nothing is decoded', () async {
      final origin = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, originTls);
      origin.listen((req) {
        req.response.write('relay-ok');
        req.response.close();
      });
      proxy.enableSsl = false;
      final client = newClient();
      try {
        final request = await client.getUrl(Uri.parse('https://localhost:${origin.port}/relay-only'));
        final response = await request.close();
        expect(response.statusCode, 200);
        expect(await response.transform(utf8.decoder).join(), 'relay-ok');
        await Future.delayed(const Duration(milliseconds: 500));
        expect(capture.requestWithPath('/relay-only'), isNull, reason: 'encrypted traffic must not be reported as decoded');
      } finally {
        proxy.enableSsl = true;
        client.close(force: true);
        await origin.close(force: true);
      }
    }, skip: _has('openssl') ? false : 'needs openssl');
  });

  group('WebSocket capture', () {
    Future<Socket> connectViaProxy(int originPort, String path) async {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, proxyPort);
      socket.add(utf8.encode('GET http://127.0.0.1:$originPort$path HTTP/1.1\r\n'
          'Host: 127.0.0.1:$originPort\r\n'
          'Upgrade: WebSocket\r\n' // mixed-case token on purpose
          'Connection: Upgrade\r\n'
          'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
          'Sec-WebSocket-Version: 13\r\n\r\n'));
      await socket.flush();
      return socket;
    }

    void expectFrames(String path, {required bool clientFrame}) {
      final frames = capture.frames;
      final texts = frames.where((f) => f.isText && !f.isFromClient).map((f) => f.payloadDataAsString).toList();
      expect(texts, contains(_jsonText), reason: 'plain server text frame; frames=${frames.length}');
      expect(texts, contains('Hello'), reason: 'permessage-deflate (RSV1) frame must be inflated');
      if (clientFrame) {
        expect(frames.where((f) => f.isFromClient).map((f) => f.payloadDataAsString), contains('{"ping":1}'));
      }
      final upgradeResponse = capture.responseWithPath(path)!;
      expect(upgradeResponse.status.code, 101);
      expect(upgradeResponse.isWebSocket, isTrue);
    }

    test('ws:// upgrade with mixed-case Upgrade header: handshake and frames in both directions are captured', () async {
      capture.frames.clear();
      final received = <List<int>>[];
      final origin = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _serveWebSocket(origin, receivedFromClient: received);
      final socket = await connectViaProxy(origin.port, '/ws-plain');
      socket.listen((_) {}, onError: (_) {});
      try {
        await _waitFor(() => capture.frames.where((f) => !f.isFromClient).length >= 2, what: 'server frames');
        socket.add(_clientText('{"ping":1}'));
        await socket.flush();
        await _waitFor(() => capture.frames.any((f) => f.isFromClient), what: 'client frame');
        expectFrames('/ws-plain', clientFrame: true);
        expect(capture.requestWithPath('/ws-plain')!.headers.get('Upgrade'), 'WebSocket');
      } finally {
        socket.destroy();
        await origin.close();
      }
    });

    test('frames sent in the same TCP segment as the 101 response are not lost', () async {
      capture.frames.clear();
      final origin = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _serveWebSocket(origin, coalesce: true);
      final socket = await connectViaProxy(origin.port, '/ws-coalesced');
      socket.listen((_) {}, onError: (_) {});
      try {
        await _waitFor(() => capture.frames.where((f) => !f.isFromClient).length >= 2,
            what: 'server frames coalesced with the 101 response');
        expectFrames('/ws-coalesced', clientFrame: false);
      } finally {
        socket.destroy();
        await origin.close();
      }
    });

    test('wss:// through TLS interception: upgrade and frames are captured decrypted', () async {
      capture.frames.clear();
      final origin = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, originTls);
      _serveWebSocket(origin);
      // openssl s_client performs CONNECT through the proxy and then the TLS handshake with the proxy's
      // intercepting certificate (verification is not enforced), then relays our stdin to the origin.
      final client = await Process.start('openssl', [
        's_client', '-quiet', '-connect', 'localhost:${origin.port}', '-proxy', '127.0.0.1:$proxyPort',
      ]);
      client.stdout.listen((_) {});
      client.stderr.listen((_) {});
      try {
        client.stdin.add(utf8.encode('GET /wss-capture HTTP/1.1\r\n'
            'Host: localhost:${origin.port}\r\n'
            'Upgrade: websocket\r\n'
            'Connection: Upgrade\r\n'
            'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
            'Sec-WebSocket-Version: 13\r\n\r\n'));
        await client.stdin.flush();
        await _waitFor(() => capture.frames.where((f) => !f.isFromClient).length >= 2,
            what: 'decrypted wss server frames');
        expectFrames('/wss-capture', clientFrame: false);
        expect(capture.requestWithPath('/wss-capture')!.requestUrl, startsWith('wss://'));
      } finally {
        client.kill();
        await origin.close();
      }
    }, skip: _has('openssl') ? false : 'needs openssl');
  });
}
