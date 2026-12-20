import 'dart:convert';

import 'package:proxypin/network/bin/listener.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/components/interceptor.dart';
import 'package:proxypin/network/components/manager/request_rewrite_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/network/components/request_rewrite.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/network/http/http_headers.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/proxy_helper.dart';
import 'package:proxypin/network/util/attribute_keys.dart';
import 'package:proxypin/network/util/uri.dart';
import 'package:proxypin/utils/ip.dart';

/// http请求处理器
class HttpProxyChannelHandler extends ChannelHandler<HttpRequest> {
  EventListener? listener;

  final List<Interceptor> interceptors;

  HttpProxyChannelHandler({this.listener, required this.interceptors});

  @override
  Future<void> channelRead(ChannelContext channelContext, Channel channel, HttpRequest msg) async {
    //下载证书
    if (msg.uri == 'http://proxy.pin/ssl' || msg.requestUrl == 'http://127.0.0.1:${channel.socket.port}/ssl') {
      ProxyHelper.crtDownload(channelContext, channel, msg);
      return;
    }
    //请求本服务
    if (((await localIps()).contains(msg.hostAndPort?.host) || '127.0.0.1' == msg.hostAndPort?.host) &&
        msg.hostAndPort?.port == channel.socket.port) {
      ProxyHelper.localRequest(channelContext, msg, channel, listener: listener);
      return;
    }

    //代理转发请求
    try {
      await forward(channelContext, channel, msg).catchError((error, trace) {
        exceptionCaught(channelContext, channel, error, trace: trace);
      });
    } catch (error, trace) {
      exceptionCaught(channelContext, channel, error, trace: trace);
    }
  }

  @override
  void exceptionCaught(ChannelContext channelContext, Channel channel, error, {StackTrace? trace}) {
    super.exceptionCaught(channelContext, channel, error, trace: trace);
    ProxyHelper.exceptionHandler(channelContext, channel, listener, channelContext.currentRequest, error);
    for (var interceptor in interceptors) {
      interceptor.onError(channelContext.currentRequest, error, trace);
    }
  }

  @override
  void channelInactive(ChannelContext channelContext, Channel channel) {
    if (identical(channel, channelContext.clientChannel)) {
      channelContext.clientInactive = true;
      // 重定向上游使用独立 context，不会出现在 serverChannel 中。
      channelContext.closeAuxiliaryChannels();
    }
    Channel? remoteChannel = channelContext.serverChannel;
    remoteChannel?.close();
    // log.d("[${channel.id}] close  ${channel.error}");
  }

  /// 转发请求
  Future<void> forward(ChannelContext channelContext, Channel channel, HttpRequest httpRequest) async {
    // log.d("[${channel.id}] ${httpRequest.method.name} ${httpRequest.requestUrl}");
    //获取远程连接
    Channel? remoteChannel;

    if (channel.error != null) {
      final tryRewriteHandler =
          await _tryHandleRewriteResponseOnConnectFailure(channelContext, channel, httpRequest, channel.error);
      if (!tryRewriteHandler) {
        ProxyHelper.exceptionHandler(channelContext, channel, listener, httpRequest, channel.error);
        return;
      }
    } else {
      try {
        remoteChannel = await _getRemoteChannel(channelContext, channel, httpRequest);
      } catch (error, stackTrace) {
        log.e("[${channel.id}] 连接异常 ${httpRequest.method.name} ${httpRequest.requestUrl}",
            error: error, stackTrace: stackTrace);
        if (httpRequest.method == HttpMethod.connect) {
          channel.error = error; //记录异常
          //https代理新建connect连接请求 返回ok 会继续发起正常请求 可以获取到请求内容
          await channel.write(
              channelContext,
              HttpResponse(HttpStatus.ok.reason('Connection established'),
                  protocolVersion: httpRequest.protocolVersion));
          return;
        } else {
          final tryRewriteHandler =
              await _tryHandleRewriteResponseOnConnectFailure(channelContext, channel, httpRequest, error);
          if (!tryRewriteHandler) {
            rethrow;
          }
        }
      }
    }

    //实现抓包代理转发
    if (httpRequest.method != HttpMethod.connect) {
      // log.d(
      //     "[${channel.id}] streamId:${httpRequest.streamId ?? ''} ${httpRequest.protocolVersion}  ${httpRequest.method.name} ${httpRequest.requestUrl}");
      if (HostFilter.filter(httpRequest.hostAndPort?.host)) {
        if (remoteChannel != null) await channelContext.writeForwardedRequest(remoteChannel, httpRequest);
        return;
      }

      HttpRequest? request = httpRequest;

      //拦截器
      for (var interceptor in interceptors) {
        request = await interceptor.onRequest(request!);
        if (request == null) {
          listener?.onRequest(channel, httpRequest);
          channel.close();
          remoteChannel?.close();
          return;
        }
      }
      channelContext.currentRequest = request;

      listener?.onRequest(channel, request!);

      for (var interceptor in interceptors) {
        var response = await interceptor.execute(request!);
        if (response != null) {
          listener?.onResponse(channelContext, response);
          if (request.protocolVersion == 'HTTP/2') {
            response.streamId ??= request.streamId;
            await channel.write(channelContext, response);
          } else {
            channel.writeAndClose(channelContext, response);
          }
          return;
        }
      }

      //重定向
      var uri = request!.domainPath;
      String? redirectUrl =
          await (RequestRewriteInterceptor.instance).getRedirectRule(uri, method: request.method);
      if (redirectUrl?.isNotEmpty == true) {
        await redirect(channelContext, channel, request, redirectUrl!);
        return;
      }

      //http1 直接请求  不需要携带域名
      if ((remoteChannel != null && !remoteChannel.useProxy) &&
          request.protocolVersion == HttpMessage.http1Version &&
          request.uri.startsWith(HostAndPort.httpScheme)) {
        final requestUri = request.requestUri;
        if (requestUri != null) {
          request.uri = "${requestUri.path}${requestUri.hasQuery ? '?${requestUri.query}' : ''}";
        }
      }
      if (remoteChannel != null) await channelContext.writeForwardedRequest(remoteChannel, request);
    }
  }

  Future<bool> _tryHandleRewriteResponseOnConnectFailure(
      ChannelContext channelContext, Channel clientChannel, HttpRequest request, dynamic error) async {
    final manager = await RequestRewriteManager.instance;
    final rewriteRule = manager.getRewriteRule(
        request.requestUrl, [RuleType.responseReplace, RuleType.responseUpdate],
        method: request.method);
    if (rewriteRule == null) {
      return false;
    }

    final message = error.toString();
    final body = utf8.encode(message);
    final response = HttpResponse(HttpStatus.newStatus(502, message), protocolVersion: request.protocolVersion)
      ..request = request
      ..body = body
      ..headers.contentType = 'text/plain'
      ..headers.contentLength = body.length;

    log.d(
        "[${clientChannel.id}] tryHandleRewriteResponseOnConnectFailure for ${request.requestUrl} with rule ${rewriteRule.url} error: $error");
    var proxyHandler = HttpResponseProxyHandler(clientChannel, interceptors, listener: listener);
    await proxyHandler.channelRead(channelContext, clientChannel, response);
    return true;
  }

  //重定向
  Future<void> redirect(
      ChannelContext channelContext, Channel channel, HttpRequest httpRequest, String redirectUrl) async {
    var proxyHandler = HttpResponseProxyHandler(channel, interceptors, listener: listener);

    var redirectUri = UriBuild.build(redirectUrl, params: httpRequest.queries.isEmpty ? null : httpRequest.queries);
    log.d("[${channel.id}] 重定向 $redirectUri");

    if (redirectUri.isScheme('https')) {
      httpRequest.uri = redirectUri.path + (redirectUri.hasQuery ? '?${redirectUri.query}' : '');
    } else {
      httpRequest.uri = redirectUri.toString();
    }
    httpRequest.headers.host = '${redirectUri.host}${redirectUri.hasPort ? ':${redirectUri.port}' : ''}';

    // 重定向目标可能是另一个 host，不能复用或覆盖原连接的 serverChannel：
    // 否则同一客户端后续发往原 host 的请求会被写到重定向通道（#1058）。
    final redirectContext = channelContext.createAuxiliaryContext(httpRequest);
    final h2Client = httpRequest.protocolVersion == 'HTTP/2' ||
        channelContext.clientChannel?.selectedProtocol == 'h2' ||
        channelContext.clientChannel?.selectedProtocol == 'h2-14';
    if (h2Client && channelContext.isHttp2Translation) {
      // 上游 h1 的翻译场景还没有真实 h2 SETTINGS 可转发；重定向绕过了
      // writeForwardedRequest 的常规前言流程，这里补上。主 context 的粘性
      // 标记保证同一连接只发送一次。h2 上游和 h2c 已有自己的初始 SETTINGS。
      await channelContext.sendTranslationServerPreface();
    }
    final Channel redirectChannel;
    try {
      redirectChannel = await HttpClients.connect(redirectUri, proxyHandler, redirectContext);
    } catch (error) {
      redirectContext.serverChannel?.close();
      rethrow;
    }
    if (channelContext.clientInactive || channel.isClosed) {
      redirectChannel.close();
      return;
    }

    channelContext.addAuxiliaryChannel(redirectChannel);
    redirectContext.putAttribute(channel.id, redirectChannel);
    redirectContext.putAttribute(redirectChannel.id, channel);
    redirectChannel.socket.done.whenComplete(() {
      channelContext.removeAuxiliaryChannel(redirectChannel);
    }).ignore();
    await redirectChannel.write(redirectContext, httpRequest);
  }

  /// 获取远程连接
  Future<Channel> _getRemoteChannel(
      ChannelContext channelContext, Channel clientChannel, HttpRequest httpRequest) async {
    //客户端连接 作为缓存
    Channel? remoteChannel = await channelContext.readyServerChannel;
    if (remoteChannel != null) {
      return remoteChannel;
    }

    var hostAndPort = httpRequest.hostAndPort ?? getHostAndPort(httpRequest);
    channelContext.host = hostAndPort;

    //远程转发
    HostAndPort? remote = channelContext.getAttribute(AttributeKeys.remote);
    //外部代理
    ProxyInfo? proxyInfo = channelContext.getAttribute(AttributeKeys.proxyInfo);

    if (remote != null || proxyInfo != null) {
      HostAndPort connectHost = remote ?? HostAndPort.host(proxyInfo!.host, proxyInfo.port!);
      final proxyChannel = await connectRemote(channelContext, clientChannel, connectHost);
      proxyChannel.useProxy = true;

      //代理建立完连接判断是否是https 需要发起connect请求
      if (httpRequest.method == HttpMethod.connect) {
        //proxy Authorization
        if (proxyInfo?.isAuthenticated == true) {
          String auth = base64Encode(utf8.encode("${proxyInfo?.username}:${proxyInfo?.password}"));
          httpRequest.headers.set(HttpHeaders.PROXY_AUTHORIZATION, 'Basic $auth');
        }

        await proxyChannel.write(channelContext, httpRequest);
      } else {
        if (clientChannel.isSsl) {
          await HttpClients.connectRequest(channelContext, hostAndPort, proxyChannel, proxyInfo: proxyInfo);
          // h2 客户端也带上 http/1.1 兜底：h1-only 上游能显式选择，
          // 避免严苛 ALPN 配置的服务器直接 handshake 失败（差异由转换层桥接）
          await proxyChannel.secureSocket(channelContext,
              host: hostAndPort.host, supportedProtocols: httpRequest.protocolVersion == "HTTP/2" ? ["h2", "http/1.1"] : null);
        }
      }

      return proxyChannel;
    }

    HostAndPort remoteAddress = hostAndPort;

    final ProxyInfo? socksProxy = channelContext.getAttribute(AttributeKeys.socks5Proxy);
    if (socksProxy != null) {
      remoteAddress = hostAndPort.copyWith(host: socksProxy.host, port: socksProxy.port!);
    }

    for (var interceptor in interceptors) {
      remoteAddress = await interceptor.preConnect(remoteAddress);
    }

    final proxyChannel = await connectRemote(channelContext, clientChannel, remoteAddress);
    if (clientChannel.isSsl) {
      final clientProtocol = channelContext.clientChannel?.selectedProtocol;
      // h2 客户端带上 http/1.1 兜底，让 h1-only 上游显式选择而不是沉默
      final supportedProtocols = clientProtocol == null
          ? null
          : (clientProtocol == 'h2' || clientProtocol == 'h2-14' ? ['h2', 'http/1.1'] : [clientProtocol]);
      await proxyChannel.secureSocket(channelContext, host: hostAndPort.host, supportedProtocols: supportedProtocols);
    }

    //https代理新建连接请求
    if (httpRequest.method == HttpMethod.connect) {
      await clientChannel.write(channelContext,
          HttpResponse(HttpStatus.ok.reason('Connection established'), protocolVersion: httpRequest.protocolVersion));
    }
    return proxyChannel;
  }

  /// 连接远程
  Future<Channel> connectRemote(ChannelContext channelContext, Channel clientChannel, HostAndPort connectHost) async {
    var proxyHandler = HttpResponseProxyHandler(clientChannel, interceptors, listener: listener);
    var proxyChannel = await channelContext.connectServerChannel(connectHost, proxyHandler);
    return proxyChannel;
  }
}

/// http响应代理
class HttpResponseProxyHandler extends ChannelHandler<HttpResponse> {
  //客户端的连接
  final Channel clientChannel;

  EventListener? listener;
  final List<Interceptor> interceptors;

  HttpResponseProxyHandler(this.clientChannel, this.interceptors, {this.listener});

  @override
  Future<void> channelRead(ChannelContext channelContext, Channel channel, HttpResponse msg) async {
    // h2 -> h1 协议转换：响应关联以串行化槽位为准（_fillMessageMeta 用的
    // currentRequest 在并发 h2 stream 下可能已被覆盖而错配），并挂上原
    // h2 streamId 供编码回客户端。
    final pendingTranslated = channelContext.isHttp2Translation ? channelContext.pendingTranslatedRequest : null;
    if (pendingTranslated != null) {
      msg.request = pendingTranslated;
      msg.streamId = pendingTranslated.streamId;
      msg.requestId = pendingTranslated.requestId;
    }

    final finalResponse = msg.status.code < 100 || msg.status.code >= 200;
    try {
      final delivered = await _channelRead(channelContext, channel, msg);
      if (delivered && finalResponse && channelContext.parentContext != null) {
        channelContext.responseDelivered = true;
        // h2 stream 状态属于主连接 context；子 context 的解码清理不会触及它。
        final streamId = msg.streamId;
        if (streamId != null) channelContext.parentContext?.removeStream(streamId);
      }
    } finally {
      // 1xx（如 100 Continue）之后还有最终响应，不能释放屏障
      if (pendingTranslated != null && finalResponse) {
        channelContext.completeTranslatedResponse();
      }
      // 重定向上游是一次性的：最终响应写回客户端后关闭，避免长连接客户端
      // 每触发一次重定向就遗留一条空闲连接。SSE/WebSocket 会切换 dispatcher
      // handler，不能在此关闭，仍由各自的连接生命周期管理。
      if (finalResponse &&
          !msg.isWebSocket &&
          !msg.headers.contentType.toLowerCase().startsWith('text/event-stream') &&
          channelContext.parentContext != null &&
          identical(channel.dispatcher.handler, this) &&
          !channel.isClosed) {
        channelContext.parentContext?.removeAuxiliaryChannel(channel);
        channel.close();
      }
    }
  }

  /// 返回是否已把响应写回客户端。拦截器丢弃响应时返回 false。
  Future<bool> _channelRead(ChannelContext channelContext, Channel channel, HttpResponse msg) async {
    var request = msg.request ?? channelContext.currentRequest;
    request?.response = msg;

    //域名是否过滤
    if (HostFilter.filter(request?.hostAndPort?.host) || request?.method == HttpMethod.connect) {
      await clientChannel.write(channelContext, msg);
      return true;
    }

    // log.i("[${clientChannel.id}] Response $msg");

    HttpResponse? response = msg;
    //请求上下文缺失（如 h2 响应早于请求关联）时直接透传，不走拦截器
    if (request == null) {
      listener?.onResponse(channelContext, msg);
      await clientChannel.write(channelContext, msg);
      return true;
    }
    //拦截器
    for (var interceptor in interceptors) {
      response = await interceptor.onResponse(request, response!);
      if (response == null) {
        logger.d("[${clientChannel.id}] Interceptor returned null, stopping processing");
        // Interceptor returned null, stopping processing
        listener?.onResponse(channelContext, msg);
        channel.close();
        return false;
      }
    }

    // Ensure request is linked if not present
    response?.request ??= request;
    listener?.onResponse(channelContext, response!);
    //发送给客户端
    await clientChannel.write(channelContext, response!);
    return true;
  }

  @override
  void channelInactive(ChannelContext channelContext, Channel channel) {
    // 上游关闭：释放协议转换屏障（如 SSE 长流结束、connection: close）
    channelContext.completeTranslatedResponse();
    final parent = channelContext.parentContext;
    if (parent != null) {
      parent.removeAuxiliaryChannel(channel);
      final client = channelContext.clientChannel;
      if (client != null && !client.isClosed && channelContext.responseDelivered) {
        // 最终响应已写回，临时上游随后关闭不能连带关闭仍健康的客户端连接。
        return;
      }
    }
    if (channelContext.isHttp2Translation || channelContext.wasHttp2Translation) {
      // h2 -> h1 转换：上游 h1 连接关闭（connection: close 很常见）不影响仍健康的
      // h2 客户端连接。清理上游连接与通道映射，下一个 stream 会重建连接。
      if (identical(channelContext.serverChannel, channel)) {
        channelContext.putAttribute(channelContext.clientChannel!.id, null);
        channelContext.putAttribute(channel.id, null);
        channelContext.serverChannel = null;
      }
      return;
    }
    clientChannel.close();
  }

  @override
  void exceptionCaught(ChannelContext channelContext, Channel channel, error, {StackTrace? trace}) {
    channelContext.completeTranslatedResponse();
    super.exceptionCaught(channelContext, channel, error, trace: trace);
    for (var interceptor in interceptors) {
      interceptor.onError(channelContext.currentRequest, error, trace);
    }
  }
}
