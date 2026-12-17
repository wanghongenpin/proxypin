import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/network/util/system_proxy.dart';

const proxy = 'org.gnome.system.proxy';
const original = {
  '$proxy|mode': "'auto'",
  '$proxy|autoconfig-url': "'https://example.test/proxy.pac'",
  '$proxy.http|host': "'manual.example.test'",
  '$proxy.http|port': '3128',
  '$proxy.http|enabled': 'false',
  '$proxy.https|host': "'secure.example.test'",
  '$proxy.https|port': '443',
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory profile;
  late File backup;
  late LinuxSystemProxy backend;
  late Map<String, String> settings;
  late List<String> writes;
  String? rejectWrite;
  String? rejectValue;
  String? rejectRead;
  bool warnOnWrite = false;

  setUp(() async {
    profile = await Directory.systemTemp.createTemp('proxypin-proxy-test-');
    backup = File('${profile.path}/.proxypin/system_proxy_backup.json');
    settings = Map.of(original);
    writes = [];
    rejectRead = null;
    rejectWrite = null;
    rejectValue = null;
    warnOnWrite = false;
    backend = LinuxSystemProxy(
      environment: {'HOME': profile.path, 'XDG_CURRENT_DESKTOP': 'GNOME'},
      run: (tool, args) async {
        expect(tool, 'gsettings');
        final key = '${args[1]}|${args[2]}';
        if (args.first == 'get') {
          if (key == rejectRead) return ProcessResult(1, 1, '', 'read failed');
          return ProcessResult(1, 0, '${settings[key]}\n', '');
        }
        writes.add(key);
        if (key == rejectWrite && (rejectValue == null || args[3] == rejectValue)) {
          return ProcessResult(1, 0, '', 'failed to commit changes');
        }
        settings[key] = args[3];
        return ProcessResult(1, 0, '', warnOnWrite ? 'a diagnostic warning' : '');
      },
    );
  });

  tearDown(() => profile.delete(recursive: true));

  test('restores PAC mode and existing manual endpoints', () async {
    await backend.enable(9099, true);
    expect(settings['$proxy|mode'], "'manual'");
    expect(settings['$proxy.https|port'], '9099');
    expect(backup.existsSync(), isTrue);
    await backend.restore();
    expect(settings, original);
    expect(backup.existsSync(), isFalse);
  });

  test('accepts zero exit stderr when settings have been committed', () async {
    warnOnWrite = true;
    await backend.enable(9099, true);
    expect(settings['$proxy|mode'], "'manual'");
    await backend.restore();
    expect(settings, original);
  });

  test('failed snapshot read prevents writing any proxy settings', () async {
    rejectRead = '$proxy.https|host';
    await expectLater(backend.enable(9099, true), throwsStateError);
    expect(writes, isEmpty);
    expect(backup.existsSync(), isFalse);
  });

  test('failed snapshot creation leaves all proxy settings intact', () async {
    await File(backup.parent.path).create();
    await expectLater(backend.enable(9099, true), throwsA(isA<FileSystemException>()));
    expect(writes, isEmpty);
    expect(settings, original);
  });

  test('retains the backup and retries after a failed restore', () async {
    await backend.enable(9099, false);
    final saved = await backup.readAsString();
    rejectWrite = '$proxy.https|host';
    await expectLater(backend.restore(), throwsStateError);
    expect(await backup.readAsString(), saved);
    expect(settings['$proxy|mode'], "'manual'");
    rejectWrite = null;
    await backend.restore();
    expect(settings, original);
    expect(backup.existsSync(), isFalse);
  });

  test('rolls back a partially applied proxy configuration', () async {
    rejectWrite = '$proxy.https|port';
    await expectLater(backend.enable(9099, true), throwsStateError);
    expect(settings, original);
    expect(backup.existsSync(), isFalse);
  });

  test('without a backup, stopping never disables the original PAC', () async {
    await backend.restore();
    expect(writes, isEmpty);
    expect(settings, original);
  });

  test('rejects an incomplete legacy GNOME backup before restoring', () async {
    await backup.create(recursive: true);
    await backup.writeAsString('{"gsettings":{"$proxy|mode":"none"},"kioslaverc":{}}');
    await expectLater(backend.restore(), throwsFormatException);
    expect(writes, isEmpty);
    expect(backup.existsSync(), isTrue);
  });

  test('rejects an incomplete KIO backup without treating missing keys as unset', () async {
    await backup.create(recursive: true);
    await backup.writeAsString(
      jsonEncode({
        'gsettings': original,
        'kioslaverc': {'ProxyType': '2'},
      }),
    );
    await expectLater(backend.restore(), throwsFormatException);
    expect(writes, isEmpty);
    expect(backup.existsSync(), isTrue);
  });

  test('restores a GNOME backup with an empty KIO section', () async {
    await backup.create(recursive: true);
    await backup.writeAsString(jsonEncode({'gsettings': original, 'kioslaverc': {}}));
    settings['$proxy|mode'] = "'manual'";
    await backend.restore();
    expect(settings, original);
    expect(backup.existsSync(), isFalse);
  });

  final lifecycleHome = Platform.environment['PROXYPIN_TEST_LIFECYCLE_HOME'];
  setUp(() {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, (call) async {
      expect(call.method, 'getApplicationSupportDirectory');
      return lifecycleHome == null ? profile.path : '$lifecycleHome/data';
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, null));
  });

  for (final enabled in [false, true]) {
    test('stop and subsequent exit cleanup with external proxy enabled=$enabled', () async {
      if (enabled) settings['$proxy|mode'] = "'manual'";
      final before = Map.of(settings);
      final config = Configuration.fromJson({'port': 0, 'enableSystemProxy': true, 'enableSsl': true})
        ..externalProxy = (ProxyInfo.of('upstream.example.test', 8123)..enabled = enabled);
      final server = ProxyServer(config, systemProxy: backend);
      addTearDown(server.stop);
      final listener = await server.start();
      expect(settings['$proxy.http|port'], '${listener.serverSocket.port}');
      await CertificateManager.initCAConfig();
      if (enabled) {
        final saved = await backup.readAsString();
        rejectWrite = '$proxy.https|port';
        rejectValue = '8123';
        await expectLater(server.stop(), throwsStateError);
        expect(server.isRunning, isTrue);
        expect(await backup.readAsString(), saved);
        expect(settings, before);
        rejectWrite = null;
      }
      await server.stop();
      expect(server.isRunning, isFalse);
      if (enabled) {
        expect(settings['$proxy.http|host'], "'upstream.example.test'");
        expect(settings['$proxy.https|host'], "'upstream.example.test'");
        expect(settings['$proxy.http|port'], '8123');
        expect(settings['$proxy.https|port'], '8123');
        expect(settings['$proxy|mode'], "'manual'");
      } else {
        expect(settings, before);
      }
      expect(backup.existsSync(), isFalse);
      final count = writes.length;
      await server.stop();
      expect(writes, hasLength(count));
    });
  }

  test('a failed startup snapshot is never replaced by an external handoff', () async {
    rejectRead = '$proxy.https|host';
    final config = Configuration.fromJson({'port': 0, 'enableSystemProxy': true})
      ..externalProxy = ProxyInfo.of('127.0.0.1', 8123);
    final server = ProxyServer(config, systemProxy: backend);
    addTearDown(server.stop);
    await server.start();
    await CertificateManager.initCAConfig();
    await server.stop();
    await server.stop();
    expect(server.isRunning, isFalse);
    expect(writes, isEmpty);
    expect(settings, original);
  });

  test('macOS stop waits for a pending HTTPS write and ignores toggles queued after stop', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final calls = <String>[];
    final mac = MacSystemProxy(
      networkService: 'Wi-Fi',
      run: (tool, args) async {
        expect(tool, 'bash');
        calls.add(args.last);
        if (args.last.startsWith('networksetup -setsecurewebproxy ')) {
          entered.complete();
          await release.future;
        }
        return ProcessResult(1, 0, '', '');
      },
    );
    final server = ProxyServer(Configuration.fromJson({'port': 0, 'enableSystemProxy': true}), systemProxy: mac);
    addTearDown(() {
      if (!release.isCompleted) release.complete();
      return server.stop();
    });
    final listener = await server.start();
    final port = listener.serverSocket.port;
    await CertificateManager.initCAConfig();
    server.enableSsl = true;
    await entered.future;
    final stopped = server.stop();
    server.enableSsl = false;
    expect(calls, hasLength(2));
    expect(server.isRunning, isTrue);
    expect(calls.last, "networksetup -setsecurewebproxy 'Wi-Fi' 127.0.0.1 $port");
    release.complete();
    await stopped;
    await server.stop(); // Drain the toggle behind stop.
    expect(calls, hasLength(3));
    expect(calls.last, contains("networksetup -setsecurewebproxystate 'Wi-Fi' off"));
    expect(server.isRunning, isFalse);
  });

  test('Windows waits for proxy activation and keeps listening when registry cleanup fails', () async {
    const channel = MethodChannel('proxy_manager');
    final activation = Completer<void>();
    final entered = Completer<void>();
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setSystemProxy');
      entered.complete();
      await activation.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    var rejectCleanup = true;
    final writtenKeys = <String>[];
    final windows = WindowsSystemProxy(
      run: (tool, args) async {
        expect(tool, 'reg');
        expect(args.first, 'add');
        final key = args[3];
        writtenKeys.add(key);
        return rejectCleanup && key == 'ProxyEnable'
            ? ProcessResult(1, 1, '', 'Access denied')
            : ProcessResult(1, 0, '', '');
      },
    );
    final server = ProxyServer(Configuration.fromJson({'port': 0, 'enableSystemProxy': true}), systemProxy: windows);
    addTearDown(() {
      if (!activation.isCompleted) activation.complete();
      rejectCleanup = false;
      return server.stop();
    });

    final started = server.start();
    await entered.future;
    final stopped = server.stop();
    expect(writtenKeys, ['ProxyOverride']);
    final cleanupFailed = expectLater(stopped, throwsStateError);
    activation.complete();
    await started;
    await CertificateManager.initCAConfig();
    await cleanupFailed;
    expect(server.isRunning, isTrue);
    expect(writtenKeys, ['ProxyOverride', 'ProxyEnable']);

    rejectCleanup = false;
    await server.stop();
    expect(server.isRunning, isFalse);
    expect(writtenKeys, ['ProxyOverride', 'ProxyEnable', 'ProxyEnable']);
  });

  test('Windows keeps listening after a failed external proxy handoff and retries on stop', () async {
    const plugin = MethodChannel('proxy_manager');
    const handoff = MethodChannel('com.proxypin/windows_proxy');
    final messenger = binding.defaultBinaryMessenger;
    var legacyWrites = 0;
    var rejectHandoff = true;
    final handoffHosts = <String>[];
    final handoffPorts = <int>[];
    int? systemPort;
    messenger.setMockMethodCallHandler(plugin, (call) async {
      expect(call.method, 'setSystemProxy');
      // The legacy plugin acknowledges a failed write with a successful reply.
      if (++legacyWrites == 1) {
        systemPort = int.parse((call.arguments['url'] as String).split(':').last);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(handoff, (call) async {
      expect(call.method, 'handoff');
      final arguments = call.arguments as Map;
      final host = arguments['host'] as String;
      final port = arguments['port'] as int;
      // A remote upstream must be carried verbatim, never rewritten to loopback.
      expect(host, '10.0.0.5');
      handoffHosts.add(host);
      handoffPorts.add(port);
      if (rejectHandoff) throw PlatformException(code: 'proxy_handoff_failed', message: 'WinINet write failed');
      systemPort = port;
      return null;
    });
    final windows = WindowsSystemProxy(run: (executable, arguments) async => ProcessResult(1, 0, '', ''));
    final config = Configuration.fromJson({'port': 0, 'enableSystemProxy': true})
      ..externalProxy = ProxyInfo.of('10.0.0.5', 8123);
    final server = ProxyServer(config, systemProxy: windows);
    addTearDown(() async {
      rejectHandoff = false;
      try {
        await server.stop();
      } finally {
        messenger.setMockMethodCallHandler(plugin, null);
        messenger.setMockMethodCallHandler(handoff, null);
      }
    });

    final listener = await server.start();
    final listenerPort = listener.serverSocket.port;
    await CertificateManager.initCAConfig();
    expect(systemPort, listenerPort);
    await expectLater(server.stop(), throwsA(isA<PlatformException>()));
    expect(systemPort, listenerPort);
    expect(server.isRunning, isTrue);
    final socket = await Socket.connect('127.0.0.1', listenerPort);
    socket.destroy();

    rejectHandoff = false;
    await server.stop();
    expect(systemPort, 8123);
    expect(server.isRunning, isFalse);
    await server.stop();
    expect(legacyWrites, 1);
    expect(handoffPorts, [8123, 8123]);
    expect(handoffHosts, ['10.0.0.5', '10.0.0.5']);
  });

  test('Windows clearSystemProxy invokes the native cleanup channel', () async {
    const channel = MethodChannel('com.proxypin/windows_proxy');
    final messenger = binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final windows = WindowsSystemProxy();
    await windows.clearSystemProxy();
    expect(calls, ['clearProxy']);
  });

  test('macOS hands off to the configured remote external proxy host', () async {
    final commands = <String>[];
    final mac = MacSystemProxy(
      networkService: 'Wi-Fi',
      run: (tool, args) async {
        expect(tool, 'bash');
        commands.add(args.last);
        return ProcessResult(1, 0, '', '');
      },
    );
    final config = Configuration.fromJson({'port': 0, 'enableSystemProxy': true})
      ..externalProxy = ProxyInfo.of('10.0.0.5', 8123);
    final server = ProxyServer(config, systemProxy: mac);
    addTearDown(server.stop);
    await server.start();
    await CertificateManager.initCAConfig();
    await server.stop();
    expect(commands.any((command) => command.contains("-setwebproxy 'Wi-Fi' 10.0.0.5 8123")), isTrue);
    expect(commands.any((command) => command.contains('127.0.0.1 8123')), isFalse);
  });

  test('an immediate stop waits for startup and restores the system proxy', () async {
    final environment = Platform.environment;
    expect(lifecycleHome, startsWith('${Directory.systemTemp.path}/proxypin-lifecycle-'));
    expect(environment['HOME'], lifecycleHome);
    expect(environment['XDG_CONFIG_HOME'], '$lifecycleHome/config');
    expect(environment['XDG_DATA_HOME'], '$lifecycleHome/data');
    expect(environment['GSETTINGS_BACKEND'], 'dconf');
    expect(environment['DBUS_SESSION_BUS_ADDRESS'], isNotEmpty);
    expect(environment['XDG_CURRENT_DESKTOP'], 'GNOME');

    final originalMode = await Process.run('gsettings', ['set', proxy, 'mode', "'auto'"]);
    expect(originalMode.exitCode, 0, reason: '${originalMode.stderr}');
    final server = ProxyServer(Configuration.fromJson({'port': 0, 'enableSystemProxy': true}));
    addTearDown(server.stop);
    final lifecycleBackup = File('$lifecycleHome/.proxypin/system_proxy_backup.json');

    final start = server.start();
    final stop = server.stop();
    final listener = await start;
    expect(await stop, same(listener));
    expect(server.isRunning, isFalse);
    final mode = await Process.run('gsettings', ['get', proxy, 'mode']);
    expect(mode.stdout.toString().trim(), "'auto'");
    expect(lifecycleBackup.existsSync(), isFalse);

    await server.start();
    final enabledMode = await Process.run('gsettings', ['get', proxy, 'mode']);
    expect(enabledMode.stdout.toString().trim(), "'manual'");
    final snapshot = await lifecycleBackup.readAsString();
    try {
      await lifecycleBackup.writeAsString('{}');
      await expectLater(server.stop(), throwsFormatException);
      expect(server.isRunning, isTrue);
      expect(await lifecycleBackup.readAsString(), '{}');
      await lifecycleBackup.delete();
      await expectLater(server.stop(), throwsStateError);
      expect(server.isRunning, isTrue);
    } finally {
      await lifecycleBackup.writeAsString(snapshot);
    }
    await server.stop();
    expect(server.isRunning, isFalse);
    await CertificateManager.initCAConfig();
  }, skip: !Platform.isLinux || lifecycleHome == null);

  test('real Plasma and GNOME proxy commands round-trip in isolated profiles', () async {
    final environment = Platform.environment;
    expect(lifecycleHome, startsWith('${Directory.systemTemp.path}/proxypin-lifecycle-'));
    expect(environment['HOME'], lifecycleHome);
    expect(environment['XDG_CONFIG_HOME'], '$lifecycleHome/config');
    expect(environment['GSETTINGS_BACKEND'], 'dconf');
    expect(environment['DBUS_SESSION_BUS_ADDRESS'], isNotEmpty);
    final realBackup = File('$lifecycleHome/.proxypin/system_proxy_backup.json');
    final configFile = File('$lifecycleHome/config/kioslaverc');

    Future<String> getGnome(String schema, String key) async {
      final result = await Process.run('gsettings', ['get', schema, key]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return (result.stdout as String).trim();
    }

    final gnome = LinuxSystemProxy(environment: {...environment, 'XDG_CURRENT_DESKTOP': 'GNOME'});
    for (final MapEntry(:key, :value) in original.entries) {
      final result = await Process.run('gsettings', ['set', ...key.split('|'), value]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }
    expect(await getGnome(proxy, 'mode'), "'auto'");
    await gnome.enable(9099, true);
    expect(await getGnome('$proxy.https', 'port'), '9099');
    await gnome.restore();
    expect(await getGnome(proxy, 'mode'), "'auto'");
    expect(await getGnome(proxy, 'autoconfig-url'), original['$proxy|autoconfig-url']);

    final kde = LinuxSystemProxy(environment: {...environment, 'XDG_CURRENT_DESKTOP': 'KDE'});
    await configFile.writeAsString('[Proxy Settings]\nProxyType=2\nProxy Config Script=https://example.test/kio.pac\n');
    await kde.enable(9099, true);
    expect(await configFile.readAsString(), contains('httpProxy=http://127.0.0.1:9099'));
    expect(await getGnome(proxy, 'mode'), "'manual'");
    expect(await getGnome('$proxy.https', 'port'), '9099');
    await kde.restore();
    final restored = await configFile.readAsString();
    expect(restored, contains('ProxyType=2'));
    expect(restored, contains('Proxy Config Script=https://example.test/kio.pac'));
    expect(restored, isNot(contains('httpProxy=')));
    expect(restored, isNot(contains('httpsProxy=')));
    for (final MapEntry(:key, :value) in original.entries) {
      final [schema, name] = key.split('|');
      expect(await getGnome(schema, name), value);
    }
    expect(realBackup.existsSync(), isFalse);

    // Apply far enough to change KIO and GSettings, then simulate a locked
    // GSettings port during rollback. Both other backends and retries stay real.
    var rejectRestore = true;
    final interrupted = LinuxSystemProxy(
      environment: {...environment, 'XDG_CURRENT_DESKTOP': 'KDE'},
      run: (tool, args) {
        if (rejectRestore && tool == 'gsettings' && args.first == 'set') {
          if (args[1] == proxy && args[2] == 'mode' ||
              args[1] == '$proxy.http' && args[2] == 'port' && args[3] == original['$proxy.http|port']) {
            return Future.value(ProcessResult(0, 1, '', 'injected GSettings write failure'));
          }
        }
        return Process.run(tool, args);
      },
    );
    await expectLater(interrupted.enable(9099, true), throwsStateError);
    expect(realBackup.existsSync(), isTrue);
    expect(await configFile.readAsString(), contains('ProxyType=2'));
    expect(await configFile.readAsString(), isNot(contains('httpProxy=')));
    expect(await getGnome('$proxy.http', 'port'), '9099');
    rejectRestore = false;
    await interrupted.restore();
    for (final MapEntry(:key, :value) in original.entries) {
      final [schema, name] = key.split('|');
      expect(await getGnome(schema, name), value);
    }
    expect(realBackup.existsSync(), isFalse);

    await kde.enable(9099, true);
    await kde.handoff('upstream.example.test', 8123, true);
    final handedOff = await configFile.readAsString();
    expect(handedOff, contains('httpProxy=http://upstream.example.test:8123'));
    expect(handedOff, contains('httpsProxy=http://upstream.example.test:8123'));
    expect(await getGnome('$proxy.http', 'host'), "'upstream.example.test'");
    expect(await getGnome('$proxy.https', 'host'), "'upstream.example.test'");
    expect(await getGnome('$proxy.http', 'port'), '8123');
    expect(await getGnome('$proxy.https', 'port'), '8123');
    expect(realBackup.existsSync(), isFalse);
  }, skip: Platform.environment['PROXYPIN_TEST_REAL_DESKTOP_PROXY'] != '1');

  test('real KIO HTTP worker uses the loopback proxy in an isolated session', () async {
    final environment = Platform.environment;
    expect(lifecycleHome, startsWith('${Directory.systemTemp.path}/proxypin-lifecycle-'));
    expect(environment['HOME'], lifecycleHome);
    expect(environment['XDG_CONFIG_HOME'], '$lifecycleHome/config');
    expect(environment['DBUS_SESSION_BUS_ADDRESS'], isNotEmpty);
    final kde = LinuxSystemProxy(environment: {...environment, 'XDG_CURRENT_DESKTOP': 'KDE'});
    final proxyListener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxyListener.close(force: true));
    proxyListener.listen(
      (request) => request.response
        ..write('from-kio-proxy')
        ..close(),
    );

    final configFile = File('$lifecycleHome/config/kioslaverc');
    await configFile.writeAsString('[Proxy Settings]\nProxyType=0\n');
    await kde.enable(proxyListener.port, true);
    try {
      // Qt bypasses the proxy for loopback destinations. This reserved domain
      // has no origin, so only the local proxy can return the response.
      const target = 'http://proxypin.invalid/isolated';
      final result = await Process.run(
        'timeout',
        [
          '10',
          '/usr/bin/python3',
          '-c',
          // Shorten the worker socket path without moving files outside the profile.
          // Qt requires the final runtime directory itself to be a directory.
          'import os, subprocess, sys\n'
              'parent, runtime = os.path.split(os.environ["XDG_RUNTIME_DIR"])\n'
              'fd = os.open(parent, os.O_DIRECTORY)\n'
              'os.environ["XDG_RUNTIME_DIR"] = f"/proc/{os.getpid()}/fd/{fd}/{runtime}"\n'
              'sys.exit(subprocess.call(sys.argv[1:]))',
          'kioclient',
          '--noninteractive',
          'cat',
          target,
        ],
        environment: {'XDG_CURRENT_DESKTOP': 'KDE'},
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, 'from-kio-proxy');
      print('kioclient exit=${result.exitCode}, response=${result.stdout}');

      final gio = await Process.run(
        '/usr/bin/python3',
        [
          '-c',
          'from gi.repository import Gio\n'
              'import sys\n'
              'print(Gio.ProxyResolver.get_default().lookup(sys.argv[1])[0])',
          target,
        ],
        environment: {'GIO_USE_PROXY_RESOLVER': 'gnome', 'XDG_CURRENT_DESKTOP': 'GNOME'},
      );
      expect(gio.exitCode, 0, reason: '${gio.stderr}');
      expect(gio.stdout.toString().trim(), 'http://127.0.0.1:${proxyListener.port}');
      print('GNOME GIO resolver exit=${gio.exitCode}, proxy=${gio.stdout.toString().trim()}');
    } finally {
      await kde.restore();
    }
  }, skip: Platform.environment['PROXYPIN_TEST_KIO_CLIENT'] != '1');
}
