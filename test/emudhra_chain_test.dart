import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/asn1/asn1_parser.dart';
import 'package:pointycastle/asn1/primitives/asn1_integer.dart';
import 'package:pointycastle/asn1/primitives/asn1_object_identifier.dart';
import 'package:pointycastle/asn1/primitives/asn1_octet_string.dart';
import 'package:pointycastle/asn1/primitives/asn1_sequence.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/util/cert/emudhra.dart';
import 'package:proxypin/network/util/cert/extension.dart';
import 'package:proxypin/network/util/cert/x509.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/network/util/crypto.dart';
import 'package:proxypin/network/util/file_read.dart';
import 'package:proxypin/ui/component/legacy_ca_chain_setting.dart';

final _certificatePattern = RegExp(r'-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----');

List<String> _certificatePems(String pem) =>
    _certificatePattern.allMatches(pem).map((match) => match.group(0)!.trim()).toList();

ASN1Sequence _tbs(String pem) {
  var top = ASN1Parser(CryptoUtils.getBytesFromPEMString(pem)).nextObject() as ASN1Sequence;
  return top.elements!.first as ASN1Sequence;
}

Uint8List _issuerDnBytes(String pem) {
  var tbs = _tbs(pem);
  var hasVersion = tbs.elements!.first is! ASN1Integer;
  var issuer = tbs.elements![hasVersion ? 3 : 2] as ASN1Sequence;
  return issuer.encodedBytes!;
}

Uint8List? _extensionValue(String pem, String oid) {
  for (var element in _tbs(pem).elements!) {
    if (element.tag != 0xA3) {
      continue;
    }
    var extensions = ASN1Parser(element.valueBytes!).nextObject() as ASN1Sequence;
    for (var item in extensions.elements!) {
      var sequence = item as ASN1Sequence;
      var extensionOid = (sequence.elements!.first as ASN1ObjectIdentifier).objectIdentifierAsString;
      if (extensionOid == oid) {
        return (sequence.elements!.last as ASN1OctetString).octets;
      }
    }
  }
  return null;
}

Uint8List? _subjectKeyIdentifier(String pem) {
  var value = _extensionValue(pem, '2.5.29.14');
  if (value == null) {
    return null;
  }
  return (ASN1Parser(value).nextObject() as ASN1OctetString).octets;
}

Uint8List? _authorityKeyIdentifier(String pem) {
  var value = _extensionValue(pem, '2.5.29.35');
  if (value == null) {
    return null;
  }
  return (ASN1Parser(value).nextObject() as ASN1Sequence).elements!.first.valueBytes;
}

Future<void> pumpLegacyChainSetting(WidgetTester tester, Configuration configuration, {bool desktop = false}) async {
  final view = tester.view;
  view.physicalSize = const Size(1200, 1600);
  view.devicePixelRatio = 1;
  addTearDown(view.resetPhysicalSize);
  addTearDown(view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: LegacyCaChainSetting(configuration: configuration, desktop: desktop),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String? previousHome;
  late Directory tempHome;

  setUpAll(() async {
    previousHome = FileRead.userHome;
    tempHome = await Directory.systemTemp.createTemp('proxypin-emudhra-test');
    FileRead.userHome = tempHome.path;
  });

  tearDownAll(() async {
    FileRead.userHome = previousHome;
    await tempHome.delete(recursive: true);
  });

  tearDown(() {
    Configuration.fromJson({'emudhraChain': EmudhraChains.off});
  });

  test('all fixed chains contain matching keys and ordered certificates', () {
    var ids = EmudhraChains.all.map((chain) => chain.id).toSet();
    expect(ids, hasLength(EmudhraChains.all.length));

    for (var chain in EmudhraChains.all) {
      expect(chain.privateKey, isA<ECPrivateKey>(), reason: chain.id);
      expect(
        X509Utils.subjectPublicKeyIdentity(chain.issuerCertPem),
        CryptoUtils.publicKeyIdentity(chain.privateKey),
        reason: chain.id,
      );
      expect(chain.issuerDnBytes, X509Utils.subjectDnBytesFromPem(chain.issuerCertPem), reason: chain.id);
      expect(chain.chainCertPems, isNotEmpty, reason: chain.id);
      expect(chain.chainCertPems, isNot(contains(chain.issuerCertPem)), reason: chain.id);

      var handshake = CertificateManager.certificateChainForHandshake('leaf', chain.issuerCertPem, chain.chainPem);
      var pems = _certificatePems(handshake);
      expect(pems, [chain.issuerCertPem, ...chain.chainCertPems].map((pem) => pem.trim()).toList(), reason: chain.id);
    }
  });

  test('unsupported ids normalize to off and auto remains a separate selection mode', () {
    for (var id in [null, '', EmudhraChains.off, 'unknown']) {
      expect(EmudhraChains.normalize(id), EmudhraChains.off);
      expect(EmudhraChains.byId(id), isNull);
    }
    expect(EmudhraChains.normalize(EmudhraChains.auto), EmudhraChains.auto);
    expect(EmudhraChains.byId(EmudhraChains.auto), isNull);
    for (var chain in EmudhraChains.all) {
      expect(EmudhraChains.normalize(chain.id), chain.id);
      expect(EmudhraChains.byId(chain.id), same(chain));
    }
  });

  test('configuration applies, persists and migrates the selected chain', () {
    var config = Configuration.fromJson({});
    expect(config.emudhraChain, EmudhraChains.off);

    var selected = EmudhraChains.all[3].id;
    config.emudhraChain = selected;
    expect(config.emudhraChain, selected);
    expect(config.toJson()['emudhraChain'], selected);

    var restored = Configuration.fromJson(config.toJson());
    expect(restored.emudhraChain, selected);

    restored.emudhraChain = EmudhraChains.auto;
    expect(restored.emudhraChain, EmudhraChains.auto);

    var migrated = Configuration.fromJson({'enableEmudhra': true});
    expect(migrated.emudhraChain, EmudhraChains.auto);

    var invalid = Configuration.fromJson({'emudhraChain': 42});
    expect(invalid.emudhraChain, EmudhraChains.off);
  });

  test('leaves use the selected issuer and retain strict TLS extensions', () {
    var leafKeys = CryptoUtils.generateRSAKeyPair();
    var publicKey = leafKeys.publicKey as RSAPublicKey;

    for (var chain in EmudhraChains.all) {
      var leafPem = CertificateManager.generate(
        chain.issuerCert,
        publicKey,
        chain.privateKey,
        'example.com',
        issuerRawBytes: chain.issuerDnBytes,
      );
      var leaf = X509Utils.x509CertificateFromPem(leafPem);

      expect(_issuerDnBytes(leafPem), chain.issuerDnBytes, reason: chain.id);
      expect(leaf.signatureAlgorithm, '1.2.840.10045.4.3.3', reason: chain.id);
      var signatureAlgorithm = _tbs(leafPem).elements![2] as ASN1Sequence;
      expect(signatureAlgorithm.elements, hasLength(1), reason: chain.id);
      expect(
        (signatureAlgorithm.elements!.first as ASN1ObjectIdentifier).objectIdentifierAsString,
        '1.2.840.10045.4.3.3',
        reason: chain.id,
      );
      // cA=false is encoded as an empty BasicConstraints sequence; the parser exposes that as null.
      expect(leaf.extensions?.cA ?? false, isFalse, reason: chain.id);
      expect(leaf.extKeyUsage, contains(ExtendedKeyUsage.SERVER_AUTH), reason: chain.id);
      expect(leaf.subjectAlternativNames, contains('example.com'), reason: chain.id);
      expect(_authorityKeyIdentifier(leafPem), _subjectKeyIdentifier(chain.issuerCertPem), reason: chain.id);

      var handshakePem = CertificateManager.certificateChainForHandshake(leafPem, chain.issuerCertPem, chain.chainPem);
      var pems = _certificatePems(handshakePem);
      expect(
        pems,
        [leafPem.trim(), chain.issuerCertPem, ...chain.chainCertPems].map((pem) => pem.trim()).toList(),
        reason: chain.id,
      );
    }
  });

  testWidgets('main menu lists off, auto and every fixed chain directly', (tester) async {
    var current = EmudhraChains.all.first;
    var configuration = Configuration.fromJson({'emudhraChain': current.id});
    await pumpLegacyChainSetting(tester, configuration);

    expect(find.byType(PopupMenuButton<String>), findsOneWidget);
    expect(find.text(current.label), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();

    expect(find.byType(PopupMenuItem<String>), findsNWidgets(EmudhraChains.all.length + 2));
    expect(find.byKey(const ValueKey('legacy-ca-chain-off')), findsOneWidget);
    expect(find.byKey(const ValueKey('legacy-ca-chain-auto')), findsOneWidget);
    for (var chain in EmudhraChains.all) {
      expect(find.byKey(ValueKey('legacy-ca-chain-${chain.id}')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('legacy-ca-chain-manual')), findsNothing);
    expect(find.byType(SimpleDialog), findsNothing);

    var selected = EmudhraChains.all[3];
    await tester.tap(find.byKey(ValueKey('legacy-ca-chain-${selected.id}')));
    await tester.pumpAndSettle();

    expect(configuration.emudhraChain, selected.id);
    expect(find.text(selected.label), findsOneWidget);
  });

  testWidgets('desktop submenu also lists every signing chain directly', (tester) async {
    var configuration = Configuration.fromJson({});
    await pumpLegacyChainSetting(tester, configuration, desktop: true);

    await tester.tap(find.byType(SubmenuButton));
    await tester.pumpAndSettle();

    expect(find.byType(MenuItemButton), findsNWidgets(EmudhraChains.all.length + 2));
    expect(find.byKey(const ValueKey('legacy-ca-chain-off')), findsOneWidget);
    expect(find.byKey(const ValueKey('legacy-ca-chain-auto')), findsOneWidget);
    for (var chain in EmudhraChains.all) {
      expect(find.byKey(ValueKey('legacy-ca-chain-${chain.id}')), findsOneWidget);
    }

    var selected = EmudhraChains.all[4];
    await tester.tap(find.byKey(ValueKey('legacy-ca-chain-${selected.id}')));
    await tester.pumpAndSettle();

    expect(configuration.emudhraChain, selected.id);
    expect(find.text(selected.label), findsOneWidget);
  });

  testWidgets('menu applies off and auto immediately and follows external CA resets', (tester) async {
    var configuration = Configuration.fromJson({});
    await pumpLegacyChainSetting(tester, configuration);

    Future<void> select(String key) async {
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    expect(configuration.emudhraChain, EmudhraChains.off);
    expect(find.text('Off'), findsOneWidget);

    await select('legacy-ca-chain-auto');
    expect(find.byType(AlertDialog), findsNothing);
    expect(configuration.emudhraChain, EmudhraChains.auto);
    expect(find.text('Auto'), findsOneWidget);

    await select('legacy-ca-chain-off');
    expect(configuration.emudhraChain, EmudhraChains.off);
    expect(find.text('Off'), findsOneWidget);

    configuration.emudhraChain = EmudhraChains.all.first.id;
    await tester.pumpAndSettle();
    expect(find.text(EmudhraChains.all.first.label), findsOneWidget);

    // CA 页执行生成、重置或导入后，无需重建设置页也能同步关闭状态。
    configuration.emudhraChain = EmudhraChains.off;
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
  });
}
