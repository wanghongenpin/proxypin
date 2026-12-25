import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/util/cert/emudhra.dart';
import 'package:proxypin/network/util/cert/legacy_chain_selector.dart';
import 'package:proxypin/network/util/client_hello.dart';

List<int> _u16(int value) => [(value >> 8) & 0xff, value & 0xff];

List<int> _u24(int value) => [(value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff];

List<int> _vector1(List<int> value) => [value.length, ...value];

List<int> _vector2(List<int> value) => [..._u16(value.length), ...value];

List<int> _extension(int type, List<int> value) => [..._u16(type), ..._u16(value.length), ...value];

Uint8List _wrapClientHelloBody(List<int> body) {
  var handshake = <int>[0x01, ..._u24(body.length), ...body];
  return Uint8List.fromList([0x16, 0x03, 0x01, ..._u16(handshake.length), ...handshake]);
}

Uint8List _clientHello({bool extensions = true, String domain = 'example.com'}) {
  var cipherBytes = <int>[
    for (var cipher in [0x0a0a, 0x1301, 0xc02f]) ..._u16(cipher),
  ];
  var body = <int>[..._u16(0x0303), ...List.filled(32, 0x42), 0];
  body.addAll(_vector2(cipherBytes));
  body.addAll(_vector1([0]));

  if (extensions) {
    var host = domain.codeUnits;
    var serverName = <int>[0, ..._u16(host.length), ...host];
    var groups = <int>[
      for (var group in [0x1a1a, 29, 23]) ..._u16(group),
    ];
    var alpn = <int>[2, ...'h2'.codeUnits];
    var extensionBytes = <int>[
      ..._extension(0x1a1a, const []),
      ..._extension(0, _vector2(serverName)),
      ..._extension(10, _vector2(groups)),
      ..._extension(11, _vector1([0])),
      ..._extension(16, _vector2(alpn)),
    ];
    body.addAll(_vector2(extensionBytes));
  }

  return _wrapClientHelloBody(body);
}

void main() {
  for (final withSni in [true, false]) {
    test('SOCKS5 relays TLS to the requested port ${withSni ? "with" : "without"} SNI', () async {
      final loopback = InternetAddress.loopbackIPv4;
      final origin = await ServerSocket.bind(loopback, 0);
      addTearDown(origin.close);
      final proxy = Server(Configuration.fromJson({'enableSsl': false}))
        ..initChannel((channel) {
          channel.dispatcher.channelHandle(HttpServerCodec(), HttpProxyChannelHandler(interceptors: []));
        });
      final listener = await proxy.bind(0);
      addTearDown(proxy.stop);

      final client = await Socket.connect(loopback, listener.port);
      addTearDown(client.destroy);
      final replies = StreamIterator(client.expand((bytes) => bytes));
      addTearDown(replies.cancel);
      Future<List<int>> read(int count) async => [
        for (var i = 0; i < count; i++)
          if (await replies.moveNext()) replies.current,
      ];

      client.add([5, 1, 0]);
      expect(await read(2), [5, 0]);
      client.add([5, 1, 0, 1, ...loopback.rawAddress, origin.port >> 8, origin.port & 255]);
      expect(await read(10), [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);

      // 带 SNI 时故意使用不可解析的域名：TCP 必须连到 SOCKS5 CONNECT 指定的
      // 回环目标，而不是按 SNI 主机重新解析（见 ChannelContext.resolveConnectTarget）。
      final hello = _clientHello(extensions: withSni, domain: 'sni.invalid');
      client.add(hello);
      final upstream = await origin.first.timeout(const Duration(seconds: 5));
      addTearDown(upstream.destroy);
      expect(await upstream.expand((bytes) => bytes).take(hello.length).toList(), hello);
    });
  }

  group('TLS ClientHello parser', () {
    test('parses JA3 fields and removes GREASE values', () {
      var hello = TlsClientHello.parse(_clientHello());

      expect(hello, isNotNull);
      expect(hello!.version, 0x0303);
      expect(hello.cipherSuites, [0x1301, 0xc02f]);
      expect(hello.extensions, [0, 10, 11, 16]);
      expect(hello.supportedGroups, [29, 23]);
      expect(hello.ecPointFormats, [0]);
      expect(hello.ja3, '771,4865-49199,0-10-11-16,29-23,0');
      expect(hello.ja3Hash, matches(RegExp(r'^[0-9a-f]{32}$')));
    });

    test('accepts a Uint8List view with a non-zero offset', () {
      var data = _clientHello();
      var padded = Uint8List(data.length + 5);
      padded.setRange(5, padded.length, data);

      var hello = TlsClientHello.parse(Uint8List.sublistView(padded, 5));
      expect(hello?.ja3, '771,4865-49199,0-10-11-16,29-23,0');
    });

    test('parses a ClientHello without extensions', () {
      var hello = TlsClientHello.parse(_clientHello(extensions: false));

      expect(hello, isNotNull);
      expect(hello!.extensions, isEmpty);
      expect(hello.supportedGroups, isEmpty);
      expect(hello.ecPointFormats, isEmpty);
    });

    test('returns null for every truncated prefix instead of throwing', () {
      var data = _clientHello();
      for (var length = 0; length < data.length; length++) {
        expect(TlsClientHello.parse(Uint8List.sublistView(data, 0, length)), isNull, reason: 'truncated at $length');
      }
    });

    test('returns null for malformed vectors and non-handshake records', () {
      var body = <int>[..._u16(0x0303), ...List.filled(32, 0x42), 0];
      body.addAll(_vector2([0x13, 0x01]));
      body.addAll(_vector1([0]));
      body.addAll([0xff, 0xff]); // extensions length exceeds the handshake body
      expect(TlsClientHello.parse(_wrapClientHelloBody(body)), isNull);

      var ciphers = <int>[0x13, 0x01, 0xc0]; // odd cipher-suite vector
      body = <int>[..._u16(0x0303), ...List.filled(32, 0x42), 0];
      body.addAll(_vector2(ciphers));
      body.addAll(_vector1([0]));
      expect(TlsClientHello.parse(_wrapClientHelloBody(body)), isNull);

      var notHandshake = Uint8List.fromList(_clientHello());
      notHandshake[0] = 0x15;
      expect(TlsClientHello.parse(notHandshake), isNull);
    });
  });

  group('legacy chain selector', () {
    late TlsClientHello hello;
    late EmudhraChain chain;

    setUp(() {
      hello = TlsClientHello.parse(_clientHello())!;
      chain = EmudhraChains.all.first;
    });

    test('off and fixed chains do not depend on client fingerprints', () {
      var rule = LegacyClientRule(chainId: chain.id, ja3Hashes: {hello.ja3Hash});

      expect(
        LegacyChainSelector.resolve(EmudhraChains.off, clientHello: hello, userAgent: 'OldClient/1', rules: [rule]),
        isNull,
      );
      expect(LegacyChainSelector.resolve(chain.id, clientHello: null, rules: [rule]), chain.id);
      expect(LegacyChainSelector.resolve('unknown', clientHello: hello, rules: [rule]), isNull);
    });

    test('auto requires JA3 and, when configured, a matching CONNECT UA', () {
      var ja3Only = LegacyClientRule(chainId: chain.id, ja3Hashes: {hello.ja3Hash});
      expect(LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello, rules: [ja3Only]), chain.id);
      expect(LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: null, rules: [ja3Only]), isNull);

      var withUa = LegacyClientRule(
        chainId: chain.id,
        ja3Hashes: {hello.ja3Hash},
        userAgentPatterns: [RegExp(r'^OldHttp/')],
      );
      expect(
        LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello, userAgent: 'OldHttp/2.1', rules: [withUa]),
        chain.id,
      );
      expect(
        LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello, userAgent: 'Other/1', rules: [withUa]),
        isNull,
      );
      expect(LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello, rules: [withUa]), isNull);
      expect(
        LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello, userAgent: '   ', rules: [withUa]),
        isNull,
      );
    });

    test('conflicting matching rules fail closed and the default table has no speculative mappings', () {
      var other = EmudhraChains.all[1];
      var rules = [
        LegacyClientRule(chainId: chain.id, ja3Hashes: {hello.ja3Hash}),
        LegacyClientRule(chainId: other.id, ja3Hashes: {hello.ja3Hash}),
      ];

      expect(LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello, rules: rules), isNull);
      expect(LegacyChainSelector.verifiedRules, isEmpty);
      expect(LegacyChainSelector.resolve(EmudhraChains.auto, clientHello: hello), isNull);
    });
  });
}
