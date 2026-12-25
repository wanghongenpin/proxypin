import 'dart:async';
import 'dart:typed_data';

import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/http/h2/frame.dart';
import 'package:proxypin/network/http/h2/setting.dart';
import 'package:proxypin/network/http/h2/request_queue.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/attribute_keys.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:proxypin/utils/lang.dart';

import '../bin/listener.dart';
import 'network.dart';

///
class ChannelContext {
  final Map<String, Object> _attributes = {};

  //和本地客户端的连接
  Channel? clientChannel;

  //和远程服务端的连接
  Channel? serverChannel;

  /// 重定向等临时上游使用独立 context 时，指向其所属的客户端连接 context。
  /// 临时上游不能污染主连接的 [serverChannel]，否则同一客户端的下一个请求
  /// 会被复用到重定向目标（可能是另一个 host）。
  ChannelContext? parentContext;

  /// 主连接上由重定向创建的临时上游，客户端断开时需要一并关闭。
  final Set<Channel> _auxiliaryChannels = {};

  /// 客户端连接已进入 inactive 回调；用于拒绝该窗口内新建的临时上游。
  bool clientInactive = false;

  /// 临时上游是否已把最终响应写回客户端。用于区分正常响应后的关闭和
  /// 响应前的上游断开。
  bool responseDelivered = false;

  void addAuxiliaryChannel(Channel channel) => _auxiliaryChannels.add(channel);

  void removeAuxiliaryChannel(Channel channel) => _auxiliaryChannels.remove(channel);

  void closeAuxiliaryChannels() {
    final channels = _auxiliaryChannels.toList();
    _auxiliaryChannels.clear();
    for (final channel in channels) {
      channel.close();
    }
  }

  /// 为重定向等独立上游创建子 context。客户端通道和事件监听仍与主连接共享，
  /// 但上游连接、协议状态和 h2 stream 状态互不影响。
  ChannelContext createAuxiliaryContext(HttpRequest request) {
    final clientProtocol = clientChannel?.selectedProtocol;
    final h2Client = clientProtocol == 'h2' || clientProtocol == 'h2-14' || request.protocolVersion == 'HTTP/2';
    final context = ChannelContext()
      ..clientChannel = clientChannel
      ..listener = listener
      ..parentContext = this
      ..forceHttp1Upstream = true
      ..currentRequest = request;
    if (h2Client) context._pendingTranslatedRequest = request;
    return context;
  }

  // 明文连接没有ALPN，识别完整前置帧后由两端编解码器共用此状态。
  bool isHttp2PriorKnowledge = false;
  final BytesBuilder _pendingHttp2Frames = BytesBuilder();
  Future<Channel>? _connectingServerChannel;
  bool _http2SettingsSent = false;
  bool _http2SettingsAckPending = false;
  final http2Requests = Http2RequestQueue();
  final _forwardedHttp2Streams = <int>{};
  final _pendingHttp2StreamFrames = <int, BytesBuilder>{};
  final _pendingHttp2Trailers = <int, HttpRequest>{};

  /// 临时上游固定使用 HTTP/1.1 编解码（如重定向），即使它是明文连接，
  /// 也需要把 h2 客户端的请求/响应翻译成 h1。
  bool forceHttp1Upstream = false;

  /// 客户端 ALPN 协商了 h2，但上游 TLS 未选择 h2（h1-only 服务器或中间盒），
  /// 需要 h2 ↔ HTTP/1.1 协议转换。仅适用于 TLS ALPN 场景；
  /// 明文 h2c prior-knowledge 走原文转发，不在此列。
  bool get isHttp2Translation {
    final clientProtocol = clientChannel?.selectedProtocol;
    final clientIsH2 = clientProtocol == 'h2' || clientProtocol == 'h2-14';
    if (forceHttp1Upstream) {
      return clientIsH2 || currentRequest?.protocolVersion == 'HTTP/2';
    }
    if (!clientIsH2) return false;
    final server = serverChannel;
    if (server == null || !server.isSsl) return false;
    final serverProtocol = server.selectedProtocol;
    return serverProtocol != 'h2' && serverProtocol != 'h2-14';
  }

  // ---- h2 ↔ h1 协议转换状态 ----
  // HTTP/1.1 上游同一时刻只能承载一个请求（响应按序到达）。翻译模式下用
  // 单槽 + 屏障串行化：请求写完后等响应完整写回客户端再放行下一个 h2 stream，
  // 保证响应关联不错乱，也避免在老旧服务器上使用脆弱的 pipelining。
  HttpRequest? _pendingTranslatedRequest;
  Completer<void>? _translatedResponseDone;
  bool _translationPrefaceSent = false;

  /// 翻译模式下客户端原始 h2 帧的剥离器：只把 DATA 载荷透传给 h1 上游。
  final h2ToH1FrameStripper = H2ToH1FrameStripper();

  HttpRequest? get pendingTranslatedRequest => _pendingTranslatedRequest;

  /// 本连接是否曾经处于协议转换模式。上游关闭后 selectedProtocol 不可再读
  /// （isOpen=false 时返回 null），isHttp2Translation 会失真，需要用这个粘性标记。
  bool get wasHttp2Translation => _translationPrefaceSent;

  /// 翻译模式下给客户端补发代理自己的 h2 服务端前言（真实上游是 h1，没有
  /// SETTINGS 可转发，而 h2 客户端要求首帧必须是 SETTINGS）。大窗口避免
  /// 流控 stall：转换层不参与逐帧流控。
  Future<void> sendTranslationServerPreface() async {
    if (_translationPrefaceSent || clientChannel == null) return;
    _translationPrefaceSent = true;
    _http2SettingsAckPending = true; // 客户端回的 SETTINGS ACK 由解码侧消费，不转发给 h1 上游

    // SETTINGS_INITIAL_WINDOW_SIZE = 1GB
    var payload = Uint8List(6);
    payload[0] = 0; payload[1] = 4; // identifier 4
    payload[2] = 0x3F; payload[3] = 0xFF; payload[4] = 0xFF; payload[5] = 0xFF;
    await clientChannel!.writeBytes(FrameHeader(payload.length, FrameType.settings, 0, 0).encode()..addAll(payload));

    // 连接级 WINDOW_UPDATE += 1GB
    var increment = Uint8List(4);
    increment[0] = 0x3F; increment[1] = 0xFF; increment[2] = 0xFF; increment[3] = 0xFF;
    await clientChannel!.writeBytes(FrameHeader(4, FrameType.windowUpdate, 0, 0).encode()..addAll(increment));
  }

  Future<void> beginTranslatedRequest(HttpRequest request) async {
    await sendTranslationServerPreface();
    // 防御：理论上 Http2RequestQueue 已保证串行，异常残留时等上一个屏障释放
    await _translatedResponseDone?.future;
    _pendingTranslatedRequest = request;
    _translatedResponseDone = Completer<void>();
  }

  Future<void> waitTranslatedResponse() => _translatedResponseDone?.future ?? Future.value();

  /// 响应完整写回客户端（或连接关闭/出错）后释放屏障，放行下一个 stream。
  void completeTranslatedResponse() {
    _pendingTranslatedRequest = null;
    final done = _translatedResponseDone;
    _translatedResponseDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  Future<Channel?> get readyServerChannel async {
    final connecting = _connectingServerChannel;
    if (connecting != null) return await connecting;
    return serverChannel;
  }

  bool get isHttpClientHttp2 {
    final protocol = clientChannel?.selectedProtocol;
    return isHttp2PriorKnowledge || protocol == 'h2' || protocol == 'h2-14';
  }

  /// 透明 TLS 代理在首个请求到达后才连接上游。TCP 已连接但上游 TLS 尚未
  /// 完成时也不能写入原始 h2 帧，否则会把连接前言写进明文 TCP。
  bool canWriteHttp2ClientFrames(Channel remote) {
    return clientChannel?.isSsl != true || remote.isSsl;
  }

  void bufferHttp2Frames(List<int> bytes) => _pendingHttp2Frames.add(bytes);

  /// 客户端早到的 preface/SETTINGS 等控制帧必须先于首个 HEADERS 发出。
  /// h2 -> h1 转换没有连接前言，只能保留 DATA 载荷。
  Future<void> writeHttp2ClientFrames(Channel remote, List<int> bytes) async {
    if (!canWriteHttp2ClientFrames(remote)) {
      bufferHttp2Frames(bytes);
      return;
    }
    if (_pendingHttp2Frames.isNotEmpty) {
      await flushPendingHttp2Frames(remote);
    }
    if (!canWriteHttp2ClientFrames(remote)) {
      bufferHttp2Frames(bytes);
      return;
    }

    final forwarded = isHttp2Translation ? h2ToH1FrameStripper.strip(bytes) : bytes;
    if (forwarded.isNotEmpty) await remote.writeBytes(forwarded);
  }

  Future<void> flushPendingHttp2Frames(Channel remote) async {
    if (_pendingHttp2Frames.isEmpty || !canWriteHttp2ClientFrames(remote)) return;
    final bytes = _pendingHttp2Frames.takeBytes();
    final forwarded = isHttp2Translation ? h2ToH1FrameStripper.strip(bytes) : bytes;
    if (forwarded.isNotEmpty) await remote.writeBytes(forwarded);
  }

  Future<void> sendInitialHttp2Settings() async {
    if (_http2SettingsSent) return;
    _http2SettingsSent = true;
    _http2SettingsAckPending = true;
    // 客户端可以等服务端前置帧后才发送:authority，不能双方一直等待。
    await clientChannel!.writeBytes(FrameHeader(0, FrameType.settings, 0, 0).encode());
  }

  bool consumeInitialHttp2SettingsAck() {
    if (!_http2SettingsAckPending) return false;
    _http2SettingsAckPending = false;
    return true;
  }

  EventListener? listener;

  //http2 stream
  final Map<int, Pair<HttpRequest?, HttpResponse?>> _streams = {};
  final Map<int, HeadersFrame> _streamDependency = {};

  ChannelContext();

  //创建服务端连接
  Future<Channel> connectServerChannel(HostAndPort hostAndPort, ChannelHandler channelHandler) {
    // 调用方经过异步处理后可能仍持有旧的 null；这里同时复核在建和已建连接。
    final connecting = _connectingServerChannel;
    if (connecting != null) return connecting;
    final connected = serverChannel;
    if (connected != null) return Future.value(connected);
    return _connectingServerChannel ??= _connectServerChannel(hostAndPort, channelHandler);
  }

  Future<Channel> _connectServerChannel(HostAndPort hostAndPort, ChannelHandler channelHandler) async {
    try {
      serverChannel = await startConnect(hostAndPort, channelHandler, this);
      putAttribute(clientChannel!.id, serverChannel);
      putAttribute(serverChannel!.id, clientChannel);
      // :authority到达前还不知道目标，前置帧和SETTINGS不能在此之前丢弃。
      // TLS 客户端要等上游握手完成后由首个请求路径再次 flush。
      await flushPendingHttp2Frames(serverChannel!);
      return serverChannel!;
    } finally {
      _connectingServerChannel = null;
    }
  }

  /// 建立连接
  static Future<Channel> startConnect(
      HostAndPort hostAndPort, ChannelHandler handler, ChannelContext channelContext) async {
    var client = Client()..initChannel((channel) => channel.dispatcher.channelHandle(HttpClientCodec(), handler));

    return client.connect(hostAndPort, channelContext);
  }

  /// 解析实际的 TCP 连接目标。
  ///
  /// SOCKS5 CONNECT 已经确定了目标主机和端口，这是真实的 TCP 落点；入参
  /// [logical] 可能来自 SNI 或 HTTP Host（域名），只用于 TLS SNI、证书生成、
  /// 过滤与展示，不能覆盖 SOCKS5 客户端明确请求的地址。HTTP 代理、TLS 转发
  /// 和 MQTT 嗅探三条上游连接路径共用此规则。
  HostAndPort resolveConnectTarget(HostAndPort logical) {
    final socksProxy = getAttribute<ProxyInfo>(AttributeKeys.socks5Proxy);
    if (socksProxy == null) {
      return logical;
    }
    return logical.copyWith(host: socksProxy.host, port: socksProxy.port ?? logical.port);
  }

  T? getAttribute<T>(String key) {
    if (!_attributes.containsKey(key)) {
      return null;
    }
    return _attributes[key] as T;
  }

  void putAttribute(String key, Object? value) {
    if (value == null) {
      _attributes.remove(key);
      return;
    }
    _attributes[key] = value;
  }

  HostAndPort? get host => getAttribute(AttributeKeys.host);

  set host(HostAndPort? host) => putAttribute(AttributeKeys.host, host);

  HttpRequest? get currentRequest => getAttribute(AttributeKeys.request);

  set currentRequest(HttpRequest? request) => putAttribute(AttributeKeys.request, request);

  set processInfo(ProcessInfo? processInfo) => putAttribute(AttributeKeys.processInfo, processInfo);

  ProcessInfo? get processInfo => getAttribute(AttributeKeys.processInfo);

  StreamSetting? setting;

  HttpRequest? putStreamRequest(int streamId, HttpRequest request) {
    var old = _streams[streamId]?.key;
    http2Requests.register(streamId);
    _streams[streamId] = Pair(request, null);
    return old;
  }

  /// 大正文流的 DATA 不能抢在它尚未转发的 HEADERS 之前到达上游。
  bool bufferPendingHttp2StreamFrame(int streamId, List<int> bytes) {
    if (_forwardedHttp2Streams.contains(streamId)) return false;
    if (http2Requests.canForward(streamId)) {
      _pendingHttp2StreamFrames.putIfAbsent(streamId, BytesBuilder.new).add(bytes);
    }
    return true;
  }

  bool isHttp2StreamForwarded(int streamId) => _forwardedHttp2Streams.contains(streamId);

  /// 初始 HEADERS 尚未写往上游时，trailers 也要排在缓存的 DATA 之后。
  void bufferPendingHttp2Trailers(int streamId, HttpRequest request) {
    _pendingHttp2Trailers[streamId] = request;
  }

  Future<void> writeForwardedRequest(Channel remote, HttpRequest request) async {
    if (request.protocolVersion != 'HTTP/2') {
      await remote.write(this, request);
      return;
    }
    final streamId = request.streamId!;
    if (!http2Requests.canForward(streamId)) return;

    // h2 -> h1 协议转换：请求会以 HTTP/1.1 编码（见 HttpCodec.encode），
    // 此处串行化并等响应写回客户端后才放行下一个 stream。
    final translated = isHttp2Translation;
    if (translated) await beginTranslatedRequest(request);

    try {
      // 客户端在首个 HEADERS 前发送的 preface/SETTINGS 可能仍在等待上游
      // 连接或 TLS 握手；它们必须先于这里的初始 HEADERS。
      await flushPendingHttp2Frames(remote);

      // 等待上游期间可能已经收到 trailers。解码器把它们追加到同一个 request，
      // 并设置了 encodeTrailersOnly；这里仍要先编码初始 HEADERS，不能把首次
      // 转发误写成 trailing HEADERS。
      if (_pendingHttp2Trailers.containsKey(streamId)) {
        request.encodeTrailersOnly = false;
        request.streamingBody = true;
      }

      // encode/add 在首次 await 前完成，先写 HEADERS，再写之前缓存的 DATA。
      final writes = <Future<void>>[remote.write(this, request)];
      final buffered = _pendingHttp2StreamFrames.remove(streamId);
      if (buffered != null) {
        // 转换模式下缓存的是客户端原始 h2 帧，只能透传 DATA 载荷
        writes.add(remote.writeBytes(translated ? h2ToH1FrameStripper.strip(buffered.takeBytes()) : buffered.takeBytes()));
      }
      _forwardedHttp2Streams.add(streamId);
      await Future.wait(writes);
      final pendingTrailers = _pendingHttp2Trailers.remove(streamId);
      if (!translated && pendingTrailers != null) {
        pendingTrailers.encodeTrailersOnly = true;
        await remote.write(this, pendingTrailers);
      }
      if (translated) await waitTranslatedResponse();
    } catch (_) {
      if (translated) completeTranslatedResponse();
      rethrow;
    }
  }

  /// 上游尚未打开的流不能收到 RST_STREAM，否则会牵连其它复用请求。
  bool cancelHttp2Request(int streamId) {
    final forwarded = _forwardedHttp2Streams.contains(streamId);
    http2Requests.cancel(streamId);
    removeStream(streamId);
    return forwarded;
  }

  void putStreamResponse(int streamId, HttpResponse response) {
    var pair = _streams[streamId];
    if (pair == null) {
      pair = Pair(null, response);
      _streams[streamId] = pair;
    }

    pair.key?.response = response;
    response.request = pair.key;
    pair.value = response;
  }

  HttpRequest? getStreamRequest(int streamId) {
    return _streams[streamId]?.key;
  }

  HttpResponse? getStreamResponse(int streamId) {
    return _streams[streamId]?.value;
  }

  void removeStream(int streamId) {
    _streams.remove(streamId);
    _streamDependency.remove(streamId);
    _forwardedHttp2Streams.remove(streamId);
    _pendingHttp2StreamFrames.remove(streamId);
    _pendingHttp2Trailers.remove(streamId);
  }

  void put(int streamId, HeadersFrame frame) {
    _streamDependency[streamId] = frame;
  }

  HeadersFrame? removeStreamDependency(int streamId) {
    return _streamDependency.remove(streamId);
  }

  HeadersFrame? getStreamDependency(int streamId) {
    return _streamDependency[streamId];
  }

  bool containsStreamDependency(int? streamId) {
    if (streamId == null) return false;
    return _streamDependency.containsKey(streamId);
  }
}

/// h2 → HTTP/1.1 协议转换时，客户端原始帧流的剥离器。
///
/// 翻译模式下客户端发来的连接前言、SETTINGS/PING/WINDOW_UPDATE/GOAWAY 等
/// 控制帧没有 h1 对应物，全部丢弃；只有 DATA 帧的载荷是 h1 请求体的字节流
/// （大 body streaming upload 时请求头里已有 Content-Length）。
/// 输入保证是完整帧（解码器只在帧完整时才放入 forward），但跨调用仍做残留缓冲防御。
class H2ToH1FrameStripper {
  static final List<int> _preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".codeUnits;
  static const int _dataFrameType = 0; // FrameType.data

  bool _prefaceConsumed = false;
  final BytesBuilder _leftover = BytesBuilder();

  List<int> strip(List<int> bytes) {
    var input = BytesBuilder(copy: false)
      ..add(_leftover.takeBytes())
      ..add(bytes);
    var data = input.takeBytes();
    var offset = 0;
    var out = BytesBuilder(copy: false);

    if (!_prefaceConsumed) {
      if (data.length < _preface.length && _matchesPreface(data)) {
        // 前言拆包到达：攒够 24 字节再判定（前缀不匹配的流直接按帧解析）
        _leftover.add(data);
        return out.takeBytes();
      }
      _prefaceConsumed = true;
      // 连接前言只会出现在最开头
      if (data.length >= _preface.length && _matchesPreface(data)) {
        offset = _preface.length;
      }
    }
    while (data.length - offset >= 9) {
      int length = (data[offset] << 16) | (data[offset + 1] << 8) | data[offset + 2];
      int type = data[offset + 3];
      if (data.length - offset - 9 < length) break; // 不完整，留到下次
      if (type == _dataFrameType && length > 0) {
        out.add(data.sublist(offset + 9, offset + 9 + length));
      }
      offset += 9 + length;
    }

    if (offset < data.length) {
      _leftover.add(data.sublist(offset));
    }
    return out.takeBytes();
  }

  /// data 不足前言全长时按前缀匹配
  bool _matchesPreface(List<int> data) {
    final n = data.length < _preface.length ? data.length : _preface.length;
    for (int i = 0; i < n; i++) {
      if (data[i] != _preface[i]) return false;
    }
    return true;
  }
}
