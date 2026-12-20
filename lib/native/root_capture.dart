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

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/util/logger.dart';

class RootCaptureResult {
  final bool success;
  final String message;

  const RootCaptureResult({required this.success, required this.message});

  factory RootCaptureResult.fromMap(dynamic raw) {
    if (raw is Map) {
      return RootCaptureResult(
        success: raw['success'] == true,
        message: raw['message']?.toString() ?? '',
      );
    }
    return const RootCaptureResult(success: false, message: 'Unexpected response');
  }
}

/// Root-based transparent capture via iptables REDIRECT (no VpnService required).
///
/// Solves common Android root capture issues:
/// - Own-UID loop exclusion (`-m owner --uid-owner`)
/// - Private/LAN subnet bypass
/// - Dedicated iptables chains (`PROXYPIN_NAT` / `PROXYPIN_FILTER`)
/// - Optional QUIC (UDP 443) block so HTTP/3 falls back to TCP HTTPS
/// - Optional IPv6 443 leak blocking
/// - Optional fallback global `http_proxy` (with original value restore)
/// - Foreground service + PARTIAL_WAKE_LOCK survival on Android 14+
/// - Command timeouts so stop/start never freezes UI
class RootCapture {
  static const MethodChannel _channel = MethodChannel('com.proxy/rootCapture');

  static final ValueNotifier<bool> isActive = ValueNotifier<bool>(false);

  static bool get supported => Platform.isAndroid;

  static Future<bool> checkRoot() async {
    if (!supported) return false;
    try {
      final result = await _channel.invokeMethod<bool>('checkRoot');
      return result == true;
    } catch (e) {
      logger.w('RootCapture.checkRoot error: $e');
      return false;
    }
  }

  static Future<bool> isRunning() async {
    if (!supported) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isRunning');
      if (result != null) {
        isActive.value = result;
        return result;
      }
      return isActive.value;
    } catch (e) {
      logger.w('RootCapture.isRunning error: $e');
      return isActive.value;
    }
  }

  static Future<RootCaptureResult> start({
    required int port,
    Configuration? configuration,
    bool blockQuic = true,
    bool blockIpv6 = true,
    bool captureLan = false,
    bool enableSystemProxyFallback = false,
  }) async {
    if (!supported) {
      return const RootCaptureResult(success: false, message: 'Root capture is only supported on Android');
    }
    final allowApps = (configuration != null && configuration.appWhitelistEnabled)
        ? List<String>.from(configuration.appWhitelist)
        : <String>[];
    final disallowApps = (allowApps.isEmpty && configuration?.appBlacklist != null)
        ? List<String>.from(configuration!.appBlacklist!)
        : <String>[];

    // Mark active BEFORE invoking native start so redirected packets arriving immediately aren't dropped.
    isActive.value = true;
    try {
      final raw = await _channel.invokeMethod('startRootCapture', {
        'proxyPort': port,
        'allowApps': allowApps,
        'disallowApps': disallowApps,
        'blockQuic': blockQuic,
        'blockIpv6': blockIpv6,
        'captureLan': captureLan,
        'setHttpProxyFallback': enableSystemProxyFallback,
      });
      final res = RootCaptureResult.fromMap(raw);
      isActive.value = res.success;
      return res;
    } catch (e) {
      isActive.value = false;
      return RootCaptureResult(success: false, message: e.toString());
    }
  }

  static Future<RootCaptureResult> stop() async {
    if (!supported) {
      return const RootCaptureResult(success: true, message: 'Not supported');
    }
    try {
      final raw = await _channel.invokeMethod('stopRootCapture');
      final res = RootCaptureResult.fromMap(raw);
      isActive.value = false;
      return res;
    } catch (e) {
      isActive.value = false;
      return RootCaptureResult(success: false, message: e.toString());
    }
  }

  static Future<void> cleanupStaleRules() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('cleanupStaleRules');
      isActive.value = false;
    } catch (e) {
      logger.w('RootCapture.cleanupStaleRules error: $e');
    }
  }

  static Future<String> getDiagnostics() async {
    if (!supported) return 'Android only';
    try {
      return await _channel.invokeMethod<String>('getDiagnostics') ?? '';
    } catch (e) {
      return 'Diagnostics error: $e';
    }
  }

  /// Acquire or release a PARTIAL_WAKE_LOCK (fixes Android deep-sleep issue #1062).
  static Future<bool> setWakeLock(bool enabled) async {
    if (!supported) return false;
    try {
      final res = await _channel.invokeMethod<bool>('setWakeLock', {'enabled': enabled});
      return res == true;
    } catch (e) {
      logger.w('RootCapture.setWakeLock error: $e');
      return false;
    }
  }
}
