import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:proxypin/network/util/logger.dart';

class NativeMethod {
  static const MethodChannel _channel = MethodChannel('com.proxypin/method');

  /// 检查本地网络（Wi-Fi 或以太网）是否可用 (仅限 iOS)。
  ///
  /// 返回 `true` 如果本地网络可用，否则返回 `false`。
  static Future<bool> requestLocalNetworkAccess() async {
    try {
      final bool isAvailable = await _channel.invokeMethod('requestLocalNetwork');
      logger.d("[NativeMethod] requestLocalNetworkAccess => $isAvailable");
      return isAvailable;
    } on PlatformException catch (e) {
      logger.e("[NativeMethod] requestLocalNetworkAccess error: '${e.message}'.");
      return false;
    }
  }

  /// iOS: 检查给定 PEM 证书是否已安装到系统钥匙串
  static Future<bool> isCaInstalled(String pem) async {
    try {
      final bool installed = await _channel.invokeMethod('isCaInstalled', {"pem": pem});
      return installed;
    } on PlatformException catch (e) {
      logger.e("[NativeMethod] isCaInstalled error: ${e.message}");
      return false;
    }
  }

  /// iOS: 基于 SSL 策略校验证书链（leaf + CA），仅当 CA 被系统信任时返回 true
  static Future<bool> evaluateChainTrusted(String leafPem, String caPem, {String? host}) async {
    try {
      final bool trusted = await _channel.invokeMethod('evaluateChainTrusted', {
        'leafPem': leafPem,
        'caPem': caPem,
        if (host != null) 'host': host,
      });
      return trusted;
    } on PlatformException catch (e) {
      logger.e("[NativeMethod] evaluateChainTrusted error: ${e.message}");
      return false;
    }
  }

  /// iOS: 当前 App Store 账号所在国家/地区代码（ISO 3166-1 alpha-3，如 CHN、USA），获取失败返回 null
  static Future<String?> appStoreCountryCode() async {
    if (!Platform.isIOS) return null;
    try {
      return await _channel.invokeMethod<String>('appStoreCountryCode');
    } on PlatformException catch (e) {
      logger.e("[NativeMethod] appStoreCountryCode error: ${e.message}");
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
