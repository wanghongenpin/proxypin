import 'dart:io';
import 'dart:typed_data';

import 'package:date_format/date_format.dart';
import 'package:flutter/material.dart';
import 'package:proxypin/network/http/content_type.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/cache.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/configuration.dart';

/// Compact mobile request row preserving ProxyPin's native palette while improving
/// URL/query readability, method/status badges, real payload size, and 12h/24h timestamps.
class CompactRequestTile extends StatelessWidget {
  final int index;
  final HttpRequest request;
  final HttpResponse? response;
  final bool displayDomain;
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

    final mutedColor = isDark ? DarkPalette.text3 : const Color(0xFF6E7781);
    final secondaryTextColor = isDark ? DarkPalette.text2 : const Color(0xFF57606A);

    final uri = request.requestUri;
    final host = _extractHost(uri);
    final gqlOp = request.graphqlOperationName;

    final use12h = AppConfiguration.current?.use12HourFormat == true;
    final time = formatDate(
      request.requestTime,
      use12h ? [hh, ':', nn, ':', ss, ' ', am] : [HH, ':', nn, ':', ss],
    );
    final typeLabel = _resolveTypeLabel(gqlOp != null);
    final totalSize = _formatBytes(_computeTotalBytes());
    final durationText = _resolveDuration();

    final isRowSelected = selected || (isSelectionMode && isChecked);
    final methodCol = isRead ? mutedColor : _methodColor(isDark);
    final statusCol = _statusColor(theme, isDark, mutedColor);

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
                      color: isChecked ? theme.colorScheme.primary : mutedColor,
                    ),
                    const SizedBox(width: 5),
                  ],
                  _buildAppBadge(isDark, mutedColor),
                  const SizedBox(width: 7),
                  // Method badge + status code column
                  SizedBox(
                    width: 40,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 1.2),
                          decoration: BoxDecoration(
                            color: methodCol.withValues(alpha: isDark ? 0.14 : 0.09),
                            borderRadius: BorderRadius.circular(3.5),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            _methodLabel(),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 10.2,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'monospace',
                              height: 1.15,
                              color: methodCol,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2.5),
                        Center(
                          child: Text(
                            _statusLabel(),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'monospace',
                              fontFeatures: const [FontFeature.tabularFigures()],
                              height: 1.15,
                              color: statusCol,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Line 1: Path + Query; Line 2: Host · Type · Time · Duration · Size · #Index
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text.rich(
                          _buildPathAndQuerySpan(uri, gqlOp, isDark, mutedColor),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2.5),
                        Text.rich(
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          TextSpan(
                            style: TextStyle(
                              fontSize: 10.5,
                              height: 1.2,
                              color: secondaryTextColor,
                            ),
                            children: [
                              if (displayDomain && host.isNotEmpty) ...[
                                TextSpan(text: host),
                                TextSpan(text: ' · ', style: TextStyle(color: mutedColor)),
                              ],
                              if (typeLabel.isNotEmpty) ...[
                                TextSpan(
                                  text: typeLabel,
                                  style: const TextStyle(fontFamily: 'monospace', fontSize: 10.2),
                                ),
                                TextSpan(text: ' · ', style: TextStyle(color: mutedColor)),
                              ],
                              TextSpan(
                                text: time,
                                style: TextStyle(
                                  color: mutedColor,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                              TextSpan(text: ' · ', style: TextStyle(color: mutedColor)),
                              TextSpan(
                                text: '#$index',
                                style: TextStyle(
                                  color: isDark ? const Color(0xFF4DB6AC) : Colors.teal,
                                  fontFamily: 'monospace',
                                  fontSize: 10.2,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Duration and payload size column
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        durationText,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          fontFamily: 'monospace',
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.2,
                          color: _durationColor(
                            theme,
                            isDark,
                            isRead ? mutedColor : (isDark ? DarkPalette.text1 : const Color(0xFF1F2328)),
                            mutedColor,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2.5),
                      Text(
                        totalSize,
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
    return input
        .replaceAll('/', '/\u200B')
        .replaceAll('?', '\u200B?')
        .replaceAll('&', '\u200B&');
  }

  TextSpan _buildPathAndQuerySpan(Uri? uri, String? gqlOp, bool isDark, Color mutedColor) {
    final baseStyle = TextStyle(
      fontSize: 11.5,
      fontFamily: 'monospace',
      height: 1.26,
      color: highlightColor ??
          (isRead ? mutedColor : (isDark ? DarkPalette.text1 : const Color(0xFF1F2328))),
    );

    if (request.protocolVersion == 'MQTT' || request.method == HttpMethod.connect) {
      return TextSpan(
        style: baseStyle.copyWith(fontWeight: FontWeight.w600),
        text: _cleanWrap(request.uri),
      );
    }

    final rawPath = _extractPath(uri);
    final query = (uri != null && uri.hasQuery) ? uri.query : '';

    final dirColor = highlightColor ??
        (isRead
            ? mutedColor
            : (isDark ? const Color(0xFFD0D7DE) : const Color(0xFF374151)));
    final endpointColor = highlightColor ??
        (isRead
            ? mutedColor
            : (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF0F172A)));
    final queryColor = highlightColor ??
        (isRead
            ? mutedColor
            : (isDark ? const Color(0xFF79C0FF) : const Color(0xFF0969DA)));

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
          style: TextStyle(color: dirColor, fontWeight: FontWeight.w600),
        ),
      );
    }

    spans.add(
      TextSpan(
        text: endpointPart,
        style: TextStyle(color: endpointColor, fontWeight: FontWeight.w600),
      ),
    );

    if (gqlOp != null && gqlOp.isNotEmpty) {
      spans.add(
        TextSpan(
          text: ' · $gqlOp',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: graphqlOperationColor(request.graphqlOperationType),
          ),
        ),
      );
    }

    if (query.isNotEmpty) {
      spans.add(
        TextSpan(
          text: _cleanWrap('?$query'),
          style: TextStyle(
            fontSize: 11,
            fontFamily: 'monospace',
            color: queryColor,
            fontWeight: FontWeight.w400,
          ),
        ),
      );
    }

    return TextSpan(style: baseStyle, children: spans);
  }

  Widget _buildAppBadge(bool isDark, Color mutedColor) {
    if (Platform.isIOS) {
      return _fallbackBadge(isDark, mutedColor, _contentIcon());
    }

    final proc = request.processInfo;
    if (proc == null) {
      return _fallbackBadge(isDark, mutedColor, Icons.public);
    }

    if (proc.hasCacheIcon) {
      final cached = imageCache.putIfAbsent(proc.id, () {
        return Image.memory(proc.cacheIcon!, width: 27, height: 27, fit: BoxFit.cover, gaplessPlayback: true);
      });
      return ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 27, height: 27, child: cached));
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
        return _fallbackBadge(isDark, mutedColor, Icons.apps_rounded);
      },
    );
  }

  Widget _fallbackBadge(bool isDark, Color mutedColor, IconData icon) {
    return Container(
      width: 27,
      height: 27,
      decoration: BoxDecoration(
        color: isDark ? DarkPalette.countBg : const Color(0xFFEEF1F5),
        borderRadius: BorderRadius.circular(6),
      ),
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

  Color _methodColor(bool isDark) {
    if (request.protocolVersion == 'MQTT' || request.isWebSocket || response?.isWebSocket == true) {
      return isDark ? DarkPalette.ws : const Color(0xFF7C3AED);
    }
    switch (request.method) {
      case HttpMethod.get:
        return isDark ? const Color(0xFF58A6FF) : const Color(0xFF0969DA);
      case HttpMethod.post:
        return isDark ? DarkPalette.ok : const Color(0xFF1A7F37);
      case HttpMethod.put:
      case HttpMethod.patch:
        return isDark ? DarkPalette.warn : const Color(0xFFB35900);
      case HttpMethod.delete:
        return isDark ? DarkPalette.err : const Color(0xFFCF222E);
      default:
        return isDark ? DarkPalette.text2 : const Color(0xFF57606A);
    }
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

  Color _statusColor(ThemeData theme, bool isDark, Color mutedColor) {
    if (request.protocolVersion == 'MQTT') {
      return isDark ? const Color(0xFF4DB6AC) : Colors.teal;
    }
    final code = response?.status.code;
    if (code == null || code == 0) return mutedColor;
    if (code < 0 || code >= 500) {
      return isDark ? DarkPalette.err : const Color(0xFFCF222E);
    }
    if (code >= 400) {
      return warnBadgeText(theme);
    }
    if (code >= 300) {
      return isDark ? DarkPalette.put : const Color(0xFF0969DA);
    }
    if (code >= 200) {
      return okColor(theme);
    }
    return mutedColor;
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
    final cost = response?.costTime();
    if (cost == null || cost.isEmpty || cost.startsWith('-')) return '—';
    return cost;
  }

  Color _durationColor(ThemeData theme, bool isDark, Color normalColor, Color mutedColor) {
    if (response == null || response?.status.code == 0) return mutedColor;
    final reqTime = request.requestTime;
    final resTime = response?.responseTime;
    if (resTime != null) {
      final ms = resTime.difference(reqTime).inMilliseconds;
      if (ms < 0) return mutedColor;
      if (ms >= 2000) return isDark ? DarkPalette.err : const Color(0xFFCF222E);
      if (ms >= 800) return warnBadgeText(theme);
    }
    return normalColor;
  }

  int _computeTotalBytes() {
    final reqBytes = request.packageSize ??
        request.body?.length ??
        (request.contentLength > 0 ? request.contentLength : 0);
    final resBytes = response?.packageSize ??
        response?.body?.length ??
        ((response != null && response!.contentLength > 0) ? response!.contentLength : 0);
    return reqBytes + resBytes;
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '—';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      final kb = bytes / 1024;
      return kb >= 100 ? '${kb.toStringAsFixed(0)} KB' : '${kb.toStringAsFixed(1)} KB';
    }
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }
}
