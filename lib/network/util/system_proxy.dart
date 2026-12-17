/*
 * Copyright 2023 Hongen Wang All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/utils/ip.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxy_manager/proxy_manager.dart';
import 'package:proxy_manager/proxy_manager_platform_interface.dart';

/// @author wanghongen
/// 2023/7/26
class SystemProxy {
  static SystemProxy? _instance;

  ///单例
  static SystemProxy get instance {
    if (_instance == null) {
      if (Platform.isMacOS) {
        _instance = MacSystemProxy();
      } else if (Platform.isWindows) {
        _instance = WindowsSystemProxy();
      } else if (Platform.isLinux) {
        _instance = LinuxSystemProxy();
      } else {
        _instance = SystemProxy();
      }
    }
    return _instance!;
  }

  ///获取代理忽略地址
  static String get proxyPassDomains {
    if (Platform.isMacOS) {
      return '';
    }
    if (Platform.isWindows) {
      return '';
    }

    if (Platform.isAndroid) {
      return '';
    }
    if (Platform.isIOS) {
      return '';
    }

    return '';
  }

  ///获取系统代理
  static Future<ProxyInfo?> getSystemProxy(ProxyTypes types) async {
    return instance._getSystemProxy(types);
  }

  ///设置系统代理
  static Future<void> setSystemProxy(int port, bool sslSetting, String proxyPassDomains) async {
    await instance.apply(port, sslSetting, proxyPassDomains);
  }

  ///设置Https代理启用状态
  Future<void> setHttps(bool enabled, int port) async {
    await _setSslProxyEnable(enabled, port);
  }

  Future<void> apply(int port, bool ssl, String passDomains) => _setSystemProxy(port, ssl, passDomains);

  Future<void> disable(bool ssl) => _setProxyEnable(false, ssl);

  /// 设置系统代理
  /// @param sslSetting 是否设置https代理只在mac中有效
  static Future<void> setSystemProxyEnable(
    int port,
    bool enable,
    bool sslSetting, {
    required String passDomains,
  }) async {
    //启用系统代理
    if (enable) {
      await setSystemProxy(port, sslSetting, passDomains);
      return;
    }

    await instance.disable(sslSetting);
  }

  ///设置代理忽略地址
  static Future<void> setProxyPassDomains(String proxyPassDomains) async {
    await instance._setProxyPassDomains(proxyPassDomains);
  }

  //子类抽象方法

  ///获取系统代理
  Future<ProxyInfo?> _getSystemProxy(ProxyTypes types) async {
    return null;
  }

  ///设置系统代理
  Future<void> _setSystemProxy(int port, bool sslSetting, String proxyPassDomains) async {
    ProxyManager manager = ProxyManager();
    await manager.setAsSystemProxy(sslSetting ? ProxyTypes.https : ProxyTypes.http, "127.0.0.1", port);
    await _setProxyPassDomains(proxyPassDomains);
  }

  ///设置代理是否启用
  Future<void> _setProxyEnable(bool proxyEnable, bool sslSetting) async {
    ProxyManager manager = ProxyManager();
    await manager.cleanSystemProxy();
  }

  ///设置Https代理启用状态
  Future<bool> _setSslProxyEnable(bool proxyEnable, int port) async {
    return false;
  }

  ///设置代理忽略地址
  Future<void> _setProxyPassDomains(String proxyPassDomains) async {}
}

class MacSystemProxy extends SystemProxy {
  MacSystemProxy({String? networkService, Future<ProcessResult> Function(String, List<String>)? run})
    : _hardwarePort = networkService,
      _runProcess = run ?? Process.run;

  String? _hardwarePort;
  final Future<ProcessResult> Function(String, List<String>) _runProcess;

  // Helper to safely quote a string for sh (single-quote and escape any internal single quotes)
  static String _shellQuote(String s) {
    // Replace ' with '\'' which is the safe way to include single quotes inside single-quoted strings in shell
    return "'${s.replaceAll("'", "'\\''")}'";
  }

  ///获取系统代理
  @override
  Future<ProxyInfo?> _getSystemProxy(ProxyTypes proxyTypes) async {
    _hardwarePort = _hardwarePort ?? await hardwarePort();

    // ensure we have a name
    if (_hardwarePort == null || _hardwarePort!.isEmpty) {
      logger.e('hardwarePort is empty, cannot get system proxy');
      return null;
    }

    final quotedName = _shellQuote(_hardwarePort!);

    var result = await Process.run('bash', [
      '-c',
      'networksetup ${proxyTypes == ProxyTypes.http ? '-getwebproxy' : '-getsecurewebproxy'} $quotedName',
    ]).then((results) => results.stdout.toString().split('\n'));

    // defensive parsing: find lines safely
    String enabledLine = result.firstWhere((item) => item.contains('Enabled'), orElse: () => '');
    if (enabledLine.isEmpty) {
      logger.e('Failed to parse Enabled line from networksetup output: ${result.join('\n')}');
      return null;
    }

    var proxyEnableParts = enabledLine.trim().split(RegExp(r":\s*"));
    var proxyEnable = proxyEnableParts.length > 1 ? proxyEnableParts[1] : 'No';
    if (proxyEnable == 'No') {
      return null;
    }

    String serverLine = result.firstWhere((item) => item.contains('Server'), orElse: () => '');
    String portLine = result.firstWhere((item) => item.contains('Port'), orElse: () => '');
    if (serverLine.isEmpty || portLine.isEmpty) {
      logger.e('Failed to parse Server/Port from networksetup output: ${result.join('\n')}');
      return null;
    }

    var proxyServer = serverLine.trim().split(RegExp(r":\s*"))[1];
    var proxyPort = portLine.trim().split(RegExp(r":\s*"))[1];
    if (proxyEnable == 'Yes' && proxyServer.isNotEmpty) {
      return ProxyInfo.of(proxyServer, int.parse(proxyPort));
    }
    return null;
  }

  ///mac设置代理地址
  @override
  Future<bool> _setSystemProxy(int port, bool sslSetting, String proxyPassDomains, {String host = '127.0.0.1'}) async {
    _hardwarePort = _hardwarePort ?? await hardwarePort();
    if (_hardwarePort == null || _hardwarePort!.isEmpty) {
      logger.e('hardwarePort is empty, cannot set system proxy');
      return false;
    }

    final quotedName = _shellQuote(_hardwarePort!);
    var bypass = proxyPassDomains.replaceAll(";", " ");
    if (bypass.isEmpty) {
      bypass = '""';
    }

    List<String> commands = [
      'networksetup -setwebproxy $quotedName $host $port',
      sslSetting == true ? 'networksetup -setsecurewebproxy $quotedName $host $port' : '',
      'networksetup -setproxybypassdomains $quotedName $bypass',
      'networksetup -setsocksfirewallproxystate $quotedName off',
    ];
    print("Running commands:\n${commands.where((c) => c.isNotEmpty).join('\n')}");
    var results = await _runProcess('bash', ['-c', _concatCommands(commands)]);
    logger.d('set proxyServer, name: $_hardwarePort, exitCode: ${results.exitCode}, stdout: ${results.stdout}');
    bool success = results.exitCode == 0;
    if (!success) {
      logger.e('setSystemProxy failed, stderr: ${results.stderr}');
      return setProxyWithAuth(commands);
    }
    return success;
  }

  ///设置Https代理
  @override
  Future<bool> _setSslProxyEnable(bool proxyEnable, port) async {
    var name = _hardwarePort ?? await hardwarePort();
    if (name.isEmpty) {
      logger.e('hardwarePort is empty, cannot set ssl proxy state');
      return false;
    }
    final quotedName = _shellQuote(name);

    List<String> commands = [
      proxyEnable
          ? 'networksetup -setsecurewebproxy $quotedName 127.0.0.1 $port'
          : 'networksetup -setsecurewebproxystate $quotedName off',
    ];

    var results = await _runProcess('bash', ['-c', _concatCommands(commands)]);
    bool success = results.exitCode == 0;
    if (!success) {
      logger.e('setSystemProxy failed, stderr: ${results.stderr}');
      return setProxyWithAuth(commands);
    }
    return success;
  }

  @override
  Future<void> apply(int port, bool ssl, String passDomains) async {
    if (!await _setSystemProxy(port, ssl, passDomains)) {
      throw StateError('Could not set the macOS system proxy');
    }
  }

  /// 交接到配置的外部代理，host 由调用方提供（可能是远程上游，不能写死回环地址）。
  Future<void> handoff(String host, int port, bool ssl, String passDomains) async {
    if (!await _setSystemProxy(port, ssl, passDomains, host: host)) {
      throw StateError('Could not hand off the macOS system proxy');
    }
  }

  @override
  Future<void> setHttps(bool enabled, int port) async {
    if (!await _setSslProxyEnable(enabled, port)) {
      throw StateError('Could not set the macOS HTTPS system proxy');
    }
  }

  ///mac获取当前网络名称
  static Future<String> hardwarePort() async {
    var name = await networkName();
    // Use a safer pipeline that avoids embedding awk's $2 (which complicates Dart string quoting).
    // This command finds the Device line, takes the following Hardware Port line, and extracts the part after ':'
    var cmd =
        'networksetup -listnetworkserviceorder | grep "Device: $name" -A 1 | grep "Hardware Port" | cut -d: -f2 | sed -n \'1p\'';
    var results = await Process.run('bash', ['-c', cmd]);
    var out = results.stdout.toString().trim();
    if (out.isEmpty) return '';
    // split on newlines or commas and take the first non-empty token
    var parts = out.split(RegExp(r"[\r\n,]+"));
    return parts.first.trim();
  }

  ///设置代理忽略地址
  @override
  Future<void> _setProxyPassDomains(String proxyPassDomains) async {
    _hardwarePort ??= await hardwarePort();
    if (_hardwarePort == null || _hardwarePort!.isEmpty) {
      logger.e('hardwarePort is empty, cannot set proxy bypass domains');
      throw StateError('Could not find the macOS network service');
    }
    final quotedName = _shellQuote(_hardwarePort!);
    var pass = proxyPassDomains.replaceAll(";", " ");
    if (pass.isEmpty) {
      pass = '""';
    }
    var results = await Process.run('bash', ['-c', 'networksetup -setproxybypassdomains $quotedName $pass']);
    logger.d('set proxyPassDomains, name: $_hardwarePort, exitCode: ${results.exitCode}, stdout: ${results.stdout}');
  }

  ///mac设置代理是否启用
  @override
  Future<void> _setProxyEnable(bool proxyEnable, bool sslSetting) async {
    var proxyMode = proxyEnable ? 'on' : 'off';
    _hardwarePort ??= await hardwarePort();
    if (_hardwarePort == null || _hardwarePort!.isEmpty) {
      logger.e('hardwarePort is empty, cannot set proxy enable state');
      return;
    }
    logger.d('set proxyEnable: $proxyEnable, name: $_hardwarePort');
    final quotedName = _shellQuote(_hardwarePort!);
    List<String> commands = [
      'networksetup -setwebproxystate $quotedName $proxyMode',
      sslSetting ? 'networksetup -setsecurewebproxystate $quotedName $proxyMode' : '',
    ];

    var results = await _runProcess('bash', ['-c', _concatCommands(commands)]);

    if (results.exitCode != 0 && !await setProxyWithAuth(commands)) {
      throw StateError('Could not disable the macOS system proxy: ${results.stderr}');
    }
  }

  Future<bool> setProxyWithAuth(List<String> commands) async {
    // 使用 quoted form of 确保 shell 指令被 AppleScript 正确转义
    final command = _concatCommands(commands).replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    final script = 'do shell script "$command" with administrator privileges';
    try {
      final result = await _runProcess('osascript', ['-e', script]);
      bool success = result.exitCode == 0;
      if (!success) {
        logger.e("操作失败或用户取消: ${result.stderr}");
      }
      return success;
    } catch (e) {
      logger.e("执行 AppleScript 出错: $e");
      return false;
    }
  }

  static String _concatCommands(List<String> commands) {
    return commands.where((element) => element.isNotEmpty).join(' && ');
  }
}

class WindowsSystemProxy extends SystemProxy {
  WindowsSystemProxy({Future<ProcessResult> Function(String, List<String>)? run}) : _runProcess = run ?? Process.run;

  final Future<ProcessResult> Function(String, List<String>) _runProcess;
  static const _handoffChannel = MethodChannel('com.proxypin/windows_proxy');

  @override
  Future<void> _setSystemProxy(int port, bool sslSetting, String proxyPassDomains) async {
    await _setProxyPassDomains(proxyPassDomains);
    // The ProxyManager wrapper returns before its platform call completes.
    await ProxyManagerPlatform.instance.setSystemProxy(
      sslSetting ? ProxyTypes.https : ProxyTypes.http,
      '127.0.0.1',
      port,
    );
  }

  Future<void> handoff(String host, int port, String proxyPassDomains) async {
    await _setProxyPassDomains(proxyPassDomains);
    // The plugin reports success even when a WinINet connection write fails.
    await _handoffChannel.invokeMethod<void>('handoff', <String, Object?>{'host': host, 'port': port});
  }

  /// 退出兜底：直接由原生侧关闭系统代理，Dart 层恢复失败时使用。
  Future<void> clearSystemProxy() async {
    await _handoffChannel.invokeMethod<void>('clearProxy');
  }

  ///设置windows代理是否启用
  @override
  Future<void> _setProxyEnable(bool proxyEnable, bool sslSetting) async {
    await _internetSettings('add', ['ProxyEnable', '/t', 'REG_DWORD', '/f', '/d', proxyEnable ? '1' : '0']);
  }

  ///获取系统代理
  @override
  Future<ProxyInfo?> _getSystemProxy(ProxyTypes types) async {
    var results = await _internetSettings('query', ['ProxyEnable']);

    var proxyEnableLine = results.split('\r\n').where((item) => item.contains('ProxyEnable')).first.trim();
    if (proxyEnableLine.substring(proxyEnableLine.length - 1) != '1') {
      return null;
    }

    return _internetSettings('query', ['ProxyServer'])
        .then((results) {
          var proxyServerLine = results.split('\r\n').where((item) => item.contains('ProxyServer')).firstOrNull;
          var proxyServerLineSplits = proxyServerLine?.split(RegExp(r"\s+"));

          if (proxyServerLineSplits == null || proxyServerLineSplits.length < 2) {
            return null;
          }

          var proxyLine = proxyServerLineSplits[proxyServerLineSplits.length - 1];
          if (proxyLine.startsWith("http://") || proxyLine.startsWith("https:///")) {
            proxyLine = proxyLine.replaceFirst("http://", "").replaceFirst("https:///", "");
          }

          var proxyServer = proxyLine.split(":")[0];
          var proxyPort = proxyLine.split(":")[1];
          logger.d("$proxyServer:$proxyPort");
          return ProxyInfo.of(proxyServer, int.parse(proxyPort));
        })
        .catchError((e) {
          logger.e('getSystemProxy error', error: e, stackTrace: StackTrace.current);
          return null;
        });
  }

  ///设置代理忽略地址
  @override
  Future<void> _setProxyPassDomains(String proxyPassDomains) async {
    var results = await _internetSettings('add', ['ProxyOverride', '/t', 'REG_SZ', '/d', proxyPassDomains, '/f']);
    logger.i('set proxyPassDomains, stdout: $results');
  }

  Future<String> _internetSettings(String cmd, List<String> args) async {
    final result = await _runProcess('reg', [
      cmd,
      'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings',
      '/v',
      ...args,
    ]);
    if (cmd == 'add' && result.exitCode != 0) {
      throw StateError('Could not set Windows ${args.first} (${result.exitCode}): ${result.stderr}');
    }
    return result.stdout.toString();
  }
}

class LinuxSystemProxy extends SystemProxy {
  LinuxSystemProxy({Map<String, String>? environment, Future<ProcessResult> Function(String, List<String>)? run})
    : _environment = environment ?? Platform.environment,
      _runProcess = run ?? Process.run;

  final Map<String, String> _environment;
  final Future<ProcessResult> Function(String, List<String>) _runProcess;

  static const String _schema = 'org.gnome.system.proxy';
  bool get _isKde => (_environment['XDG_CURRENT_DESKTOP'] ?? '').toUpperCase().split(':').contains('KDE');
  String get _kdePath => '${_environment['XDG_CONFIG_HOME'] ?? '${_environment['HOME']}/.config'}/kioslaverc';

  Future<String> _run(String tool, List<String> args) async {
    final result = await _runProcess(tool, args);
    if (result.exitCode != 0) {
      throw StateError('$tool ${args.first} failed (${result.exitCode}): ${result.stderr}');
    }
    if (result.stderr.toString().trim().isNotEmpty) {
      logger.w('$tool ${args.first}: ${result.stderr}');
    }
    return result.stdout.toString();
  }

  Future<String> _kdeCommand(String command, String key, List<String> args) async {
    for (final version in const ['6', '5']) {
      try {
        return await _run('$command$version', ['--file', _kdePath, '--group', 'Proxy Settings', '--key', key, ...args]);
      } on ProcessException catch (error) {
        if (error.errorCode != 2) {
          rethrow;
        }
      }
    }
    throw StateError('$command for Plasma 5 or 6 is unavailable');
  }

  Future<String?> _kdeRead(String key) async {
    const absent = '__proxypin_unset_proxy_key__';
    final raw = await _kdeCommand('kreadconfig', key, ['--default', absent]);
    final value = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    return value == absent ? null : value;
  }

  Future<void> _kdeWrite(String key, String? value) async {
    await _kdeCommand('kwriteconfig', key, [
      '--notify',
      if (value == null) '--delete' else ...['--', value],
    ]);
    if (await _kdeRead(key) != value) {
      throw StateError('KIO did not save $key');
    }
  }

  static const _mode = '$_schema|mode';
  static const _gnomeKeys = [
    '$_schema.http|host',
    '$_schema.http|port',
    '$_schema.http|enabled',
    '$_schema.https|host',
    '$_schema.https|port',
    _mode,
  ];
  static const _kdeKeys = ['httpProxy', 'httpsProxy', 'socksProxy', 'NoProxyFor', 'ProxyType'];
  static const _legacyGnomeKeys = [
    '$_schema|autoconfig-url',
    '$_schema|ignore-hosts',
    '$_schema.socks|host',
    '$_schema.socks|port',
  ];

  File get _backupFile {
    final home = _environment['HOME'];
    if (home == null || home.isEmpty) {
      throw StateError('Cannot locate the system proxy backup without HOME');
    }
    return File('$home/.proxypin/system_proxy_backup.json');
  }

  String? get backupPath => (_environment['HOME']?.isNotEmpty ?? false) ? _backupFile.path : null;

  Future<String> _gnomeRead(String key) async {
    return (await _run('gsettings', ['get', ...key.split('|')])).trim();
  }

  Future<void> _gnomeWrite(String key, String value) async {
    await _run('gsettings', ['set', ...key.split('|'), value]);
    if (await _gnomeRead(key) != value) {
      throw StateError('GSettings did not save $key');
    }
  }

  static Future<Map<String, dynamic>?> _readBackup(File file) async {
    try {
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } on PathNotFoundException {
      return null;
    }
  }

  Future<Map<String, String?>> _snapshotKio() async {
    if (_isKde) {
      try {
        await File(_kdePath).readAsBytes();
      } on PathNotFoundException {
        // A new KDE profile may not have a KIO configuration yet.
      }
    }
    return {for (final key in _kdeKeys) key: await _kdeRead(key)};
  }

  Future<Map<String, String>> _snapshotGSettings() async => {for (final key in _gnomeKeys) key: await _gnomeRead(key)};

  Future<void> _saveBackup(File file, Map<String, dynamic> snapshot) async {
    await file.parent.create(recursive: true);
    final staging = await file.parent.createTemp('system-proxy-');
    try {
      final temporary = await File('${staging.path}/backup.json').writeAsString(jsonEncode(snapshot), flush: true);
      await temporary.rename(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  void _validateBackup(Map<String, dynamic> data) {
    if (data.isEmpty ||
        data.values.any((value) => value is! Map<String, dynamic>) ||
        data.keys.any((key) => key != 'gsettings' && key != 'kioslaverc')) {
      throw const FormatException('Invalid system proxy backup');
    }
    final settings = data['gsettings'] as Map<String, dynamic>?;
    final kde = data['kioslaverc'] as Map<String, dynamic>?;
    if (settings != null &&
        (settings.isNotEmpty || kde == null || kde.isEmpty) &&
        (_gnomeKeys.any((key) => settings[key] is! String) ||
            _legacyGnomeKeys.any((key) => settings.containsKey(key) && settings[key] is! String))) {
      throw const FormatException('Incomplete GSettings proxy backup');
    }
    if (kde != null &&
        (kde.values.any((value) => value != null && value is! String) ||
            ((kde.isNotEmpty || settings == null || settings.isEmpty) &&
                _kdeKeys.any((key) => !kde.containsKey(key))))) {
      throw const FormatException('Invalid KIO proxy backup');
    }
  }

  Future<void> _restoreBackup(File file, Map<String, dynamic> data, {bool keepBackup = false}) async {
    _validateBackup(data);
    final settings = data['gsettings'] as Map<String, dynamic>?;
    final kde = data['kioslaverc'] as Map<String, dynamic>?;
    Object? gnomeError;
    StackTrace? gnomeStack;
    try {
      if (settings != null && settings.isNotEmpty) {
        for (final key in [..._legacyGnomeKeys.where(settings.containsKey), ..._gnomeKeys]) {
          final value = settings[key] as String;
          if (await _gnomeRead(key) != value) {
            await _gnomeWrite(key, value);
          }
        }
      }
    } catch (error, stack) {
      gnomeError = error;
      gnomeStack = stack;
    }
    if (kde != null && kde.isNotEmpty) {
      for (final key in _kdeKeys) {
        final value = kde[key] as String?;
        if (await _kdeRead(key) != value) {
          await _kdeWrite(key, value);
        }
      }
    }
    if (gnomeError != null) Error.throwWithStackTrace(gnomeError, gnomeStack!);
    if (!keepBackup) await file.delete();
    logger.i('system proxy settings restored');
  }

  @override
  Future<void> _setSystemProxy(int port, bool sslSetting, String proxyPassDomains) => enable(port, sslSetting);

  Future<void> enable(int port, bool sslSetting) async {
    final file = _backupFile;
    final previous = await _readBackup(file);
    if (previous != null) {
      await _restoreBackup(file, previous);
    }
    await _saveBackup(file, {'gsettings': await _snapshotGSettings(), if (_isKde) 'kioslaverc': await _snapshotKio()});

    await _applyWithBackup(file, '127.0.0.1', port, sslSetting, handoff: false);
  }

  /// Transfer ownership to the configured external proxy.
  Future<void> handoff(String host, int port, bool sslSetting) async {
    final file = _backupFile;
    final snapshot = await _readBackup(file);
    if (snapshot == null) throw StateError('Missing system proxy backup at ${file.path}');
    _validateBackup(snapshot);
    final needsGSettings = (snapshot['gsettings'] as Map<String, dynamic>?)?.isNotEmpty != true;
    final needsKio = _isKde && (snapshot['kioslaverc'] as Map<String, dynamic>?)?.isNotEmpty != true;
    if (needsGSettings || needsKio) {
      await _saveBackup(file, {
        ...snapshot,
        if (needsGSettings) 'gsettings': await _snapshotGSettings(),
        if (needsKio) 'kioslaverc': await _snapshotKio(),
      });
    }
    await _applyWithBackup(file, host, port, sslSetting, handoff: true);
  }

  Future<void> _applyWithBackup(File file, String host, int port, bool sslSetting, {required bool handoff}) async {
    try {
      final endpoint = HostAndPort.host(host, port);
      final address = endpoint.host;
      if (_isKde) {
        final urlHost = endpoint.isIPv6 && !address.startsWith('[') ? '[$address]' : address;
        final url = 'http://$urlHost:$port';
        await _kdeWrite('httpProxy', url);
        await _kdeWrite('httpsProxy', sslSetting ? url : null);
      }
      final gnomeHost = address.startsWith('[') && address.endsWith(']')
          ? address.substring(1, address.length - 1)
          : address;
      final value = "'${gnomeHost.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";
      await _gnomeWrite('$_schema.http|host', value);
      await _gnomeWrite('$_schema.http|port', '$port');
      await _gnomeWrite('$_schema.http|enabled', 'true');
      await _gnomeWrite('$_schema.https|host', sslSetting ? value : "''");
      await _gnomeWrite('$_schema.https|port', sslSetting ? '$port' : '0');
      if (_isKde) await _kdeWrite('ProxyType', '1');
      await _gnomeWrite(_mode, "'manual'");
      if (handoff) await file.delete();
    } catch (error) {
      try {
        final snapshot = await _readBackup(file);
        if (snapshot != null) await _restoreBackup(file, snapshot, keepBackup: handoff);
      } catch (rollbackError) {
        logger.e('system proxy rollback failed; backup at ${file.path}', error: rollbackError);
      }
      rethrow;
    }
  }

  @override
  Future<void> _setProxyEnable(bool proxyEnable, bool sslSetting) => restore();

  Future<void> restore({bool requireBackup = false}) async {
    final file = _backupFile;
    final snapshot = await _readBackup(file);
    if (snapshot != null) {
      await _restoreBackup(file, snapshot);
    } else if (requireBackup) {
      throw StateError('Missing system proxy backup at ${file.path}');
    }
  }

  ///linux 获取代理
  @override
  Future<ProxyInfo?> _getSystemProxy(ProxyTypes types) async {
    try {
      if (_isKde) {
        if (await _kdeRead('ProxyType') != '1') return null;
        final value = await _kdeRead('${types.name}Proxy');
        final uri = value == null ? null : Uri.tryParse(value.replaceFirst(' ', ':'));
        return uri != null && uri.host.isNotEmpty && uri.hasPort ? ProxyInfo.of(uri.host, uri.port) : null;
      }
      if (await _gnomeRead(_mode) != "'manual'") return null;
      final host = Strings.trimWrap(await _gnomeRead('$_schema.${types.name}|host'), "'");
      final port = int.tryParse(await _gnomeRead('$_schema.${types.name}|port'));
      return host.isNotEmpty && port != null && port > 0 ? ProxyInfo.of(host, port) : null;
    } on StateError catch (error) {
      logger.w('Could not read the Linux system proxy: $error');
      return null;
    }
  }
}

void main() async {
  // single instance
  ProxyManager manager = ProxyManager();
  // set a http proxy
  await manager.setAsSystemProxy(ProxyTypes.http, "127.0.0.1", 1087);
}
