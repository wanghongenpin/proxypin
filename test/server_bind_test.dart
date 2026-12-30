import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/utils/platform.dart';

void main() {
  group('bindLocalOnly configuration', () {
    test('explicit values survive JSON round-trip', () {
      for (var value in [true, false]) {
        final configuration = Configuration.fromJson({'bindLocalOnly': value});
        expect(configuration.bindLocalOnly, value);
        expect(Configuration.fromJson(configuration.toJson()).bindLocalOnly, value);
      }
    });

    test('missing and invalid values use platform default', () {
      for (var value in [null, 'true', 1, 0]) {
        final configuration = Configuration.fromJson({'bindLocalOnly': value});
        expect(configuration.bindLocalOnly, Platforms.isMobile());
      }
    });
  });

  group('Server bind address', () {
    Future<Server> bind(bool localOnly) async {
      final server = Server(Configuration.fromJson({'bindLocalOnly': localOnly, 'enableSystemProxy': false}));
      await server.bind(0);
      addTearDown(server.stop);
      return server;
    }

    test('local-only binds IPv4 loopback', () async {
      final server = await bind(true);
      expect(server.serverSocket.address, InternetAddress.loopbackIPv4);
    });

    test('LAN mode binds all IPv4 interfaces', () async {
      final server = await bind(false);
      expect(server.serverSocket.address, InternetAddress.anyIPv4);
    });
  });
}
