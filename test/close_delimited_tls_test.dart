import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Dart 实现只用于 Linux 测试，其它平台使用真实 MethodChannel 返回值。
// ignore: implementation_imports
import 'package:device_info_plus/src/device_info_plus_linux.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/components/interceptor.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/codec.dart';

void main() {
  const int proxyPort = 19097;
  const String body = '<html>hello-close-delimited-over-tls-0123456789</html>';
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory dir;
  late ProxyServer proxy;
  late SecurityContext originContext;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    if (Platform.isLinux) {
      DeviceInfoPlusLinuxPlugin.registerWith();
    } else {
      messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), (call) async {
        if (Platform.isWindows) {
          return {'computerName': 'test', 'numberOfCores': 1, 'systemMemoryInMegabytes': 1024, 'deviceId': 'test'};
        }
        return {
          'computerName': 'test',
          'hostName': 'test',
          'arch': 'test',
          'model': 'test',
          'modelName': 'test',
          'kernelVersion': 'test',
          'osRelease': 'test',
          'majorVersion': 1,
          'minorVersion': 0,
          'patchVersion': 0,
          'activeCPUs': 1,
          'memorySize': 1024,
          'cpuFrequency': 1,
          'systemGUID': 'test',
        };
      });
    }

    dir = await Directory.systemTemp.createTemp('close_delimited_tls');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    var generated = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-keyout',
      '${dir.path}/key.pem',
      '-out',
      '${dir.path}/cert.pem',
      '-days',
      '1',
      '-subj',
      '/CN=localhost',
    ]);
    expect(generated.exitCode, 0, reason: generated.stderr.toString());
    originContext = SecurityContext()
      ..useCertificateChain('${dir.path}/cert.pem')
      ..usePrivateKey('${dir.path}/key.pem');

    final config = Configuration.fromJson({
      'port': proxyPort,
      'enableSsl': true,
      'enableSystemProxy': false,
      'enabledHttp2': false,
    });
    proxy = ProxyServer(config);
    await proxy.start();
    proxy.server!.initChannel((channel) {
      final dispatcher = channel.dispatcher;
      dispatcher.handle(
        HttpRequestCodec(),
        HttpResponseCodec(),
        HttpProxyChannelHandler(interceptors: [_RewriteBodyInterceptor()]),
      );
    });
  });

  tearDownAll(() async {
    await proxy.stop();
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), null);
    await dir.delete(recursive: true);
  });

  test('close-delimited HTTPS response has a bounded wait instead of hanging forever', () async {
    final origin = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, originContext);
    origin.listen((socket) {
      var request = <int>[];
      socket.listen(
        (data) async {
          request.addAll(data);
          if (!latin1.decode(request).contains('\r\n\r\n')) return;
          try {
            socket.add(utf8.encode('HTTP/1.0 200 OK\r\nContent-Type: text/html\r\n\r\n$body'));
            await socket.flush();
            // 等待代理先结束连接，不主动发送 TCP FIN，复现双方互等。
          } catch (_) {}
        },
        onError: (_) {},
        onDone: () => socket.close().ignore(),
      );
    }, onError: (_) {});

    try {
      final stopwatch = Stopwatch()..start();
      final text = await _httpsGet(origin.port, const Duration(seconds: 40));
      expect(stopwatch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 25)));
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 40)));
      expect(text, 'intercepted:$body');
    } finally {
      await origin.close();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('TLS pause longer than 500ms does not truncate close-delimited body', () async {
    final origin = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, originContext);
    origin.listen((socket) {
      var request = <int>[];
      socket.listen((data) async {
        request.addAll(data);
        if (!latin1.decode(request).contains('\r\n\r\n')) return;
        try {
          socket.add(utf8.encode('HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nfirst-'));
          await socket.flush();
          await Future.delayed(const Duration(milliseconds: 700));
          socket.add(utf8.encode('second'));
          await socket.flush();
          await socket.close();
        } catch (_) {}
      }, onError: (_) {});
    }, onError: (_) {});

    try {
      expect(await _httpsGet(origin.port, const Duration(seconds: 5)), 'intercepted:first-second');
    } finally {
      await origin.close();
    }
  });

  test(
    'real OpenSSL close-delimited response passes through proxy within total timeout',
    () async {
      final portProbe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final originPort = portProbe.port;
      await portProbe.close();
      final server = await Process.start('openssl', [
        's_server',
        '-accept',
        '$originPort',
        '-cert',
        '${dir.path}/cert.pem',
        '-key',
        '${dir.path}/key.pem',
        '-www',
        '-quiet',
      ]);
      try {
        for (var i = 0; i < 50; i++) {
          if (await _canConnect(originPort)) break;
          await Future.delayed(const Duration(milliseconds: 100));
        }
        final stopwatch = Stopwatch()..start();
        final curl = await Process.run('curl', [
          '-sk',
          '--noproxy',
          '',
          '--max-time',
          '40',
          '-x',
          'http://127.0.0.1:$proxyPort',
          'https://localhost:$originPort/x',
        ]);
        expect(curl.exitCode, 0, reason: 'after ${stopwatch.elapsed}: ${curl.stderr}');
        expect(curl.stdout.toString(), contains('Ciphers supported in s_server binary'));
        expect(stopwatch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 25)));
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 40)));
      } finally {
        server.kill();
      }
    },
    skip: _has('curl') && _has('openssl') ? false : 'needs curl and openssl',
    timeout: const Timeout(Duration(seconds: 50)),
  );
}

Future<String> _httpsGet(int port, Duration timeout) async {
  final client = HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RealHttpOverrides());
  client.findProxy = (_) => 'PROXY 127.0.0.1:19097';
  client.badCertificateCallback = (certificate, host, port) => true;
  try {
    final request = await client.getUrl(Uri.parse('https://localhost:$port/x'));
    final response = await request.close().timeout(timeout);
    expect(response.statusCode, 200);
    return await response.transform(utf8.decoder).join().timeout(timeout);
  } finally {
    client.close(force: true);
  }
}

class _RealHttpOverrides extends HttpOverrides {}

class _RewriteBodyInterceptor extends Interceptor {
  @override
  Future<HttpResponse?> onResponse(HttpRequest request, HttpResponse response) async {
    response.body = utf8.encode('intercepted:${utf8.decode(response.body!)}');
    return response;
  }
}

Future<bool> _canConnect(int port) async {
  try {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(milliseconds: 100));
    await socket.close();
    return true;
  } catch (_) {
    return false;
  }
}

bool _has(String binary) {
  try {
    return Process.runSync(Platform.isWindows ? 'where' : 'which', [binary]).exitCode == 0;
  } catch (_) {
    return false;
  }
}
