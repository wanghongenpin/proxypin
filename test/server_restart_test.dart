import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/network/util/system_proxy.dart';

/// 系统代理清理持续失败的假后端：apply 正常，disable 抛错，用于模拟注册表/gsettings 被锁。
class _ThrowingCleanupProxy extends SystemProxy {
  bool throwOnDisable = true;
  int disableCalls = 0;

  @override
  Future<void> apply(int port, bool ssl, String passDomains) async {}

  @override
  Future<void> disable(bool ssl) async {
    disableCalls++;
    if (throwOnDisable) throw StateError('registry key locked');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, (call) async {
      return Directory.systemTemp.path;
    });
  });

  tearDown(() {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, null);
  });

  test('restart rebinds even when system proxy cleanup keeps failing', () async {
    final proxy = _ThrowingCleanupProxy();
    final server = ProxyServer(Configuration.fromJson({'port': 0, 'enableSystemProxy': true}), systemProxy: proxy);
    addTearDown(server.stop);

    final first = await server.start();
    final firstPort = first.serverSocket.port;
    await CertificateManager.initCAConfig();

    // 清理持续抛错时，restart 也必须完成并把监听切换到新的本地端口。
    await server.restart();
    await CertificateManager.initCAConfig();
    expect(proxy.disableCalls, greaterThan(0));
    expect(server.isRunning, isTrue);
    final reboundPort = server.server!.serverSocket.port;
    expect(reboundPort, isNot(firstPort));

    // 清理恢复后，普通 stop 仍然走 disable 并真正停掉监听。
    proxy.throwOnDisable = false;
    await server.stop();
    expect(server.isRunning, isFalse);
  });

  test('restart applies local-only bind changes in both directions', () async {
    final server = ProxyServer(Configuration.fromJson({
      'port': 0,
      'enableSystemProxy': false,
      'bindLocalOnly': false,
    }));
    addTearDown(server.stop);

    await server.start();
    expect(server.server!.serverSocket.address, InternetAddress.anyIPv4);

    server.configuration.bindLocalOnly = true;
    await server.restart();
    expect(server.server!.serverSocket.address, InternetAddress.loopbackIPv4);

    server.configuration.bindLocalOnly = false;
    await server.restart();
    expect(server.server!.serverSocket.address, InternetAddress.anyIPv4);
  });

  test('restart after a failed cleanup leaves proxy cleanup retriable on stop', () async {
    final proxy = _ThrowingCleanupProxy();
    final server = ProxyServer(Configuration.fromJson({'port': 0, 'enableSystemProxy': true}), systemProxy: proxy);
    addTearDown(server.stop);

    await server.start();
    await CertificateManager.initCAConfig();
    await server.restart();
    await CertificateManager.initCAConfig();
    expect(server.isRunning, isTrue);

    // 失败的清理不应吞掉代理状态：恢复后下一次 stop 仍会调用 disable。
    proxy.throwOnDisable = false;
    final callsBefore = proxy.disableCalls;
    await server.stop();
    expect(proxy.disableCalls, greaterThan(callsBefore));
    expect(server.isRunning, isFalse);
  });
}
