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

    X509Certificate? seen;
    var client = HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RealHttpOverrides());
    client.findProxy = (uri) => 'PROXY 127.0.0.1:$proxyPort';
    client.badCertificateCallback = (cert, host, port) {
      seen = cert;
      return true;
    };
    addTearDown(() => client.close(force: true));

    var request = await client.getUrl(Uri.parse('https://127.0.0.1:${origin.port}/'));
    var response = await request.close().timeout(const Duration(seconds: 10));
    var body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 5));
    expect(body, contains('ok'));
    expect(seen, isNotNull);

    var info = _inspectLeaf(seen!.pem);
    expect(info.serialLength, BoringfailCert.malformedSerialLength);
    expect(info.hasOnlyEmptyExtensions, isTrue);
  });
}

class _RealHttpOverrides extends HttpOverrides {}
