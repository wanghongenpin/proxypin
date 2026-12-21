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

import 'dart:async';
import 'dart:io';

import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/components/global_replace.dart';
import 'package:proxypin/network/components/hosts.dart';
import 'package:proxypin/network/components/interceptor.dart';
import 'package:proxypin/network/components/network_condition.dart';
import 'package:proxypin/network/components/manager/client_cert_manager.dart';
import 'package:proxypin/network/components/report_server_interceptor.dart';
import 'package:proxypin/network/components/request_block.dart';
import 'package:proxypin/network/components/request_rewrite.dart';
import 'package:proxypin/network/components/script.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/utils/platform.dart';

import '../components/request_map.dart';
import '../http/codec.dart';
import '../channel/network.dart';
import '../util/logger.dart';
import '../util/system_proxy.dart';
import 'listener.dart';

import 'package:proxypin/network/components/request_breakpoint.dart';

Future<void> main() async {
  var configuration = await Configuration.instance;
  ProxyServer(configuration).start();
}

/// 代理服务器
class ProxyServer {
  static ProxyServer? current;

  //socket服务
  Server? server;

  //请求事件监听
  List<EventListener> listeners = [];

  //配置
  final Configuration configuration;
  final SystemProxy? _systemProxy;
  bool _systemProxyActive = false;
  bool _secureProxyTouched = false;
  bool _macProxySsl;

  Future<void> _lifecycle = Future.value();

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _lifecycle.then((_) => operation());
    _lifecycle = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  ProxyServer(this.configuration, {SystemProxy? systemProxy})
    : _macProxySsl = configuration.enableSsl,
      _systemProxy = systemProxy ?? (Platforms.isDesktop() ? SystemProxy.instance : null) {
    current = this;
  }

  //是否启动
  bool get isRunning => server?.isRunning ?? false;

  ///是否启用https抓包
  bool get enableSsl => configuration.enableSsl;

  int get port => configuration.port;

  String? get systemProxyBackupPath => switch (_systemProxy) {
    final LinuxSystemProxy proxy => proxy.backupPath,
    _ => null,
  };

  set enableSsl(bool enableSsl) {
    configuration.enableSsl = enableSsl;
    if (_systemProxy is! MacSystemProxy) return;
    unawaited(
      _serialize(() async {
        _macProxySsl = enableSsl;
        if (!isRunning || !_systemProxyActive || !configuration.enableSystemProxy) return;
        _secureProxyTouched |= enableSsl;
        await _systemProxy.setHttps(enableSsl, server!.serverSocket.port);
      }).catchError((Object error, StackTrace stack) {
        logger.e('set HTTPS system proxy failed', error: error, stackTrace: stack);
      }),
    );
  }

  /// 启动代理服务
  Future<Server> start() => _serialize(_start);

  Future<Server> _start() async {
    if (isRunning) {
      return this.server!;
    }
    Server server = Server(configuration, listener: CombinedEventListener(listeners));

    await GlobalReplaceInterceptor.instance.ensureLoaded();

    List<Interceptor> interceptors = [
      Hosts(),
      RequestMapInterceptor.instance,
      RequestRewriteInterceptor.instance,
      GlobalReplaceInterceptor.instance,
      ScriptInterceptor(),
      RequestBlockInterceptor(),
      RequestBreakpointInterceptor.instance, // Register the interceptor
      NetworkConditionInterceptor.instance,
      ReportServerInterceptor(),
    ];

    interceptors.sort((a, b) => a.priority.compareTo(b.priority));

    server.initChannel((channel) {
      channel.dispatcher.handle(
        HttpRequestCodec(),
        HttpResponseCodec(),
        HttpProxyChannelHandler(listener: CombinedEventListener(listeners), interceptors: interceptors),
      );
    });

    await server.bind(port);
    logger.i("listen on $port");
    this.server = server;
    if (configuration.enableSystemProxy) {
      try {
        await _enableSystemProxy();
      } catch (e) {
        logger.w('enable system proxy failed: $e');
      }
    }

    //初始化证书
    CertificateManager.initCAConfig();
    ClientCertManager.preload();
    return server;
  }

  /// Close active external client sockets when VPN/Root capture stops (#1008, #993, #674).
  void closeNonLoopbackConnections() {
    server?.closeNonLoopbackConnections();
  }

  /// 停止代理服务
  Future<Server?> stop() => _serialize(_stop);

  Future<Server?> _stop({bool handoff = true}) async {
    await _disableSystemProxy(handoff: handoff);
    if (!isRunning) {
      return server;
    }

    logger.i("stop on $port");
    await server?.stop();
    return server;
  }

  /// 设置系统代理
  Future<void> setSystemProxyEnable(bool enable) => _serialize(() async {
    if (enable && isRunning && !_systemProxyActive) {
      await _enableSystemProxy();
    } else if (!enable) {
      await _disableSystemProxy();
    }
    configuration.enableSystemProxy = enable;
  });

  Future<void> _enableSystemProxy() async {
    final proxy = _systemProxy;
    if (proxy == null) return;
    final ssl = proxy is MacSystemProxy ? _macProxySsl : enableSsl;
    if (proxy is MacSystemProxy) {
      // A multi-command networksetup call can change HTTP before HTTPS fails.
      _systemProxyActive = true;
      _secureProxyTouched |= ssl;
    }
    await proxy.apply(server!.serverSocket.port, ssl, configuration.proxyPassDomains);
    _systemProxyActive = true;
  }

  Future<void> _disableSystemProxy({bool handoff = true}) async {
    final proxy = _systemProxy;
    if (proxy == null) return;
    final external = configuration.externalProxy;
    if (_systemProxyActive && handoff && external?.enabled == true) {
      final externalPort = external!.port!;
      if (proxy is LinuxSystemProxy) {
        await proxy.handoff(external.host, externalPort, enableSsl);
      } else if (proxy is WindowsSystemProxy) {
        await proxy.handoff(external.host, externalPort, configuration.proxyPassDomains);
      } else if (proxy is MacSystemProxy) {
        final ssl = _macProxySsl;
        if (_secureProxyTouched && !ssl) {
          await proxy.setHttps(false, port);
        }
        await proxy.handoff(external.host, externalPort, ssl, configuration.proxyPassDomains);
      }
    } else if (proxy is LinuxSystemProxy) {
      // Linux may have a snapshot left by a failed activation or a previous process.
      await proxy.restore(requireBackup: _systemProxyActive);
    } else if (_systemProxyActive) {
      await proxy.disable(_secureProxyTouched);
    }
    _systemProxyActive = false;
    _secureProxyTouched = false;
  }

  /// 退出时的原生兜底清理：Dart 层恢复系统代理失败、用户仍确认退出后调用（目前仅 Windows）。
  /// 正常停止/交接路径不走这里，避免误清外部代理交接结果。
  Future<void> clearSystemProxyNative() async {
    final proxy = _systemProxy;
    if (proxy is WindowsSystemProxy) {
      await proxy.clearSystemProxy();
    }
  }

  /// 重新绑定监听：系统代理清理失败不能阻断套接字切换。
  /// 失败时保留 _systemProxyActive 和备份，下一次 stop/退出仍会重试恢复代理设置。
  Future<void> _rebind() async {
    try {
      await _stop(handoff: false);
    } catch (error) {
      logger.w('system proxy cleanup failed during restart, rebinding anyway', error: error);
    }
    // _stop 在代理清理处中断时监听尚未关闭，这里补上，否则 _start 会因 isRunning 直接空转。
    if (isRunning) {
      await server?.stop();
    }
    await _start();
  }

  /// 重启代理服务
  Future<void> restart() => _serialize(_rebind);

  ///检查是否监听端口 没有监听则启动
  Future<void> retryBind({bool onlyIfRunning = false}) => _serialize(() async {
    if (onlyIfRunning && !isRunning) return;
    try {
      final socket = await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 350));
      socket.destroy();
    } catch (e) {
      logger.d('端口未被占用，尝试重新绑定 $port');
      await _rebind();
    }
  });

  ///添加监听器
  void addListener(EventListener listener) {
    listeners.add(listener);
  }

  ///移除监听器
  void removeListener(EventListener listener) {
    listeners.remove(listener);
  }
}
