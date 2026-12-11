/*
 * Copyright 2026 Hongen Wang All rights reserved.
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

import '../client_hello.dart';
import 'emudhra.dart';

/// 一条经过真实旧客户端样本验证的 Auto 规则。
///
/// JA3 是必要条件；配置了 UA 规则时，CONNECT 请求必须带有匹配的 User-Agent。
/// 缺少 UA、UA 不匹配或 ClientHello 无法解析时均不命中，避免把其他客户端误判为旧客户端。
class LegacyClientRule {
  final String chainId;
  final Set<String> ja3Hashes;
  final List<RegExp> userAgentPatterns;

  LegacyClientRule({required this.chainId, required this.ja3Hashes, this.userAgentPatterns = const []}) {
    if (ja3Hashes.isEmpty) {
      throw ArgumentError.value(ja3Hashes, 'ja3Hashes', 'At least one verified JA3 hash is required');
    }
  }

  bool matches(TlsClientHello clientHello, String? userAgent) {
    if (!ja3Hashes.contains(clientHello.ja3Hash)) {
      return false;
    }
    if (userAgentPatterns.isEmpty) {
      return true;
    }
    if (userAgent == null || userAgent.isEmpty) {
      return false;
    }
    return userAgentPatterns.any((pattern) => pattern.hasMatch(userAgent));
  }
}

/// Auto 只对已验证的客户端特征使用兼容链；未命中时返回 null，继续使用普通 CA。
class LegacyChainSelector {
  LegacyChainSelector._();

  /// 真实样本验证后再加入映射。不要凭 Android/iOS 版本号或 SNI 推测客户端信任库。
  static const List<LegacyClientRule> verifiedRules = <LegacyClientRule>[];

  /// 返回本次连接强制使用的固定链 ID；null 表示普通 ProxyPin/用户导入 CA。
  static String? resolve(
    String configuredChain, {
    TlsClientHello? clientHello,
    String? userAgent,
    List<LegacyClientRule> rules = verifiedRules,
  }) {
    var mode = EmudhraChains.normalize(configuredChain);
    if (mode == EmudhraChains.off) {
      return null;
    }
    if (mode != EmudhraChains.auto) {
      return mode;
    }
    if (clientHello == null) {
      return null;
    }

    var ua = userAgent?.trim();
    if (ua?.isEmpty == true) {
      ua = null;
    }

    String? selected;
    for (var rule in rules) {
      var chain = EmudhraChains.byId(rule.chainId);
      if (chain == null || !rule.matches(clientHello, ua)) {
        continue;
      }
      // 规则冲突时宁可使用普通 CA，也不按列表顺序猜测。
      if (selected != null && selected != chain.id) {
        return null;
      }
      selected = chain.id;
    }

    return selected;
  }
}
