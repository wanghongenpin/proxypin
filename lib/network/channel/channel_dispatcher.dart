import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:proxypin/native/process_info.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/handle/relay_handle.dart';
import 'package:proxypin/network/http/h2/frame.dart';
import 'package:proxypin/network/mqtt/mqtt_relay_handler.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/handle/websocket_handle.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/network/util/attribute_keys.dart';
import 'package:proxypin/network/util/byte_buf.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:proxypin/network/handle/sse_handle.dart';

import '../util/task_queue.dart';

class ChannelDispatcher extends ChannelHandler<Uint8List> {
  late Decoder decoder;
  late Encoder encoder;
  late ChannelHandler handler;

  final ByteBuf buffer = ByteBuf();

  // TLS close_notify 不会单独触发 Dart SecureSocket 的 onDone。总超时只作为
  // 有界等待的兜底；它不是空闲超时，后续数据不会延长截止时间。
  static const Duration closeDelimitedResponseTimeout = Duration(seconds: 30);
  Timer? _closeDelimitedTimer;
  bool _finishingCloseDelimitedBody = false;

  //h2 stream dependency Sequential exec
  SequentialTaskQueue taskQueue = SequentialTaskQueue();

  //正在处理中的读事件(HTTP/1.1 不走 taskQueue). 两处 listen(Network.listen / ChannelDispatcher.listen)
  //都汇聚到本 dispatcher 的 channelRead/channelInactive, 故在此层等待可覆盖所有连接类型.
  //channelInactive 需等待其完成再关闭对端连接, 避免服务端关闭时提前关闭客户端连接导致 socket hang up.
  final Set<Completer<void>> _pendingReads = {};

  void handle(Decoder decoder, Encoder encoder, ChannelHandler handler) {
    _closeDelimitedTimer?.cancel();
    _closeDelimitedTimer = null;
    this.encoder = encoder;
    this.decoder = decoder;
    this.handler = handler;
  }

  void channelHandle(Codec codec, ChannelHandler handler) {
    handle(codec, codec, handler);
  }

  /// 监听
  void listen(Channel channel, ChannelContext channelContext) {
    buffer.clear();
    channel.socket.done.onError((error, StackTrace trace) {
      logger.e('[${channelContext.clientChannel?.id}] secureSocket done error', error: error, stackTrace: trace);
      channel.dispatcher.exceptionCaught(channelContext, channel, error, trace: trace);
      return null;
    });
    channel.socket.listen((data) => channel.dispatcher.channelRead(channelContext, channel, data),
        onError: (error, trace) => channel.dispatcher.exceptionCaught(channelContext, channel, error, trace: trace),
        onDone: () => channel.dispatcher.channelInactive(channelContext, channel));
  }

  @override
  void channelActive(ChannelContext context, Channel channel) {
    handler.channelActive(context, channel);
  }

  ///远程转发请求
  Future<void> remoteForward(ChannelContext channelContext, HostAndPort remote) async {
    var clientChannel = channelContext.clientChannel!;
    Channel? remoteChannel =
        channelContext.serverChannel ?? await channelContext.connectServerChannel(remote, RelayHandler(clientChannel));
    ProxyInfo? proxyInfo = channelContext.getAttribute(AttributeKeys.proxyInfo);
    if (clientChannel.isSsl && !remoteChannel.isSsl) {
      //代理认证
      if (proxyInfo?.isAuthenticated == true) {
        await HttpClients.connectRequest(channelContext, remote, remoteChannel, proxyInfo: proxyInfo);
      }

      await remoteChannel.secureSocket(channelContext, host: channelContext.getAttribute(AttributeKeys.domain));
    }

    relay(channelContext, clientChannel, remoteChannel);
  }

  /// 转发请求
  void relay(ChannelContext channelContext, Channel clientChannel, Channel remoteChannel) {
    var rawCodec = RawCodec();
    clientChannel.dispatcher.channelHandle(rawCodec, RelayHandler(remoteChannel));
    remoteChannel.dispatcher.channelHandle(rawCodec, RelayHandler(clientChannel));

    var body = buffer.bytes;
    buffer.clear();
    handler.channelRead(channelContext, clientChannel, body);
  }

  @override
  Future<void> channelRead(ChannelContext channelContext, Channel channel, Uint8List msg) async {
    //同步注册: 在首个 await 之前登记, 保证 onDone(channelInactive) 触发时本次读事件已在集合中
    final pending = Completer<void>();
    _pendingReads.add(pending);

    //手机扫码连接转发远程
    HostAndPort? remote = channelContext.getAttribute(AttributeKeys.remote);
    buffer.add(msg);

    try {
      if (remote != null) {
        await remoteForward(channelContext, remote);
        return;
      }

      Channel? remoteChannel = channelContext.getAttribute(channel.id);

      //大body 不解析直接转发
      if (buffer.length > Codec.maxBodyLength && handler is! RelayHandler && handler is! MqttRelayHandler && remoteChannel != null) {
        logger.w("[$channel] forward large body");
        relay(channelContext, channel, remoteChannel);
        return;
      }

      if (_finishingCloseDelimitedBody) {
        logger.w("[$channel] drop data received while finalizing timed out close-delimited response");
        buffer.clear();
        return;
      }

      var decodeResult = decoder.decode(channelContext, buffer);

      //If the body does not support parsing, forward directly
      if (decodeResult.supportedParse == false) {
        notSupportedForward(channelContext, channel, decodeResult);
        return;
      }

      if (decoder is CloseDelimitedBodyFinalizer) {
        _armCloseDelimitedTimeout(channelContext, channel);
      }

      if (decodeResult.forward != null) {
        buffer.clearRead();

        final fromHttpClient = identical(channel, channelContext.clientChannel);
        if (remoteChannel != null) {
          if (fromHttpClient && channelContext.isHttpClientHttp2) {
            // 上游 TLS 未就绪时先缓存；翻译模式只保留 DATA 载荷。
            await channelContext.writeHttp2ClientFrames(remoteChannel, decodeResult.forward!);
          } else {
            final forwardBytes = decodeResult.forward!;
            if (forwardBytes.isNotEmpty) await remoteChannel.writeBytes(forwardBytes);
          }
        } else if (fromHttpClient && channelContext.isHttpClientHttp2) {
          // 透明 TLS 代理在首个 HEADERS 前还不知道 :authority，同样不能
          // 丢弃 preface/SETTINGS；等上游建连后按实际协议补发。
          channelContext.bufferHttp2Frames(decodeResult.forward!);
          if (channelContext.isHttp2PriorKnowledge) {
            await channelContext.sendInitialHttp2Settings();
          }
        } else {
          logger.d("[$channel] forward remoteChannel is null");
        }

        if (decodeResult.data == null) {
          return;
        }
      }

      if (!decodeResult.isDone) {
        return;
      }

      var length = buffer.length;
      buffer.clearRead();

      var data = decodeResult.data;

      // 大 body 流式请求的初始 HEADERS 已转发。trailers 不能重新走请求
      // 拦截器/监听器，也不能重发初始头部；只通过上游编码器补发尾部。
      if (data is HttpRequest && data.encodeTrailersOnly) {
        final streamId = data.streamId!;
        if (channelContext.isHttp2Translation) {
          // HTTP/1.1 没有对应的 trailing HEADERS；body 已按长度发完。
        } else if (channelContext.isHttp2StreamForwarded(streamId)) {
          final remoteChannel = channelContext.getAttribute(channel.id);
          if (remoteChannel != null) {
            await remoteChannel.write(channelContext, data);
          }
        } else {
          // 初始 HEADERS 还在等待上游连接，排在已缓存的 DATA 之后发送。
          channelContext.bufferPendingHttp2Trailers(streamId, data);
        }
        if (buffer.isReadable()) await channelRead(channelContext, channel, Uint8List(0));
        return;
      }

      _fillMessageMeta(channelContext, channel, data, length);

      if (data is HttpRequest) {
        if (data.protocolVersion == 'HTTP/2') {
          final request = data;
          final sent = channelContext.http2Requests.submit(request.streamId!, () async {
            await prepareRequest(channelContext, channel, request);
            if (channelContext.http2Requests.canForward(request.streamId!)) {
              await handler.channelRead(channelContext, channel, request);
            }
          });
          final guarded = sent.catchError((Object error, StackTrace trace) {
            onError(channelContext, channel, error, trace: trace);
          });
          // 先排空现有帧，不能等较大流号发送后才去解析较小流号的后续 DATA。
          if (buffer.isReadable()) await channelRead(channelContext, channel, Uint8List(0));
          await guarded;
          return;
        }
        await prepareRequest(channelContext, channel, data);
      }

      //websocket协议
      if (data is HttpResponse && data.isWebSocket && remoteChannel != null) {
        onWebSocketHandle(channelContext, channel, data);
        return;
      }

      if (data is HttpMessage && channelContext.containsStreamDependency(data.streamId)) {
        taskQueue.add(data.streamId!, channelContext.getStreamDependency(data.streamId!)?.streamDependency,
            () => handler.channelRead(channelContext, channel, data),
            onError: (error, stackTrace) => onError(channelContext, channel, error, trace: stackTrace));
      } else {
        await handler.channelRead(channelContext, channel, data!);
      }

      // h2 streaming 请求：HEADERS 帧 emit 后，buffer 里可能还留着已到达的 DATA
      // 帧字节（HEADERS 之后同一次 socket 读入的内容）。此时不再触发新的
      // channelRead（Chrome 已经把整段字节发到 socket），需要主动把剩余字节
      // 交给 decoder，让 DATA 帧走 forward 透传到远端。
      // 只做一次：递归调用里 decodeResult.data == null，走完 forward 后 return。
      if (data is HttpMessage && data.streamingBody && buffer.isReadable()) {
        Channel? remote = channelContext.getAttribute(channel.id);
        if (remote == null) {
          logger.e("[$channel] h2 streaming but remoteChannel is null, drop buffered data");
          buffer.clear();
        } else {
          await channelRead(channelContext, channel, Uint8List(0));
        }
      } else if (data is HttpMessage && (data.protocolVersion == 'HTTP/2' || data is HttpRequest) && buffer.isReadable()) {
        // 一个TCP读事件可能包含多个完整流；不能依赖下一次socket事件继续解码。
        await channelRead(channelContext, channel, Uint8List(0));
      }
    } catch (error, trace) {
      onError(channelContext, channel, error, trace: trace);
    } finally {
      _pendingReads.remove(pending);
      if (!pending.isCompleted) pending.complete();
    }
  }

  void _armCloseDelimitedTimeout(ChannelContext channelContext, Channel channel) {
    if (_finishingCloseDelimitedBody) return;
    final decoder = this.decoder as CloseDelimitedBodyFinalizer;
    if (!decoder.awaitingCloseDelimitedBody || !identical(channel, channelContext.serverChannel) || !channel.isSsl) {
      _closeDelimitedTimer?.cancel();
      _closeDelimitedTimer = null;
      return;
    }
    _closeDelimitedTimer ??= Timer(closeDelimitedResponseTimeout, () {
      _onCloseDelimitedTimeout(channelContext, channel);
    });
  }

  Future<void> _onCloseDelimitedTimeout(ChannelContext channelContext, Channel channel) async {
    _closeDelimitedTimer = null;
    if (channelContext.clientChannel?.isClosed == true) {
      channel.close();
      return;
    }
    if (decoder is! CloseDelimitedBodyFinalizer ||
        !(decoder as CloseDelimitedBodyFinalizer).awaitingCloseDelimitedBody ||
        !identical(channel, channelContext.serverChannel)) {
      return;
    }

    _finishingCloseDelimitedBody = true;
    final pending = Completer<void>();
    _pendingReads.add(pending);
    logger.w("[$channel] close-delimited response exceeded $closeDelimitedResponseTimeout, "
        "deliver received body and close upstream");
    try {
      await _finishCloseDelimitedBody(channelContext, channel);
    } finally {
      _finishingCloseDelimitedBody = false;
      _pendingReads.remove(pending);
      pending.complete();
      channel.close();
    }
  }

  Future<void> _finishCloseDelimitedBody(ChannelContext channelContext, Channel channel) async {
    if (decoder is! CloseDelimitedBodyFinalizer) return;
    var finalized = (decoder as CloseDelimitedBodyFinalizer).finishCloseDelimitedBody();
    var data = finalized?.data;
    if (data is! HttpResponse) return;

    _fillMessageMeta(channelContext, channel, data, buffer.length);
    buffer.clear();
    try {
      await handler.channelRead(channelContext, channel, data);
    } catch (error, trace) {
      onError(channelContext, channel, error, trace: trace);
    }
  }

  Future<void> prepareRequest(ChannelContext channelContext, Channel channel, HttpRequest data) async {
    channelContext.currentRequest = data;
    data.hostAndPort ??= channelContext.host ?? getHostAndPort(data, ssl: channel.isSsl);
    if (data.headers.host != null && data.headers.host?.contains(":") == false && data.hostAndPort != null) {
      data.hostAndPort = data.hostAndPort!.copyWith(host: data.headers.host!);
    }
    await _fixAndroidVpnPort(channelContext, channel, data);
    final domain = data.remoteDomain();
    if (domain != null) {
      channelContext.processInfo ??= await ProcessInfoUtils.getProcessByPort(channel.remoteSocketAddress, domain);
      data.processInfo ??= channelContext.processInfo;
    }
  }

  /// 填充 HTTP 消息的通用元数据：包大小、远端地址，以及响应与请求的关联。
  /// 正常解码完成路径与 close 定界收尾路径共用，避免两处重复。
  void _fillMessageMeta(ChannelContext channelContext, Channel channel, Object? data, int length) {
    if (data is! HttpMessage) return;
    data.packageSize ??= length;
    data.remoteHost = channel.remoteSocketAddress.host;
    data.remotePort = channel.remoteSocketAddress.port;
    if (data is HttpResponse) {
      data.request ??= channelContext.currentRequest;
      data.requestId = data.request?.requestId ?? data.requestId;
    }
  }

  /// 修正 Android VPN 透明代理明文 HTTP 请求的目标端口。
  ///
  /// 客户端把请求当作直连发出时（uri 是路径而非绝对 URI），端口只能从 Host 头解析；
  /// 若 Host 头未携带端口（例如 `curl -H "Host: x" http://x:10120/`），
  /// [HostAndPort.of] 会兜底成 80，导致上游连接被拨到错误端口（#530）。
  /// 此时向 VPN 侧查真实目的端口进行覆盖。
  ///
  /// SSL / HTTP2 走 SNI 嗅探或 `:authority`，已经拿到正确端口；
  /// 其它明文情况（绝对 URI / Host 头自带端口）[getHostAndPort] 也能处理。
  Future<void> _fixAndroidVpnPort(ChannelContext channelContext, Channel channel, HttpRequest data) async {
    if (!Platform.isAndroid ||
        channel.isSsl ||
        data.protocolVersion == 'HTTP/2' ||
        !data.uri.startsWith("/") ||
        data.headers.host?.contains(":") == true ||
        data.hostAndPort == null) {
      return;
    }

    try {
      final vpnRemote = await ProcessInfoPlugin.getRemoteAddressByPort(
        channel.remoteSocketAddress.port,
        host: channel.remoteSocketAddress.host,
      );
      if (vpnRemote != null && vpnRemote.port != data.hostAndPort!.port) {
        data.hostAndPort = data.hostAndPort!.copyWith(port: vpnRemote.port);
      }
    } catch (_) {
      // Keep port parsed from Host header / URI instead of aborting the request.
    }
  }

  void onError(ChannelContext channelContext, Channel channel, dynamic error, {StackTrace? trace}) {
    _closeDelimitedTimer?.cancel();
    _closeDelimitedTimer = null;
    logger.e(
        "[${channelContext.clientChannel?.id}] channelRead error isSsl:${channel.isSsl} client: ${channelContext.clientChannel?.selectedProtocol} server: ${channelContext.serverChannel?.selectedProtocol} ${String.fromCharCodes(buffer.bytes)}",
        error: error,
        stackTrace: trace);
    buffer.clear();
    exceptionCaught(channelContext, channel, error, trace: trace);
  }

  /// websocket 处理
  void onWebSocketHandle(ChannelContext channelContext, Channel channel, HttpResponse data) {
    Channel remoteChannel = channelContext.getAttribute(channel.id);

    data.request?.response = data;
    channelContext.host =
        channelContext.host?.copyWith(scheme: channel.isSsl ? HostAndPort.wssScheme : HostAndPort.wsScheme);
    channelContext.currentRequest?.hostAndPort = channelContext.host;

    logger.d("webSocket ${data.request?.hostAndPort}");
    remoteChannel.write(channelContext, data);

    channelContext.listener?.onResponse(channelContext, data);

    var rawCodec = RawCodec();
    channel.dispatcher.channelHandle(rawCodec, WebSocketChannelHandler(remoteChannel, data));
    remoteChannel.dispatcher.channelHandle(rawCodec, WebSocketChannelHandler(channel, data.request!));
  }

  /// SSE 处理 (text/event-stream)
  void onSseHandle(ChannelContext channelContext, Channel channel, HttpResponse response, List<int>? initialBody) {
    Channel remoteChannel = channelContext.getAttribute(channel.id);

    // h2 -> h1 协议转换：响应关联到串行化槽位请求（currentRequest 可能错配），
    // 响应按 h2 HEADERS（END_STREAM=0）编码，后续事件流由 SseChannelHandler 包成 DATA 帧。
    final translation = channelContext.isHttp2Translation;
    final pending = translation ? channelContext.pendingTranslatedRequest : null;
    final request = pending ?? response.request ?? channelContext.currentRequest;
    request?.response = response;
    response.request = request;
    if (pending != null) {
      response.streamId = pending.streamId;
      response.requestId = pending.requestId;
      response.streamingBody = true; // h2 编码只写 HEADERS，不结束流
    }
    channelContext.listener?.onResponse(channelContext, response);

    remoteChannel.write(channelContext, response);

    // Switch to raw streaming: server->client uses SseChannelHandler; client->server just relays
    var rawCodec = RawCodec();
    channel.dispatcher.channelHandle(rawCodec, SseChannelHandler(remoteChannel, response, wrapHttp2Data: translation));
    remoteChannel.dispatcher.channelHandle(rawCodec, RelayHandler(channel));

    // Flush any initial body bytes that were already read alongside the
    // headers. Feed them straight to the new handler — going through `buffer`
    // would replay the response-line/headers we already consumed, corrupting
    // the SSE stream.
    if (initialBody != null && initialBody.isNotEmpty) {
      buffer.clear();
      handler.channelRead(channelContext, channel, Uint8List.fromList(initialBody));
    }
  }

  void notSupportedForward(ChannelContext channelContext, Channel channel, DecoderResult decodeResult) {
    Channel? remoteChannel = channelContext.getAttribute(channel.id);

    // If this is an SSE response, switch to SSE streaming mode instead of generic relay
    if (decodeResult.data is HttpResponse) {
      var response = decodeResult.data as HttpResponse;
      if (response.headers.contentType.toLowerCase().startsWith('text/event-stream') && remoteChannel != null) {
        logger.d("[$channel] switch to SSE streaming");
        onSseHandle(channelContext, channel, response, decodeResult.forward);
        return;
      }
    }

    // 没有可转发的对端通道（例如游离的 "200 Connection established" 代理应答），
    // 无法透传，直接丢弃并关闭连接，避免对 null 强制解包导致崩溃。
    if (remoteChannel == null) {
      logger.w("[$channel] not supported parse and remoteChannel is null, close channel");
      channel.close();
      return;
    }

    // h2 -> h1 协议转换下不能把 h1 原始字节透传给 h2 客户端（如 flv、超限的
    // close 定界响应）：RST 掉对应 stream 并关闭已被污染的上游连接，避免协议错乱。
    if (decodeResult.data is HttpResponse && channelContext.isHttp2Translation) {
      var response = decodeResult.data as HttpResponse;
      logger.w("[$channel] h2->h1 translation cannot relay ${response.headers.contentType}, reset stream");
      response.request = channelContext.pendingTranslatedRequest ?? response.request ?? channelContext.currentRequest;
      channelContext.listener?.onResponse(channelContext, response);
      var streamId = channelContext.pendingTranslatedRequest?.streamId;
      if (streamId != null) {
        // RST_STREAM CANCEL(0x8)
        channelContext.clientChannel?.writeBytes(FrameHeader(4, FrameType.rstStream, 0, streamId).encode()
          ..addAll([0, 0, 0, 8]));
      }
      channelContext.completeTranslatedResponse();
      channel.close();
      return;
    }

    // Fallback: generic relay for unsupported body types.
    // `forward` is a view into the same buffer (decoder only advanced the
    // reader index), and `relay` flushes the raw buffer via `.bytes`, so it
    // must NOT be appended here or the body would be sent twice.
    relay(channelContext, channel, remoteChannel);

    if (decodeResult.data is HttpResponse) {
      var response = decodeResult.data as HttpResponse;
      logger.w("[$channel] not supported parse ${response.headers.contentType}");
      response.request ??= channelContext.currentRequest;
      channelContext.currentRequest?.response = response;
      channelContext.listener?.onResponse(channelContext, response);
    }
  }

  @override
  exceptionCaught(ChannelContext channelContext, Channel channel, dynamic error, {StackTrace? trace}) {
    handler.exceptionCaught(channelContext, channel, error, trace: trace);
  }

  @override
  channelInactive(ChannelContext channelContext, Channel channel) async {
    _closeDelimitedTimer?.cancel();
    _closeDelimitedTimer = null;
    if (identical(channel, channelContext.clientChannel)) channelContext.http2Requests.close();
    await taskQueue.waitForAll();
    //等待正在处理中的读事件完成(例如 HTTP/1.1 响应写回客户端), 避免服务端关闭时提前关闭对端连接导致 socket hang up
    while (_pendingReads.isNotEmpty) {
      await Future.wait(_pendingReads.map((c) => c.future).toList());
    }

    // 上游关闭：冲刷被缓冲的 close 定界响应（无 Content-Length / 无 chunked），
    // 使其照常进入响应拦截器链，而不是被 raw relay 绕过（issue #956）。
    if (identical(channel, channelContext.serverChannel) &&
        decoder is CloseDelimitedBodyFinalizer &&
        !_finishingCloseDelimitedBody) {
      await _finishCloseDelimitedBody(channelContext, channel);
    }

    // 注意：此处不要预先把 channel.isOpen 置为 false。
    // Dart 的 socket.onDone 只是「对端 FIN 已收到，不会再有数据」的通知，本端 fd 仍处于 CLOSE_WAIT。
    // 真正释放 fd 需要调用 Socket.close()，而 Channel.close() 在 isClosed（即 !isOpen）时会提前 return。
    // 若预标记 isOpen=false，handler 里 close 对端的调用会被短路，两端 socket 都永远 CLOSE_WAIT（issue #1014 / #674）。
    // isOpen 由 Channel.close() 内部、socket.done 完成回调或异常路径负责置位。
    handler.channelInactive(channelContext, channel);

    // 兜底：上层 handler 通常只关闭对端（如 HttpProxyChannelHandler 关 server、
    // RelayHttpProxyChannelHandler 关 client），本端 socket 自身没人 close，会一直挂在 CLOSE_WAIT。
    // close() 内部等 isWriting 清空再 _socket.close()；若 handler 已关过本端则提前 return，幂等。
    channel.close();
  }
}

class RawCodec extends Codec<Uint8List, List<int>> {
  @override
  DecoderResult<Uint8List> decode(ChannelContext channelContext, ByteBuf byteBuf, {bool resolveBody = true}) {
    var decoderResult = DecoderResult<Uint8List>()..data = byteBuf.readAvailableBytes();
    return decoderResult;
  }

  @override
  List<int> encode(ChannelContext channelContext, dynamic data) {
    return data as List<int>;
  }
}

abstract interface class ChannelInitializer {
  void initChannel(Channel channel);
}
