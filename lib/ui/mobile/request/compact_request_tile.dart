import 'dart:io';
import 'dart:typed_data';

import 'package:date_format/date_format.dart';
import 'package:flutter/material.dart';
import 'package:proxypin/network/http/content_type.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/cache.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/configuration.dart';

/// Compact mobile request row preserving ProxyPin's native palette: methods carry
/// semantic colors (read green / write amber / PUT blue / DELETE red, matching the
/// desktop palette), while everything else stays monochrome except anomalies
/// (4xx/5xx, slow latency), the selection tint and read-row dimming.
class CompactRequestTile extends StatelessWidget {
  final int index;
  final HttpRequest request;
  final HttpResponse? response;
  final bool displayDomain;
  final bool includeDateInTime;
  final bool? use12HourFormat;
  final String? titleOverride;
  final bool selected;
  final bool isSelectionMode;
  final bool isChecked;
  final bool isRead;
  final Color? highlightColor;
  final ExpiringCache<String, Image> imageCache;
  final VoidCallback onTap;
  final GestureLongPressStartCallback onLongPressStart;

  const CompactRequestTile({
    super.key,
    required this.index,
    required this.request,
    required this.response,
    required this.displayDomain,
    this.includeDateInTime = false,
    this.use12HourFormat,
    this.titleOverride,
    required this.selected,
    required this.isSelectionMode,
    required this.isChecked,
    required this.isRead,
    required this.highlightColor,
    required this.imageCache,
    required this.onTap,
    required this.onLongPressStart,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colorScheme = theme.colorScheme;

    final mutedColor = isDark ? DarkPalette.text3 : colorScheme.onSurfaceVariant.withValues(alpha: 0.72);
    final secondaryTextColor = isDark ? DarkPalette.text2 : colorScheme.onSurfaceVariant;
    final primaryTextColor = isDark ? DarkPalette.text1 : colorScheme.onSurface;
    // 浅色用中性 onSurface 低透明灰，避免 surfaceContainerHighest 带种子色偏色
    final neutralBadgeBg = isDark ? DarkPalette.countBg : colorScheme.onSurface.withValues(alpha: 0.06);
    final errorColor = isDark ? DarkPalette.err : colorScheme.error;
    final warnColor = warnBadgeText(theme);

    final uri = request.requestUri;
    final host = _extractHost(uri);
    final gqlOp = request.graphqlOperationName;

    final use12h = use12HourFormat ?? (AppConfiguration.current?.use12HourFormat == true);
    final timePattern = includeDateInTime
        ? (use12h ? [mm, '-', d, ' ', hh, ':', nn, ':', ss, ' ', am] : [mm, '-', d, ' ', HH, ':', nn, ':', ss])
        : (use12h ? [hh, ':', nn, ':', ss, ' ', am] : [HH, ':', nn, ':', ss]);
    final time = formatDate(request.requestTime, timePattern);

    final typeLabel = _resolveTypeLabel(gqlOp != null);
    final packagesSize = getPackagesSize(request, response).trim();
    final durationText = _resolveDuration();

    final isRowSelected = selected || (isSelectionMode && isChecked);
    final methodCol = isRead ? mutedColor : _methodColor(theme, secondaryTextColor, warnColor, errorColor);
    final statusCol = _statusColor(mutedColor, primaryTextColor, warnColor, errorColor);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: GestureDetector(
        onLongPressStart: onLongPressStart,
        child: Material(
          color: isRowSelected ? primarySoftBg(theme, lightAlpha: 0.10) : Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6.5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (isSelectionMode) ...[
                    Icon(
                      isChecked ? Icons.check_box_outlined : Icons.check_box_outline_blank_outlined,
                      size: 18,
                      color: isChecked ? colorScheme.primary : mutedColor,
                    ),
                    const SizedBox(width: 5),
                  ],
                  _buildAppBadge(neutralBadgeBg, mutedColor),
                  const SizedBox(width: 7),
                  // Method (semantic color) + status code column: plain text, status colored only for 4xx/5xx
                  SizedBox(
                    width: 40,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _methodLabel(),
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10.2,
                            fontWeight: FontWeight.w600,
                            fontFamily: 'monospace',
                            height: 1.15,
                            color: methodCol,
                          ),
                        ),
                        const SizedBox(height: 2.5),
                        Text(
                          _statusLabel(),
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            fontFamily: 'monospace',
                            fontFeatures: const [FontFeature.tabularFigures()],
                            height: 1.15,
                            color: statusCol,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Line 1: Path + Query (or favorite alias); Line 2: Host · Type · Size · Time
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (titleOverride != null && titleOverride!.isNotEmpty)
                          Text(
                            titleOverride!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                              color: highlightColor ?? (isRead ? mutedColor : primaryTextColor),
                            ),
                          )
                        else
                          Text.rich(
                            _buildPathAndQuerySpan(
                              uri,
                              gqlOp,
                              primaryTextColor: primaryTextColor,
                              secondaryTextColor: secondaryTextColor,
                              mutedColor: mutedColor,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        const SizedBox(height: 2.5),
                        Text.rich(
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          TextSpan(
                            style: TextStyle(fontSize: 10.5, height: 1.2, color: secondaryTextColor),
                            children: [
                              if (displayDomain && host.isNotEmpty) ...[
                                TextSpan(text: host),
                                TextSpan(
                                  text: ' · ',
                                  style: TextStyle(color: mutedColor),
                                ),
                              ],
                              if (typeLabel.isNotEmpty) ...[
                                TextSpan(
                                  text: typeLabel,
                                  style: const TextStyle(fontFamily: 'monospace', fontSize: 10.2),
                                ),
                                TextSpan(
                                  text: ' · ',
                                  style: TextStyle(color: mutedColor),
                                ),
                              ],
                              if (packagesSize.isNotEmpty) ...[
                                TextSpan(
                                  text: packagesSize,
                                  style: TextStyle(
                                    color: mutedColor,
                                    fontFamily: 'monospace',
                                    fontSize: 10.2,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                                TextSpan(
                                  text: ' · ',
                                  style: TextStyle(color: mutedColor),
                                ),
                              ],
                              TextSpan(
                                text: time,
                                style: TextStyle(color: mutedColor, fontFeatures: const [FontFeature.tabularFigures()]),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Right-aligned metric column: duration on top, request index below
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        durationText,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          fontFamily: 'monospace',
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.2,
                          color: _durationColor(mutedColor, mutedColor, warnColor, errorColor),
                        ),
                      ),
                      const SizedBox(height: 2.5),
                      Text(
                        '#$index',
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 10,
                          fontFamily: 'monospace',
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.2,
                          color: mutedColor,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Insert zero-width break points only at logical URL delimiters (`/`, `?`, `&`).
  static String _cleanWrap(String input) {
    return input.replaceAll('/', '/\u200B').replaceAll('?', '\u200B?').replaceAll('&', '\u200B&');
  }

  TextSpan _buildPathAndQuerySpan(
    Uri? uri,
    String? gqlOp, {
    required Color primaryTextColor,
    required Color secondaryTextColor,
    required Color mutedColor,
  }) {
    final baseStyle = TextStyle(
      fontSize: 12.5,
      fontFamily: 'monospace',
      height: 1.26,
      color: highlightColor ?? (isRead ? mutedColor : primaryTextColor),
    );

    if (request.protocolVersion == 'MQTT' || request.method == HttpMethod.connect) {
      return TextSpan(
        style: baseStyle.copyWith(fontWeight: FontWeight.w500),
        text: _cleanWrap(request.uri),
      );
    }

    final rawPath = _extractPath(uri);
    final query = (uri != null && uri.hasQuery) ? uri.query : '';

    // 整条路径（目录/端点/query）统一主文本色，仅靠字重分层：端点 w500，其余 w400
    final dirColor = highlightColor ?? (isRead ? mutedColor : primaryTextColor);
    final endpointColor = highlightColor ?? (isRead ? mutedColor : primaryTextColor);
    final queryColor = highlightColor ?? (isRead ? mutedColor : primaryTextColor);

    String dirPart = '';
    String endpointPart = rawPath;
    if (rawPath.length > 1) {
      final trimmed = rawPath.endsWith('/') ? rawPath.substring(0, rawPath.length - 1) : rawPath;
      final lastSlash = trimmed.lastIndexOf('/');
      if (lastSlash >= 0 && lastSlash < trimmed.length - 1) {
        dirPart = rawPath.substring(0, lastSlash + 1);
        endpointPart = rawPath.substring(lastSlash + 1);
      }
    }

    final spans = <InlineSpan>[];

    if (dirPart.isNotEmpty) {
      spans.add(
        TextSpan(
          text: _cleanWrap(dirPart),
          style: TextStyle(color: dirColor, fontWeight: FontWeight.w400),
        ),
      );
    }

    spans.add(
      TextSpan(
        text: endpointPart,
        style: TextStyle(color: endpointColor, fontWeight: FontWeight.w500),
      ),
    );

    if (gqlOp != null && gqlOp.isNotEmpty) {
      spans.add(
        TextSpan(
          text: ' · $gqlOp',
          style: TextStyle(
            fontWeight: FontWeight.w500,
            color: highlightColor ?? (isRead ? mutedColor : secondaryTextColor),
          ),
        ),
      );
    }

    if (query.isNotEmpty) {
      spans.add(
        TextSpan(
          text: _cleanWrap('?$query'),
          style: TextStyle(fontSize: 12, fontFamily: 'monospace', color: queryColor, fontWeight: FontWeight.w400),
        ),
      );
    }

    return TextSpan(style: baseStyle, children: spans);
  }

  Widget _buildAppBadge(Color neutralBadgeBg, Color mutedColor) {
    if (Platform.isIOS) {
      return _fallbackBadge(neutralBadgeBg, mutedColor, _contentIcon());
    }

    final proc = request.processInfo;
    if (proc == null) {
      return _fallbackBadge(neutralBadgeBg, mutedColor, Icons.public);
    }

    if (proc.hasCacheIcon) {
      final cached = imageCache.putIfAbsent(proc.id, () {
        return Image.memory(proc.cacheIcon!, width: 27, height: 27, fit: BoxFit.cover, gaplessPlayback: true);
      });
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(width: 27, height: 27, child: cached),
      );
    }

    return FutureBuilder<Uint8List>(
      future: proc.getIcon(),
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data!.isNotEmpty) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.memory(snapshot.data!, width: 27, height: 27, fit: BoxFit.cover, gaplessPlayback: true),
          );
        }
        return _fallbackBadge(neutralBadgeBg, mutedColor, Icons.apps_rounded);
      },
    );
  }

  Widget _fallbackBadge(Color neutralBadgeBg, Color mutedColor, IconData icon) {
    return Container(
      width: 27,
      height: 27,
      decoration: BoxDecoration(color: neutralBadgeBg, borderRadius: BorderRadius.circular(6)),
      alignment: Alignment.center,
      child: Icon(icon, size: 14, color: mutedColor),
    );
  }

  IconData _contentIcon() {
    if (request.protocolVersion == 'MQTT') return Icons.hub_outlined;
    final ct = response?.contentType;
    if (ct == null) return Icons.http;
    return contentMap[ct] ?? Icons.http;
  }

  String _extractHost(Uri? uri) {
    if (uri != null && uri.host.isNotEmpty) {
      if (uri.hasPort && uri.port != 80 && uri.port != 443) {
        return '${uri.host}:${uri.port}';
      }
      return uri.host;
    }
    return request.hostAndPort?.host ?? '';
  }

  String _extractPath(Uri? uri) {
    if (request.protocolVersion == 'MQTT' || request.method == HttpMethod.connect) {
      return request.uri;
    }
    final p = uri?.path ?? request.path;
    return p.isEmpty ? '/' : p;
  }

  String _methodLabel() {
    if (request.protocolVersion == 'MQTT') return 'MQTT';
    if (request.isWebSocket || response?.isWebSocket == true) return 'WS';
    final name = request.method.name;
    if (name == 'DELETE') return 'DEL';
    if (name == 'OPTIONS') return 'OPT';
    if (name == 'CONNECT') return 'CONN';
    return name;
  }

  String _statusLabel() {
    if (request.protocolVersion == 'MQTT') {
      return '${request.messages.length}p';
    }
    final code = response?.status.code;
    if (code == null || code == 0) return '—';
    if (code < 0) return 'ERR';
    return '$code';
  }

  /// 方法语义色：读=绿、写=琥珀、PUT 类=主色蓝、DELETE=错误红；MQTT/CONNECT 保持中性
  Color _methodColor(ThemeData theme, Color neutralColor, Color warnColor, Color errorColor) {
    switch (request.method) {
      case HttpMethod.get:
      case HttpMethod.head:
      case HttpMethod.options:
      case HttpMethod.trace:
        return okColor(theme);
      case HttpMethod.post:
      case HttpMethod.patch:
        return warnColor;
      case HttpMethod.put:
      case HttpMethod.propfind:
      case HttpMethod.report:
        return theme.colorScheme.primary;
      case HttpMethod.delete:
        return errorColor;
      case HttpMethod.mqtt:
      case HttpMethod.connect:
        return neutralColor;
    }
  }

  Color _statusColor(Color mutedColor, Color neutralColor, Color warnColor, Color errorColor) {
    if (request.protocolVersion == 'MQTT') {
      return isRead ? mutedColor : neutralColor;
    }
    final code = response?.status.code;
    if (code == null || code == 0) return mutedColor;
    if (code < 0 || code >= 500) {
      return errorColor;
    }
    if (code >= 400) {
      return warnColor;
    }
    return isRead ? mutedColor : neutralColor;
  }

  String _resolveTypeLabel(bool isGraphql) {
    if (request.protocolVersion == 'MQTT') return 'MQTT';
    if (request.isWebSocket || response?.isWebSocket == true) return 'WS';
    if (isGraphql) return 'GQL';
    final ct = response?.contentType;
    if (ct == null || ct == ContentType.http) return '';
    if (ct == ContentType.formUrl || ct == ContentType.formData) return 'FORM';
    return ct.name.toUpperCase();
  }

  String _resolveDuration() {
    if (request.protocolVersion == 'MQTT') {
      return '${request.messages.length} pkt';
    }
    if (response == null || response?.status.code == 0) return '—';
    final reqTime = request.requestTime;
    final resTime = response?.responseTime;
    if (resTime != null && resTime.isBefore(reqTime)) {
      return '—';
    }
    final cost = response!.costTime();
    if (cost.isEmpty || cost.startsWith('-')) return '—';
    return cost;
  }

  Color _durationColor(Color normalColor, Color mutedColor, Color warnColor, Color errorColor) {
    if (response == null || response?.status.code == 0) return mutedColor;
    final reqTime = request.requestTime;
    final resTime = response?.responseTime;
    if (resTime != null) {
      final ms = resTime.difference(reqTime).inMilliseconds;
      if (ms < 0) return mutedColor;
      if (ms >= 2000) return errorColor;
      if (ms >= 800) return warnColor;
    }
    return normalColor;
  }
}
