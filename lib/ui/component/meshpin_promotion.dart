import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/native/native_method.dart';
import 'package:proxypin/ui/component/app_colors.dart';
import 'package:proxypin/ui/component/svg_icon.dart';
import 'package:url_launcher/url_launcher.dart';

const meshPinAppStoreUrl = 'https://apps.apple.com/app/id6801430896';
const meshPinTestFlightUrl = 'https://testflight.apple.com/join/4ZhMJVSn';
const meshPinDownloadPageUrl = 'https://www.meshpin.xyz/download.html';
const meshPinOfficialUrl = 'https://www.meshpin.xyz/';

/// 根据平台和 iOS 的 App Store 账号地区选择地址：
/// iOS 中国大陆区（CN）走 TestFlight，其他地区走 App Store，无法识别地区时回退到下载页；
/// 其他平台优先直达下载页（Linux 下载页暂无安装项，仍走官网）。
Uri meshPinDownloadUri({String? operatingSystem, String? appStoreCountryCode}) {
  final os = operatingSystem ?? Platform.operatingSystem;
  if (os != 'ios') return Uri.parse(os == 'linux' ? meshPinOfficialUrl : meshPinDownloadPageUrl);
  final countryCode = appStoreCountryCode?.trim().toUpperCase();
  if (countryCode == null || countryCode.isEmpty) return Uri.parse(meshPinDownloadPageUrl);
  // StoreKit 的 countryCode 使用 ISO 3166-1 alpha-3（中国大陆为 CHN），同时兼容两位代码。
  final isMainlandChina = countryCode == 'CHN' || countryCode == 'CN';
  return Uri.parse(isMainlandChina ? meshPinTestFlightUrl : meshPinAppStoreUrl);
}

/// iOS 先读取当前 App Store 账号地区，再按地区打开下载地址。
Future<void> openMeshPinDownload() async {
  final os = Platform.operatingSystem;
  final countryCode = os == 'ios' ? await NativeMethod.appStoreCountryCode() : null;
  await launchUrl(
    meshPinDownloadUri(operatingSystem: os, appStoreCountryCode: countryCode),
    mode: LaunchMode.externalApplication,
  );
}

/// 自家作品推广入口：保持低调，仅展示名称、简介和外链图标。
class MeshPinListTile extends StatelessWidget {
  final bool dense;
  final EdgeInsetsGeometry contentPadding;

  const MeshPinListTile({
    super.key,
    this.dense = false,
    this.contentPadding = const EdgeInsets.symmetric(horizontal: 16),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;

    return ListTile(
      dense: dense,
      contentPadding: contentPadding,
      leading: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: AppColors.tint(AppColors.meshPin, brightness),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Center(child: SvgIcon('globe', size: 17, color: AppColors.icon(AppColors.meshPin, brightness))),
      ),
      title: Text('MeshPin', style: dense ? null : const TextStyle(fontSize: 15)),
      subtitle: Text(AppLocalizations.of(context)!.meshPinSubtitle, style: TextStyle(fontSize: dense ? 11 : 12)),
      trailing: Icon(Icons.open_in_new, size: dense ? 20 : 22, color: theme.colorScheme.onSurfaceVariant),
      onTap: () async {
        await openMeshPinDownload();
      },
    );
  }
}
