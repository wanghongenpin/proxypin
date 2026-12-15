import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/ui/component/meshpin_promotion.dart';

void main() {
  test('iOS in mainland China opens TestFlight', () {
    expect(
      meshPinDownloadUri(operatingSystem: 'ios', appStoreCountryCode: 'CN').toString(),
      'https://testflight.apple.com/join/4ZhMJVSn',
    );
  });

  test('iOS in other regions opens the MeshPin App Store listing', () {
    expect(
      meshPinDownloadUri(operatingSystem: 'ios', appStoreCountryCode: 'US').toString(),
      'https://apps.apple.com/app/id6801430896',
    );
  });

  test('iOS without storefront information opens the MeshPin download page', () {
    expect(
      meshPinDownloadUri(operatingSystem: 'ios').toString(),
      'https://www.meshpin.xyz/download.html',
    );
  });

  test('Android, macOS and Windows open the MeshPin download page', () {
    for (final os in ['android', 'macos', 'windows']) {
      expect(
        meshPinDownloadUri(operatingSystem: os).toString(),
        'https://www.meshpin.xyz/download.html',
      );
    }
  });

  test('Linux opens the MeshPin official website', () {
    expect(
      meshPinDownloadUri(operatingSystem: 'linux').toString(),
      'https://www.meshpin.xyz/',
    );
  });

  testWidgets('MeshPin tile presents networking and remote desktop features', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: MeshPinListTile()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('MeshPin'), findsOneWidget);
    expect(
      find.text('Private mesh networking and remote desktop across your devices'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.open_in_new), findsOneWidget);
  });
}
