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

import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/util/url_pattern.dart';

/// API（URL 路径）粒度的抓包过滤。
///
/// 与工作在 CONNECT/SNI 层、不解密流量的 [HostFilter] 不同，本过滤在 HTTPS
/// 解密完成、HTTP 请求行可解析之后，按完整请求 URL 匹配，只决定该请求是否
/// 进入抓包记录，不改变连接本身的转发。因此它只能在通过域名过滤并完成
/// SSL 解密的流量上生效。
class ApiFilter {
  /// API 白名单
  static final ApiRuleList whitelist = ApiRuleList();

  /// API 黑名单
  static final ApiRuleList blacklist = ApiRuleList();

  /// 是否过滤（不记录）该 URL。
  ///
  /// 白名单启用时，不在白名单内的 URL 一律过滤；
  /// 否则黑名单命中的 URL 被过滤。
  static bool filter(String? url) {
    if (url == null) {
      return false;
    }

    if (whitelist.enabled) {
      return whitelist.list.every((element) => !element.hasMatch(url));
    }

    if (blacklist.enabled) {
      return blacklist.list.any((element) => element.hasMatch(url));
    }
    return false;
  }
}

/// API 规则列表，规则以通配符形式书写（`*` 匹配任意字符序列），
/// 编译为正则后复用 [HostList] 的持久化与增删逻辑。
class ApiRuleList extends HostList {
  @override
  void add(String reg) {
    var regExp = UrlPattern.toRegExp(reg.trim());
    list.removeWhere((element) => element.pattern == regExp.pattern);
    list.add(regExp);
  }

  @override
  void remove(String reg) {
    list.removeWhere((element) => element.pattern == UrlPattern.toRegExpString(reg.trim()));
  }
}
