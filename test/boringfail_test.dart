import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/util/cert/boringfail.dart';
import 'package:proxypin/network/util/cert/x509.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/network/util/crypto.dart';
import 'package:proxypin/network/util/file_read.dart';

class _Tlv {
  final int tag;
  final int contentStart;
  final int length;

  _Tlv(this.tag, this.contentStart, this.length);

  int get end => contentStart + length;
}

_Tlv _readTlv(Uint8List data, int offset) {
  var tag = data[offset];
  var pos = offset + 1;
  var length = data[pos++];
  if ((length & 0x80) != 0) {
    var count = length & 0x7f;
    length = 0;
    for (var i = 0; i < count; i++) {
      length = (length << 8) | data[pos++];
    }
  }
  return _Tlv(tag, pos, length);
}

List<_Tlv> _children(Uint8List data, int start, int end) {
  var result = <_Tlv>[];
  var pos = start;
  while (pos < end) {
    var item = _readTlv(data, pos);
    result.add(item);
    pos = item.end;
  }
  return result;
}

({int serialLength, bool hasOnlyEmptyExtensions}) _inspectLeaf(String pem) {
  var der = CryptoUtils.getBytesFromPEMString(pem);
  var top = _readTlv(der, 0);
  var topKids = _children(der, top.contentStart, top.end);
  var tbs = topKids.first;
  var kids = _children(der, tbs.contentStart, tbs.end);
  var serialIndex = kids.first.tag == 0xA0 ? 1 : 0;
  var serialLength = kids[serialIndex].length;
  var extensions = kids.where((k) => k.tag == 0xA3).toList();
  var emptyExtensions =
      extensions.length == 1 &&
      extensions.single.length == 2 &&
      der[extensions.single.contentStart] == 0x30 &&
      der[extensions.single.contentStart + 1] == 0x00;
  return (serialLength: serialLength, hasOnlyEmptyExtensions: emptyExtensions);
}

/// 发送 CONNECT 后读取 200，再用最小 TLS ClientHello 读取服务端证书链。
Future<List<Uint8List>> _fetchProxiedCertificates(int proxyPort, String host, int port) async {
  var socket = await Socket.connect(InternetAddress.loopbackIPv4, proxyPort);
  var connectResponse = Completer<void>();
  var certificateResponse = Completer<List<Uint8List>>();
  var buffer = <int>[];
  var connected = false;

  void fail(Object error, [StackTrace? stackTrace]) {
    if (!connectResponse.isCompleted) connectResponse.completeError(error, stackTrace);
    if (!certificateResponse.isCompleted) certificateResponse.completeError(error, stackTrace);
  }

  late StreamSubscription<List<int>> subscription;
  subscription = socket.listen(
    (data) {
      try {
        buffer.addAll(data);
        if (!connected) {
          var headerEnd = _indexOfBytes(buffer, ascii.encode('\r\n\r\n'));
          if (headerEnd < 0) return;
          var status = ascii.decode(buffer.sublist(0, headerEnd));
          if (!status.contains(' 200 ')) {
            throw StateError('CONNECT failed: $status');
          }
          buffer.removeRange(0, headerEnd + 4);
          connected = true;
          connectResponse.complete();
        }

        var certificates = _readCertificateMessage(buffer);
        if (certificates != null && !certificateResponse.isCompleted) {
          certificateResponse.complete(certificates);
        }
      } catch (e, t) {
        fail(e, t);
      }
    },
    onError: fail,
    onDone: () => fail(const SocketException('proxy closed before TLS certificate')),
    cancelOnError: true,
  );

  try {
    socket.write('CONNECT $host:$port HTTP/1.1\r\nHost: $host:$port\r\n\r\n');
    await socket.flush();
    await connectResponse.future.timeout(const Duration(seconds: 5));

    socket.add(BoringfailCert.buildClientHello(host, includeSni: false));
    await socket.flush();
    return await certificateResponse.future.timeout(const Duration(seconds: 15));
  } finally {
    await subscription.cancel();
    socket.destroy();
  }
}

int _indexOfBytes(List<int> data, List<int> pattern) {
  for (var i = 0; i <= data.length - pattern.length; i++) {
    var matches = true;
    for (var j = 0; j < pattern.length; j++) {
      if (data[i + j] != pattern[j]) {
        matches = false;
        break;
      }
    }
    if (matches) return i;
  }
  return -1;
}

/// 从 TLS 记录中查找明文 Certificate(11) 消息；数据不足时返回 null。
List<Uint8List>? _readCertificateMessage(List<int> bytes) {
  var offset = 0;
  var handshake = <int>[];
  while (offset + 5 <= bytes.length) {
    if (bytes[offset] != 0x16) {
      throw const FormatException('expected a TLS handshake record');
    }
    var recordLength = (bytes[offset + 3] << 8) | bytes[offset + 4];
    if (bytes.length < offset + 5 + recordLength) break;
    if (bytes[offset] == 0x16) {
      handshake.addAll(bytes.sublist(offset + 5, offset + 5 + recordLength));
    }
    offset += 5 + recordLength;
  }

  var pos = 0;
  while (pos + 4 <= handshake.length) {
    var type = handshake[pos];
    var length = (handshake[pos + 1] << 16) | (handshake[pos + 2] << 8) | handshake[pos + 3];
    if (pos + 4 + length > handshake.length) return null;
    if (type == 11) {
      var body = handshake.sublist(pos + 4, pos + 4 + length);
      var listLength = (body[0] << 16) | (body[1] << 8) | body[2];
      var certPos = 3;
      var end = 3 + listLength;
      var certs = <Uint8List>[];
      while (certPos < end) {
        var certLength = (body[certPos] << 16) | (body[certPos + 1] << 8) | body[certPos + 2];
        certPos += 3;
        certs.add(Uint8List.fromList(body.sublist(certPos, certPos + certLength)));
        certPos += certLength;
      }
      return certs;
    }
    pos += 4 + length;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory certDir;
  late String originCert;
  late String originKey;

  setUpAll(() async {
    certDir = await Directory.systemTemp.createTemp('proxypin-boringfail-cert-');
    originCert = '${certDir.path}/cert.pem';
    originKey = '${certDir.path}/key.pem';
    var generated = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-keyout',
      originKey,
      '-out',
      originCert,
      '-days',
      '1',
      '-subj',
      '/CN=127.0.0.1',
    ]);
    expect(generated.exitCode, 0, reason: generated.stderr.toString());
  });

  tearDownAll(() async {
    await certDir.delete(recursive: true);
  });

  test('malformed leaf is accepted by Dart BoringSSL with Apple-rejected fields', () {
    var keys = CryptoUtils.generateRSAKeyPair();
    var publicKey = keys.publicKey as RSAPublicKey;
    var privateKey = keys.privateKey as RSAPrivateKey;
    var template = X509Utils.x509CertificateFromPem(File('assets/certs/ca.crt').readAsStringSync());

    var pem = BoringfailCert.buildMalformedLeafPem(
      ' Example.COM. ',
      template: template,
      publicKey: publicKey,
      privateKey: privateKey,
    );
    var info = _inspectLeaf(pem);
    expect(info.serialLength, BoringfailCert.malformedSerialLength);
    expect(info.hasOnlyEmptyExtensions, isTrue);

    // Flutter's BoringSSL must still load the leaf and matching private key.
    var context = SecurityContext(withTrustedRoots: true);
    expect(() => context.useCertificateChainBytes(pem.codeUnits), returnsNormally);
    expect(
      () => context.usePrivateKeyBytes(CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privateKey).codeUnits),
      returnsNormally,
    );

    expect(
      () => BoringfailCert.buildMalformedLeafPem(' ', template: template, publicKey: publicKey, privateKey: privateKey),
      throwsArgumentError,
    );
  });

  test('fetchGenuineChainPem reads the server certificate chain from TLS', () async {
    var serverContext = SecurityContext(withTrustedRoots: true)
      ..useCertificateChain(originCert)
      ..usePrivateKey(originKey);
    var server = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, serverContext);
    addTearDown(server.close);
    server.listen((socket) {
      socket.listen((_) {}, onError: (_) {});
    }, onError: (_) {});

    var chainPem = await BoringfailCert.fetchGenuineChainPem(
      '127.0.0.1',
      port: server.port,
      timeout: const Duration(seconds: 5),
    );
    var certs = RegExp(r'-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----')
        .allMatches(chainPem)
        .map((m) => m.group(0)!)
        .toList();
    expect(certs, isNotEmpty);
    expect(
      CryptoUtils.getBytesFromPEMString(certs.first),
      CryptoUtils.getBytesFromPEMString(File(originCert).readAsStringSync()),
    );
  });

  test('configuration enables, disables and persists boringfail', () {
    var config = Configuration.fromJson({});
    expect(config.boringfail, isFalse);
    config.boringfail = true;
    expect(config.toJson()['boringfail'], isTrue);
    expect(Configuration.fromJson(config.toJson()).boringfail, isTrue);
    expect(Configuration.fromJson({'boringfail': 'yes'}).boringfail, isFalse);
  });

  test('boringfail TLS context serves malformed leaf followed by genuine chain', () async {
    var previousHome = FileRead.userHome;
    var work = await Directory.systemTemp.createTemp('proxypin-boringfail-');
    FileRead.userHome = work.path;
    addTearDown(() async {
      FileRead.userHome = previousHome;
      CertificateManager.cleanCache();
      await work.delete(recursive: true);
    });

    // Test binding for path_provider used by CertificateManager.
    const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProviderChannel,
      (call) async => work.path,
    );

    var originContext = SecurityContext(withTrustedRoots: true)
      ..useCertificateChain(originCert)
      ..usePrivateKey(originKey);
    var origin = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, originContext);
    addTearDown(origin.close);
    origin.listen((socket) {
      socket.listen((_) {
        try {
          socket.add(utf8.encode('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok'));
        } catch (_) {}
      }, onError: (_) {});
    }, onError: (_) {});

    var config = Configuration.fromJson({
      'enableSsl': true,
      'enableSocks5': false,
      'enableSystemProxy': false,
      'enabledHttp2': false,
      'boringfail': true,
    });
    var proxy = Server(config);
    proxy.initChannel((channel) {
      channel.dispatcher.handle(
        HttpRequestCodec(),
        HttpResponseCodec(),
        HttpProxyChannelHandler(interceptors: const []),
      );
    });
    var proxyPort = (await proxy.bind(0)).port;
    addTearDown(proxy.stop);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        pathProviderChannel,
        null,
      ),
    );

    var certificates = await _fetchProxiedCertificates(proxyPort, '127.0.0.1', origin.port);
    expect(
      certificates.length,
      greaterThanOrEqualTo(2),
      reason: 'malformed leaf must be followed by the genuine upstream chain',
    );

    var leafPem = BoringfailCert.derToPem(certificates.first);
    var info = _inspectLeaf(leafPem);
    expect(info.serialLength, BoringfailCert.malformedSerialLength);
    expect(info.hasOnlyEmptyExtensions, isTrue);
    expect(certificates[1], CryptoUtils.getBytesFromPEMString(File(originCert).readAsStringSync()));

    // 拉取失败时回退普通 CA，网络层据此保留原有的远程证书重签逻辑。
    var closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    var closedPort = closed.port;
    await closed.close();
    var fallback = await CertificateManager.getCertificateContextWithMode(
      '127.0.0.1',
      boringfail: true,
      port: closedPort,
    );
    expect(fallback.boringfail, isFalse);
    expect(CertificateManager.get('127.0.0.1'), same(fallback.context));

    var cached = await CertificateManager.getCertificateContextWithMode(
      '127.0.0.1',
      boringfail: true,
      port: origin.port,
    );
    expect(cached.boringfail, isTrue);
    expect(cached.context, same(CertificateManager.get('127.0.0.1', boringfail: true, port: origin.port)));
    expect(CertificateManager.get('127.0.0.1', boringfail: true, port: closedPort), isNull);
  });

  test('cleanCache prevents stale in-flight boringfail results from being cached', () async {
    final previousHome = FileRead.userHome;
    final work = await Directory.systemTemp.createTemp('proxypin-boringfail-race-');
    FileRead.userHome = work.path;
    const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProviderChannel,
      (call) async => work.path,
    );
    CertificateManager.cleanCache();

    var oldChain = Completer<String>();
    CertificateManager.debugBoringfailChainLoader = (host, port) => oldChain.future;
    addTearDown(() async {
      CertificateManager.debugBoringfailChainLoader = null;
      CertificateManager.cleanCache();
      FileRead.userHome = previousHome;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        pathProviderChannel,
        null,
      );
      await work.delete(recursive: true);
    });

    var oldRequest = CertificateManager.getCertificateContextWithMode(
      'race.example',
      boringfail: true,
      port: 8443,
    );
    await Future<void>.delayed(Duration.zero);
    CertificateManager.cleanCache();

    var newChain = Completer<String>();
    CertificateManager.debugBoringfailChainLoader = (host, port) => newChain.future;
    var newRequest = CertificateManager.getCertificateContextWithMode(
      'race.example',
      boringfail: true,
      port: 8443,
    );
    await Future<void>.delayed(Duration.zero);

    oldChain.complete(File(originCert).readAsStringSync());
    var oldResult = await oldRequest;
    expect(oldResult.boringfail, isTrue);
    expect(CertificateManager.get('race.example', boringfail: true, port: 8443), isNull,
        reason: 'old generation must not repopulate the cleared cache');

    newChain.complete(File(originCert).readAsStringSync());
    var newResult = await newRequest;
    expect(newResult.boringfail, isTrue);
    expect(CertificateManager.get('race.example', boringfail: true, port: 8443), same(newResult.context));

    // 旧任务结束时也不能删掉新任务登记的 Future；合并请求应拿到同一个结果。
    CertificateManager.cleanCache();
    var sharedChain = Completer<String>();
    CertificateManager.debugBoringfailChainLoader = (host, port) => sharedChain.future;
    var first = CertificateManager.getCertificateContextWithMode('merge.example', boringfail: true, port: 443);
    var second = CertificateManager.getCertificateContextWithMode('merge.example', boringfail: true, port: 443);
    sharedChain.complete(File(originCert).readAsStringSync());
    var results = await Future.wait([first, second]);
    expect(results[0].context, same(results[1].context));
  });
}
