import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/components/api_filter.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/websocket.dart';

///请求和响应事件监听
abstract class EventListener {
  void onRequest(Channel channel, HttpRequest request);

  void onResponse(ChannelContext channelContext, HttpResponse response);

  void onMessage(Channel channel, HttpMessage message, WebSocketFrame frame) {}
}

class CombinedEventListener extends EventListener {
  final List<EventListener> listeners;

  CombinedEventListener(this.listeners);

  @override
  void onRequest(Channel channel, HttpRequest request) {
    // API/URL 过滤：命中规则的请求不分发给 UI 列表、MCP 存储等任何记录型监听
    if (ApiFilter.filter(request.requestUrl)) {
      return;
    }
    for (var element in listeners) {
      element.onRequest(channel, request);
    }
  }

  @override
  void onResponse(ChannelContext channelContext, HttpResponse response) {
    // 响应自身可能未关联请求（如早到/孤儿响应），退回当前在途请求的 URL 兜底判定
    final url = response.request?.requestUrl ?? channelContext.currentRequest?.requestUrl;
    if (ApiFilter.filter(url)) {
      return;
    }
    for (var element in listeners) {
      element.onResponse(channelContext, response);
    }
  }

  @override
  void onMessage(Channel channel, HttpMessage message, WebSocketFrame frame) {
    // 与 onRequest/onResponse 一致：命中 API 过滤的会话，其 WebSocket/SSE/MQTT 帧也不进入记录
    if (ApiFilter.filter(message.requestUrl)) {
      return;
    }
    for (var element in listeners) {
      element.onMessage(channel, message, frame);
    }
  }
}
