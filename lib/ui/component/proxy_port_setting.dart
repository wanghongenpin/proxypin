import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/utils/ip.dart';

/// Android 局域网模式继续使用本机网卡地址；仅本机模式及其他平台统一走回环地址。
Future<String> localProxyHost(Configuration configuration, {bool readCache = true}) async {
  if (Platform.isAndroid && !configuration.bindLocalOnly) {
    return localIp(readCache: readCache);
  }
  return InternetAddress.loopbackIPv4.address;
}

/// 切换监听地址。代理重启成功后，再把运行中的 Android 本机 VPN 切到回环地址。
Future<void> updateBindLocalOnly(ProxyServer proxyServer, bool value) async {
  final configuration = proxyServer.configuration;
  if (configuration.bindLocalOnly == value) return;

  configuration.bindLocalOnly = value;
  await configuration.flushConfig();
  if (!proxyServer.isRunning) return;

  await proxyServer.restart();
  if (value && Platform.isAndroid && await Vpn.isRunning()) {
    Vpn.restartVpn(InternetAddress.loopbackIPv4.address, proxyServer.port, configuration);
  }
}

void showBindLocalOnlyError(BuildContext context, Object error) {
  logger.e('update proxy bind address failed', error: error);
  FlutterToastr.show(AppLocalizations.of(context)!.fail, context, duration: 3);
}

class PortWidget extends StatefulWidget {
  final ProxyServer proxyServer;
  final TextStyle? textStyle;
  final String? title;

  /// 前导图标（手机端设置页传 22px 语义色淡色块；桌面端不传保持原样）
  final Widget? leading;

  const PortWidget({super.key, required this.proxyServer, this.textStyle, this.title, this.leading});

  @override
  State<StatefulWidget> createState() {
    return _PortState();
  }
}

class _PortState extends State<PortWidget> {
  final textController = TextEditingController();
  final FocusNode portFocus = FocusNode();

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    textController.text = widget.proxyServer.port.toString();
    portFocus.addListener(() async {
      //失去焦点
      if (!portFocus.hasFocus && textController.text != widget.proxyServer.port.toString()) {
        final port = int.tryParse(textController.text) ?? -1;
        if (port < 0 || port > 65535) {
          textController.text = widget.proxyServer.port.toString();
          FlutterToastr.show("Port out of range 0-65535", context, duration: 3);
          return;
        }

        widget.proxyServer.configuration.port = port;

        if (widget.proxyServer.isRunning) {
          String message = localizations.proxyPortRepeat(widget.proxyServer.port);
          widget.proxyServer.restart().catchError((e) => FlutterToastr.show(message, context, duration: 3));
        }
        widget.proxyServer.configuration.flushConfig();
      }
    });
  }

  @override
  void dispose() {
    portFocus.dispose();
    textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      if (widget.leading != null) ...[
        // 对齐 menuTile 的 ListTile 节奏：14 内边距 + 28 图标 + 16 标题间隔（标题 x=58；
        // 本 SDK 的 ListTile 前导槽即图标自然宽，无 minLeadingWidth 补位）
        const Padding(padding: EdgeInsets.only(left: 14)),
        widget.leading!,
        const SizedBox(width: 16),
      ] else
        const Padding(padding: EdgeInsets.only(left: 15)),
      Text(widget.title ?? localizations.port, style: widget.textStyle),
      // 手机端（带 leading）：文案在左、输入框顶到右缘，与卡片内其他行尾控件对齐；桌面端保持紧跟文案
      if (widget.leading != null) const Spacer(),
      SizedBox(
          width: 80,
          child: TextFormField(
            focusNode: portFocus,
            controller: textController,
            textAlign: TextAlign.center,
            onTapOutside: (event) => portFocus.unfocus(),
            keyboardType: TextInputType.datetime,
            inputFormatters: <TextInputFormatter>[
              LengthLimitingTextInputFormatter(5),
              FilteringTextInputFormatter.allow(RegExp("[0-9]"))
            ],
            decoration: const InputDecoration(),
          )),
      if (widget.leading != null) const Padding(padding: EdgeInsets.only(right: 14)),
    ]);
  }
}
