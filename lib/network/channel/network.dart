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
import 'dart:typed_data';

import 'package:proxypin/native/process_info.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/channel/channel_dispatcher.dart';
import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/components/manager/client_cert_manager.dart';
import 'package:proxypin/network/handle/relay_handle.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/mqtt/protocol_sniffer.dart';
import 'package:proxypin/network/socks/socks5.dart';
import 'package:proxypin/network/util/attribute_keys.dart';
import 'package:proxypin/network/util/cert/emudhra.dart';
import 'package:proxypin/network/util/cert/legacy_chain_selector.dart';
import 'package:proxypin/network/util/client_hello.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:proxypin/network/util/tls.dart';

import '../bin/listener.dart';
import 'host_port.dart';

abstract class Network {
  late Function _channelInitializer;

  Network initChannel(void Function(Channel channel) initializer) {
    _channelInitializer = initializer;
    return this;
  }

  Channel listen(Channel channel, ChannelContext channelContext) {
    _channelInitializer.call(channel);
    channel.dispatcher.channelActive(channelContext, channel);

    channel.readSubscription = channel.socket.listen((data) => onEvent(data, channelContext, channel),
        onError: (error, StackTrace trace) =>
            channel.dispatcher.exceptionCaught(channelContext, channel, error, trace: trace),
        onDone: () => channel.dispatcher.channelInactive(channelContext, channel));

    channel.socket.done.onError((error, StackTrace trace) {
      logger.e('[${channelContext.clientChannel?.id}] socket done error', error: error, stackTrace: trace);
      channel.dispatcher.exceptionCaught(channelContext, channel, error, trace: trace);
    });
    return channel;
  }

  Future<void> onEvent(Uint8List data, ChannelContext channelContext, Channel channel);

  /// 转发请求
  void relay(Channel clientChannel, Channel remoteChannel) {
    var rawCodec = RawCodec();
    clientChannel.dispatcher.channelHandle(rawCodec, RelayHandler(remoteChannel));
    remoteChannel.dispatcher.channelHandle(rawCodec, RelayHandler(clientChannel));
  }
}

class Server extends Network {
  Configuration configuration;

  late ServerSocket serverSocket;
  bool isRunning = false;
  EventListener? listener;
  StreamSubscription? serverSubscription;
  final List<Channel> _connections = [];
  Timer? _connectionCleanupTimer;

  Server(this.configuration, {this.listener});

  Future<ServerSocket> bind(int port) async {
    final address = configuration.bindLocalOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4;
    serverSocket = await ServerSocket.bind(address, port);
    serverSubscription = serverSocket.listen((socket) {
      var channel = Channel(socket);
      _connections.add(channel);

      socket.done.whenComplete(() => _connections.remove(channel)).onError((_, __) {});

      ChannelContext channelContext = ChannelContext();
      channelContext.clientChannel = channel;
      channelContext.listener = listener;
      listen(channel, channelContext);
    }, onError: (error, StackTrace trace) {
      logger.e('server socket listen error on port $port', error: error, stackTrace: trace);
    });
    isRunning = true;
    _connectionCleanupTimer = Timer.periodic(const Duration(seconds: 120), (timer) {
      if (!isRunning) {
        timer.cancel();
        _connectionCleanupTimer = null;
        return;
      }
      cleanupConnections();
    });
    return serverSocket;
  }

  Future<ServerSocket> stop() async {
    if (!isRunning) return serverSocket;
    isRunning = false;
    for (var channel in _connections) {
      if (channel.isClosed) continue;
      try {
        logger.d('Closing socket: ${channel.remoteSocketAddress.host}:${channel.remoteSocketAddress.port}');
        channel.close();
      } catch (e) {
        logger.e('Error closing socket: $e');
      }
    }
    _connections.clear();
    //关闭监听
    serverSubscription?.cancel();
    serverSubscription = null;
    await serverSocket.close();
    _connectionCleanupTimer?.cancel();
    _connectionCleanupTimer = null;
    return serverSocket;
  }

  void cleanupConnections() {
    _connections.removeWhere((channel) {
      if (channel.isClosed) {
        logger.i('Cleaning up closed channel: ${channel.remoteSocketAddress.host}:${channel.remoteSocketAddress.port}');
        return true;
      }
      return false;
    });
  }

  @override
  Future<void> onEvent(Uint8List data, ChannelContext channelContext, Channel channel) async {
    //手机扫码转发远程地址
    if (configuration.remoteHost != null) {
      channelContext.putAttribute(AttributeKeys.remote, HostAndPort.of(configuration.remoteHost!));
    }

    //外部代理信息
    if (configuration.externalProxy?.enabled == true) {
      ProxyInfo externalProxy = configuration.externalProxy!;
      channelContext.putAttribute(AttributeKeys.proxyInfo, externalProxy);

      if (externalProxy.capturePacket == false) {
        //不抓包直接转发
        channelContext.putAttribute(AttributeKeys.remote, HostAndPort.host(externalProxy.host, externalProxy.port!));
      }
    }

    // h2c一旦确认，后续TCP分片始终属于HTTP/2，不能再嗅探成TLS/SOCKS。
    // 过滤域名仍由HTTP处理器跳过记录，不在HPACK已重编码后切换为裸转发。
    if (channelContext.isHttp2PriorKnowledge) {
      channel.dispatcher.channelRead(channelContext, channel, data);
      return;
    }

    HostAndPort? hostAndPort = channelContext.host;

    //黑名单 或 没开启https 直接转发
    if ((HostFilter.filter(hostAndPort?.host)) || (hostAndPort?.isSsl() == true && configuration.enableSsl == false)) {
      var remoteChannel = channelContext.serverChannel ??
          await channelContext.connectServerChannel(hostAndPort!, RelayHandler(channel));
      relay(channel, remoteChannel);
      channel.dispatcher.channelRead(channelContext, channel, data);
      return;
    }

    final isTlsPrefix = data.isNotEmpty &&
        data[0] == 0x16 &&
        (data.length < 2 || data[1] == 0x03) &&
        (data.length < 3 || data[2] <= 0x03);

    //ssl握手
    if (hostAndPort?.isSsl() == true ||
        TLS.isTLSClientHello(data) ||
        channel.tlsHandshakeBuffer != null ||
        isTlsPrefix) {
      final buffer = channel.tlsHandshakeBuffer ??= BytesBuilder();
      buffer.add(data);

      // ClientHello 可能因 MTU/MSS 拆成多个 TCP 读事件。首条 TLS 记录未到齐时
      // 不能升级，也不能把半截数据交给 HTTP 解码器，等待后续分片即可。
      final bufferedLength = buffer.length;
      if (bufferedLength < 5) return;
      final header = buffer.toBytes();
      if (header[0] == 0x16) {
        final recordLength = 5 + ((header[3] << 8) | header[4]);
        if (bufferedLength < recordLength) return;
      }

      data = buffer.takeBytes();
      channel.tlsHandshakeBuffer = null;
      ssl(channelContext, channel, data);
      return;
    }

    //socks5
    if (configuration.enableSocks5 && Socks5.isSocks5(data) && channel.dispatcher.handler is! SocksServerHandler) {
      channel.dispatcher.channelHandle(RawCodec(),
          SocksServerHandler(channel.dispatcher.decoder, channel.dispatcher.encoder, channel.dispatcher.handler));
    }

    channel.dispatcher.channelRead(channelContext, channel, data);
  }

  /// ssl握手
  void ssl(ChannelContext channelContext, Channel channel, Uint8List data) async {
    // 等待上游 TLS 和证书期间，明文订阅不能继续把后续分片送入 ssl()。
    // SecureSocket.secureServer 会接管该订阅；仅不解密转发时需要恢复。
    channel.pauseRead();
    var hostAndPort = channelContext.host;
    final ProxyInfo? socksProxy = channelContext.getAttribute(AttributeKeys.socks5Proxy);
    String? serviceName = TLS.getDomain(data) ?? hostAndPort?.host ?? socksProxy?.host;
    Channel? remoteChannel;
    var usingBoringfailCertificate = false;

    // 在任何 await 之前固定本次连接的模式和 CONNECT UA，避免配置更新或后续请求造成串用。
    final configuredChain = configuration.emudhraChain;
    final boringfailEnabled = configuration.boringfail;
    final connectRequest = channelContext.currentRequest;
    final connectUserAgent = configuredChain == EmudhraChains.auto &&
            connectRequest != null &&
            connectRequest.method == HttpMethod.connect
        ? connectRequest.headers.get('User-Agent')
        : null;
    TlsClientHello? clientHello;
    if (configuredChain == EmudhraChains.auto) {
      clientHello = TlsClientHello.parse(data);
    }
    final selectedChainId = LegacyChainSelector.resolve(configuredChain,
        clientHello: clientHello, userAgent: connectUserAgent);
    if (configuredChain == EmudhraChains.auto) {
      logger.d('[${channelContext.clientChannel?.id}] $serviceName auto legacy chain: '
          '${selectedChainId ?? 'normal'}, ja3: ${clientHello?.ja3Hash ?? 'unavailable'}, '
          'ua: ${connectUserAgent == null ? 'absent' : 'present'}');
    }

    try {
      bool isHttp = true;

      if (hostAndPort == null) {
        var domain = serviceName;
        // SNI 只提供主机名，目标端口由 SOCKS5 CONNECT 指定。
        var port = socksProxy?.port ?? 443;

        if (domain == null) {
          var remote = await ProcessInfoPlugin.getRemoteAddressByPort(channel.remoteSocketAddress.port);
          domain = remote?.host;
          port = remote?.port ?? port;
          serviceName = domain;

          // DNS over HTTPS
          if (remote?.port == 853 && TLS.supportProtocols(data)?.contains("http/1.1") == false) {
            isHttp = false;
          }
        }

        hostAndPort = HostAndPort.host(domain!, port, scheme: HostAndPort.httpsScheme);
      }

      hostAndPort.scheme = HostAndPort.httpsScheme;
      channelContext.putAttribute(AttributeKeys.domain, hostAndPort.host);

      remoteChannel = channelContext.serverChannel;

      if (!isHttp || HostFilter.filter(hostAndPort.host) || !configuration.enableSsl) {
        // hostAndPort 的主机可能来自 SNI，TCP 落点仍以 SOCKS5 CONNECT 目标为准。
        final connectTarget = channelContext.resolveConnectTarget(hostAndPort);
        remoteChannel =
            remoteChannel ?? await channelContext.connectServerChannel(connectTarget, RelayHandler(channel));
        relay(channel, remoteChannel);
        channel.dispatcher.channelRead(channelContext, channel, data);
        channel.resumeRead();
        return;
      }

      if (remoteChannel != null && !remoteChannel.isSsl) {
        var supportProtocols = configuration.enabledHttp2 ? TLS.supportProtocols(data) : ['http/1.1'];
        // 与转发路径一致：含 h2 时带上 http/1.1 兜底，让 h1-only 上游显式选择
        if (supportProtocols?.contains('h2') == true && supportProtocols?.contains('http/1.1') == false) {
          supportProtocols = [...supportProtocols!, 'http/1.1'];
        }
        if (supportProtocols?.isEmpty == true) supportProtocols = null;
        await remoteChannel.startSecureSocket(channelContext, host: serviceName, supportedProtocols: supportProtocols);
      }

      //ssl自签证书
      var certificateResult = await CertificateManager.getCertificateContextWithMode(serviceName!,
          chainId: selectedChainId, boringfail: boringfailEnabled, port: hostAndPort.port);
      var certificate = certificateResult.context;
      usingBoringfailCertificate = certificateResult.boringfail;
      var selectedProtocol = remoteChannel?.selectedProtocol;

      final offeredProtocols = TLS.supportProtocols(data);
      List<String>? supportedProtocols;
      if (selectedProtocol != null) {
        supportedProtocols = [selectedProtocol];
      } else if (remoteChannel != null && remoteChannel.isSsl) {
        // 上游已完成握手但未选择 ALPN（h1-only 服务器/中间盒）：
        // 优先让客户端也走 HTTP/1.1，端到端协议一致，避免协议转换；
        // 客户端只提供 h2 时原样提供，由 h2<->h1 转换层桥接。
        final nonH2 = offeredProtocols?.where((p) => p != 'h2' && p != 'h2-14').toList();
        supportedProtocols = (nonH2?.isNotEmpty == true) ? nonH2 : offeredProtocols;
      } else {
        supportedProtocols = offeredProtocols?.isNotEmpty == true
            ? (configuration.enabledHttp2
                ? offeredProtocols
                : offeredProtocols!.where((protocol) => protocol != 'h2').toList())
            : ['http/1.1'];
      }
      if (supportedProtocols?.isEmpty == true) supportedProtocols = null;

      if (supportedProtocols != null) certificate.setAlpnProtocols(supportedProtocols, true);

      final httpDecoder = channel.dispatcher.decoder;
      final httpEncoder = channel.dispatcher.encoder;
      final httpHandler = channel.dispatcher.handler;
      channel.dispatcher.channelHandle(RawCodec(),
          ProtocolSniffer(hostAndPort, serviceName, httpDecoder, httpEncoder, httpHandler));

      //处理客户端ssl握手
      var secureSocket = await SecureSocket.secureServer(channel.socket, certificate,
          bufferedData: data, supportedProtocols: supportedProtocols);

      channel.serverSecureSocket(secureSocket, channelContext);
      remoteChannel?.listen(channelContext);

      if (selectedProtocol != secureSocket.selectedProtocol) {
        logger.i(
            '[${channelContext.clientChannel?.id}] $hostAndPort ssl handshake done, clientSelectedProtocol: ${secureSocket.selectedProtocol}, serverSelectedProtocols: $supportedProtocols');
      }
    } catch (error, trace) {
      logger.e('[${channelContext.clientChannel?.id}] $hostAndPort ssl error', error: error, stackTrace: trace);

      //客户端ssl验证失败时, 拉取远程服务器真实证书重新生成叶子证书, 客户端重连后即可通过校验
      if (error is TlsException && serviceName != null && !usingBoringfailCertificate) {
        try {
          var refreshed = await CertificateManager.generateByRemoteCert(
              serviceName, remoteChannel?.peerCertificate,
              chainId: selectedChainId);
          if (refreshed) {
            logger.i('[${channelContext.clientChannel?.id}] $serviceName regenerate certificate by remote cert');
          }
        } catch (ignore) {
          /*ignore*/
        }
      }

      try {
        channelContext.processInfo ??=
            await ProcessInfoUtils.getProcessByPort(channel.remoteSocketAddress, hostAndPort?.domain ?? 'unknown');
      } catch (ignore) {
        /*ignore*/
      }

      channelContext.host ??= hostAndPort;
      channel.dispatcher.exceptionCaught(channelContext, channel, error, trace: trace);
    }
  }
}

class Client extends Network {
  /// IPv6 地址在传给 [Socket.connect]/[SecureSocket.connect] 前需去掉方括号, 否则无法解析连接
  static String _stripIPv6Brackets(String host) {
    if (host.startsWith('[') && host.endsWith(']')) {
      return host.substring(1, host.length - 1);
    }
    return host;
  }

  Future<Channel> connect(HostAndPort hostAndPort, ChannelContext channelContext,
      {Duration timeout = const Duration(seconds: 3)}) async {
    String host = _stripIPv6Brackets(hostAndPort.host);

    // logger.d('Connecting to $host:${hostAndPort.port}');
    return Socket.connect(host, hostAndPort.port, timeout: timeout).then((socket) {
      if (socket.address.type != InternetAddressType.unix) {
        socket.setOption(SocketOption.tcpNoDelay, true);
      }
      var channel = Channel(socket);
      channelContext.serverChannel = channel;
      return listen(channel, channelContext);
    });
  }

  /// ssl连接
  Future<Channel> secureConnect(HostAndPort hostAndPort, ChannelContext channelContext) async {
    SecurityContext? context = await ClientCertManager.securityContextForHost(hostAndPort.host);
    return SecureSocket.connect(_stripIPv6Brackets(hostAndPort.host), hostAndPort.port,
        context: context, timeout: const Duration(seconds: 3), onBadCertificate: (certificate) => true).then((socket) {
      var channel = Channel(socket);
      channelContext.serverChannel = channel;
      return listen(channel, channelContext);
    });
  }

  @override
  Future<void> onEvent(Uint8List data, ChannelContext channelContext, Channel channel) async {
    channel.dispatcher.channelRead(channelContext, channel, data);
  }
}
