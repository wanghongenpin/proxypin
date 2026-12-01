import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/asn1/asn1_parser.dart';
import 'package:pointycastle/asn1/primitives/asn1_bit_string.dart';
import 'package:pointycastle/asn1/primitives/asn1_integer.dart';
import 'package:pointycastle/asn1/primitives/asn1_object_identifier.dart';
import 'package:pointycastle/asn1/primitives/asn1_octet_string.dart';
import 'package:pointycastle/asn1/primitives/asn1_sequence.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:proxypin/network/util/cert/basic_constraints.dart';
import 'package:proxypin/network/util/cert/extension.dart';
import 'package:proxypin/network/util/cert/key_usage.dart';
import 'package:proxypin/network/util/cert/pkcs12.dart';
import 'package:proxypin/network/util/cert/x509.dart';
import 'package:proxypin/network/util/crts.dart';
import 'package:proxypin/network/util/crypto.dart';

/// 测试用 P-384 CA(非生产密钥)
const ecCaKeyPem = '''-----BEGIN PRIVATE KEY-----
MIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDB+XL33mvPbjG1IGu9y
aZsOugd7Ej/8SaehIgHEClHcY9ChK0dk/Lust8PFB5g+gnuhZANiAAQTLLjGodVB
FZ47siuARaEXutqKjbnFs/wZG/P2aJyyIAIAei7By0c2+b0UKYaHHscc7q6Sc4Jo
3JMJ+v9rrkVWYYdxQfhZwi8YV1LEwPVI9AYyts0cWykHPnBEUZPkcpg=
-----END PRIVATE KEY-----''';

const ecCaCertPem = '''-----BEGIN CERTIFICATE-----
MIIBqzCCATGgAwIBAgIUVqDtp2ODRwCoVdtr2cg+592hoQkwCgYIKoZIzj0EAwMw
FTETMBEGA1UEAwwKVGVzdCBFQyBDQTAeFw0yNjExMjcxNDE1NTdaFw0zNjExMjUx
NDE1NTdaMBUxEzARBgNVBAMMClRlc3QgRUMgQ0EwdjAQBgcqhkjOPQIBBgUrgQQA
IgNiAAQTLLjGodVBFZ47siuARaEXutqKjbnFs/wZG/P2aJyyIAIAei7By0c2+b0U
KYaHHscc7q6Sc4Jo3JMJ+v9rrkVWYYdxQfhZwi8YV1LEwPVI9AYyts0cWykHPnBE
UZPkcpijQjBAMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMB0GA1Ud
DgQWBBR5O+G0NL1cCmsJGdYNPm43PL37sDAKBggqhkjOPQQDAwNoADBlAjBIIEJe
EJR+D1kcEMp/LtiSO78MGgmkLjcBCfovaoAuQEUIxjsn/N+vC2zMXHQf4nQCMQCM
mPzPaZG/w8Koldg78VzH7rk+uzXd94sTQfpqOi9fFFJOBeqek4Sl9LEKDmoxzyY=
-----END CERTIFICATE-----''';


/// SEC1 (RFC 5915) 私钥, 曲线参数是 [0] EXPLICIT 包裹的 OID
const sec1P256KeyPem = '''-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIKp5dzTwSXxWVupKcS2yayRuCB8uAoHbCPYbauL/o4hmoAoGCCqGSM49
AwEHoUQDQgAEwTR2dochndQL2rdHqTNpz/7MOLa0/1wZeTgCv+B1pxHZ6RcZd9uC
wTn5Evswtfygg8Ws7LVlDzyJmzRim0BU1g==
-----END EC PRIVATE KEY-----''';

const sec1P384KeyPem = '''-----BEGIN EC PRIVATE KEY-----
MIGkAgEBBDCWHg/rTQkT95limC1nieb+FiJY0pvQnOzg1Xwj1rWMuTGk069gxIWX
gr0/49G+FhigBwYFK4EEACKhZANiAAR0svNpT/aedYhgwX61JedFZ2lVqvE0jxm6
Hm63PPeUUdrAez7uI4iw5Xp8lekEyx0hcvYfWW+2+ZiLD/OmHegmD5I/dVVkG0Vs
18XJ5DnfFCY1xMmTPVtVOUrPJS2TWp8=
-----END EC PRIVATE KEY-----''';

const sec1P521KeyPem = '''-----BEGIN EC PRIVATE KEY-----
MIHcAgEBBEIBiAjOnNQS0UT2X3SFjReJU9F2VPJoOFKtTsBnMUQbsIkgVC7bZc72
hTUWIYIBu6YQgq8eocb0qsjOZNFSVx0MX+OgBwYFK4EEACOhgYkDgYYABAFMKobD
mr5viG8+GWgn0A7nyFBWt+LDQq7pG69auzW8aMls8f7cxDXUdPHQxKl+Ri5k1vQE
7z+gWMnFw7vG3iRZQAAykmRLCCcaSy6N0J0yvE/sBBqaGLg6QouTW8MopEn6ggYR
N6/sqaL/+vUl8bZtsxQ1bnsQBRGjQupVi+GGjoQcNg==
-----END EC PRIVATE KEY-----''';

/// 用 RSA 公钥验证证书签名
bool _verifyRsaSignature(String pem, RSAPublicKey publicKey) {
  var top = ASN1Parser(CryptoUtils.getBytesFromPEMString(pem)).nextObject() as ASN1Sequence;
  var tbs = top.elements!.first as ASN1Sequence;
  var signature = (top.elements!.last as ASN1BitString).stringValues!;
  var verifier = Signer('SHA-256/RSA')..init(false, PublicKeyParameter<RSAPublicKey>(publicKey));
  return verifier.verifySignature(tbs.encodedBytes!, RSASignature(Uint8List.fromList(signature)));
}

/// 以 [templatePem] 为模板生成一张 RSA 自签证书(用于构造"证书顺序不固定"的场景)
String _rsaCertificate(String templatePem, String commonName) {
  var template = X509Utils.x509CertificateFromPem(templatePem);
  var keys = CryptoUtils.generateRSAKeyPair();
  var priKey = keys.privateKey as RSAPrivateKey;
  return X509Utils.generateSelfSignedCertificate(
    template,
    keys.publicKey as RSAPublicKey,
    priKey,
    30,
    signatureAlgorithm: X509Utils.signatureAlgorithmFor(priKey),
    subject: {'CN': commonName},
    issuer: {'CN': commonName},
    basicConstraints: BasicConstraints(isCA: true),
  );
}

String _subjectOf(String pem) => X509Utils.x509CertificateFromPem(pem).subject.values.join(',');

/// 收集 tbsCertificate 中 extensions([3] EXPLICIT) 内所有扩展 OID
Set<String> _extensionOids(ASN1Sequence tbs) {
  for (var e in tbs.elements!) {
    if (e.tag == 0xA3) {
      var inner = ASN1Parser(e.valueBytes!).nextObject() as ASN1Sequence;
      return inner.elements!
          .map((x) => ((x as ASN1Sequence).elements!.first as ASN1ObjectIdentifier).objectIdentifierAsString!)
          .toSet();
    }
  }
  return {};
}

ASN1Sequence _tbs(String pem) =>
    (ASN1Parser(CryptoUtils.getBytesFromPEMString(pem)).nextObject() as ASN1Sequence).elements!.first as ASN1Sequence;

/// tbsCertificate 中扩展 [oid] 的 extnValue 字节, 没有该扩展返回 null
Uint8List? _extensionValue(String pem, String oid) {
  for (var e in _tbs(pem).elements!) {
    if (e.tag == 0xA3) {
      var extensions = ASN1Parser(e.valueBytes!).nextObject() as ASN1Sequence;
      for (var x in extensions.elements!) {
        var seq = x as ASN1Sequence;
        if ((seq.elements!.first as ASN1ObjectIdentifier).objectIdentifierAsString == oid) {
          return (seq.elements!.last as ASN1OctetString).octets;
        }
      }
    }
  }
  return null;
}

/// 证书 SKI 扩展(2.5.29.14)里的 keyIdentifier, 没有该扩展返回 null
Uint8List? _subjectKeyIdentifierOf(String pem) {
  var value = _extensionValue(pem, '2.5.29.14');
  if (value == null) {
    return null;
  }
  return (ASN1Parser(value).nextObject() as ASN1OctetString).octets;
}

/// 证书 AKI 扩展(2.5.29.35)里的 keyIdentifier([0] 的内容), 没有该扩展返回 null
Uint8List? _authorityKeyIdentifierOf(String pem) {
  var value = _extensionValue(pem, '2.5.29.35');
  if (value == null) {
    return null;
  }
  return (ASN1Parser(value).nextObject() as ASN1Sequence).elements!.first.valueBytes;
}

/// RSA 公钥的 DER(RSAPublicKey), 即证书 subjectPublicKey BIT STRING 的内容
Uint8List _rsaPublicKeyDer(RSAPublicKey publicKey) => (ASN1Sequence()
      ..add(ASN1Integer(publicKey.modulus))
      ..add(ASN1Integer(publicKey.exponent)))
    .encode();

void main() {
  test('privateKeyFromPem parses PKCS#8 EC key', () {
    var key = CryptoUtils.privateKeyFromPem(ecCaKeyPem);
    expect(key, isA<ECPrivateKey>());
    expect((key as ECPrivateKey).parameters?.domainName, 'secp384r1');
  });

  test('generateSelfSignedCertificate signs leaf with EC CA key', () {
    var caRoot = X509Utils.x509CertificateFromPem(ecCaCertPem);
    var leafKeys = CryptoUtils.generateRSAKeyPair();
    var pem = X509Utils.generateSelfSignedCertificate(
      caRoot,
      leafKeys.publicKey as RSAPublicKey,
      CryptoUtils.privateKeyFromPem(ecCaKeyPem),
      30,
      signatureAlgorithm: '1.2.840.10045.4.3.3', // ecdsa-with-SHA384
      sans: ['example.com'],
      subject: {'CN': 'example.com'},
      basicConstraints: BasicConstraints(isCA: false),
      keyUsage: ExtensionKeyUsage(ExtensionKeyUsage.digitalSignature | ExtensionKeyUsage.keyEncipherment),
      extKeyUsage: [ExtendedKeyUsage.SERVER_AUTH],
    );

    expect(pem, contains('BEGIN CERTIFICATE'));
    var leaf = X509Utils.x509CertificateFromPem(pem);
    expect(leaf.subject.values.contains('example.com'), isTrue);

    // signing algorithm must be ECDSA without the RSA NULL parameters (RFC 5758)
    var outer = ASN1Parser(CryptoUtils.getBytesFromPEMString(pem)).nextObject() as ASN1Sequence;
    var tbs = outer.elements!.first as ASN1Sequence;
    var signatureAlgorithm = tbs.elements![2] as ASN1Sequence;
    expect(signatureAlgorithm.elements!.length, 1);
    expect((signatureAlgorithm.elements!.first as ASN1ObjectIdentifier).objectIdentifierAsString,
        '1.2.840.10045.4.3.3');

    // leaf must carry the extensions strict clients require
    var oids = _extensionOids(tbs);
    expect(oids, containsAll(['2.5.29.19', '2.5.29.15', '2.5.29.17', '2.5.29.37', '2.5.29.14', '2.5.29.35']));
    // AKI must be the issuing certificate's SKI
    expect(_authorityKeyIdentifierOf(pem), _subjectKeyIdentifierOf(ecCaCertPem));
  });

  test('SEC1 private keys keep their own curve', () {
    var keys = {
      sec1P256KeyPem: 'prime256v1', // pointycastle 对 P-256 使用的名字
      sec1P384KeyPem: 'secp384r1',
      sec1P521KeyPem: 'secp521r1',
    };
    for (var entry in keys.entries) {
      var key = CryptoUtils.privateKeyFromPem(entry.key);
      expect(key, isA<ECPrivateKey>());
      expect((key as ECPrivateKey).parameters?.domainName, entry.value);
    }
  });

  test('unsupported EC curve is rejected instead of defaulting to P-384', () {
    // 把 namedCurve OID 1.2.840.10045.3.1.7 的最后一字节改成未分配值
    var der = CryptoUtils.getBytesFromPEMString(sec1P256KeyPem);
    var marker = [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07];
    var index = _indexOfBytes(der, marker);
    expect(index, greaterThan(0));

    var patched = Uint8List.fromList(der);
    patched[index + marker.length - 1] = 0x63;
    var pem = '-----BEGIN EC PRIVATE KEY-----\n${base64.encode(patched)}\n-----END EC PRIVATE KEY-----';
    expect(() => CryptoUtils.privateKeyFromPem(pem), throwsArgumentError);
  });

  test('regenerating an RSA root from an EC CA certificate declares an RSA algorithm', () {
    var ecCa = X509Utils.x509CertificateFromPem(ecCaCertPem);
    expect(ecCa.signatureAlgorithm, '1.2.840.10045.4.3.3'); // 旧 CA 证书是 ECDSA

    var keys = CryptoUtils.generateRSAKeyPair();
    var priKey = keys.privateKey as RSAPrivateKey;
    var pem = X509Utils.generateSelfSignedCertificate(
      ecCa,
      keys.publicKey as RSAPublicKey,
      priKey,
      30,
      signatureAlgorithm: X509Utils.signatureAlgorithmFor(priKey),
      subject: {'CN': 'ProxyPin CA'},
      issuer: {'CN': 'ProxyPin CA'},
      basicConstraints: BasicConstraints(isCA: true),
    );

    var root = X509Utils.x509CertificateFromPem(pem);
    expect(root.signatureAlgorithm, '1.2.840.113549.1.1.11'); // sha256WithRSAEncryption
    expect(_verifyRsaSignature(pem, keys.publicKey as RSAPublicKey), isTrue);
    // a self-signed root identifies its own key: AKI == SKI, not the template CA's key id
    expect(_authorityKeyIdentifierOf(pem), _subjectKeyIdentifierOf(pem));
    expect(_authorityKeyIdentifierOf(pem), isNot(_subjectKeyIdentifierOf(ecCaCertPem)));
  });

  test('a leaf signed by an RSA CA key declares an RSA algorithm even if the CA certificate is ECDSA-signed', () {
    // RSA-keyed CA whose certificate was issued by the fixture EC root (the mirror
    // image of an EC CA cross-signed by an RSA root)
    var ecCa = X509Utils.x509CertificateFromPem(ecCaCertPem);
    var caKeys = CryptoUtils.generateRSAKeyPair();
    var caPriKey = caKeys.privateKey as RSAPrivateKey;
    var ca = X509Utils.x509CertificateFromPem(X509Utils.generateSelfSignedCertificate(
      ecCa,
      caKeys.publicKey as RSAPublicKey,
      CryptoUtils.privateKeyFromPem(ecCaKeyPem),
      3650,
      signatureAlgorithm: '1.2.840.10045.4.3.3',
      issuer: Map.from(ecCa.subject),
      subject: {'CN': 'RSA CA issued by EC root'},
      basicConstraints: BasicConstraints(isCA: true),
    ));
    expect(ca.signatureAlgorithm, '1.2.840.10045.4.3.3');

    var leafKeys = CryptoUtils.generateRSAKeyPair();
    var pem = CertificateManager.generate(ca, leafKeys.publicKey as RSAPublicKey, caPriKey, 'example.com');

    expect(X509Utils.x509CertificateFromPem(pem).signatureAlgorithm, '1.2.840.113549.1.1.11');
    expect(_verifyRsaSignature(pem, caKeys.publicKey as RSAPublicKey), isTrue);
  });

  test('authority key identifier follows the issuing certificate SKI', () {
    var template = X509Utils.x509CertificateFromPem(ecCaCertPem);
    var caKeys = CryptoUtils.generateRSAKeyPair();
    var caPubKey = caKeys.publicKey as RSAPublicKey;
    var caPriKey = caKeys.privateKey as RSAPrivateKey;
    var algorithm = X509Utils.signatureAlgorithmFor(caPriKey);
    var leafKeys = CryptoUtils.generateRSAKeyPair();
    var publicKeySha1 = CryptoUtils.getHashPlain(_rsaPublicKeyDer(caPubKey), algorithmName: 'SHA-1');

    // 1) CA certificate carries an SKI: the leaf AKI is that value even when it is
    //    not the SHA-1 of the public key (some CAs derive it differently)
    var caDer = CryptoUtils.getBytesFromPEMString(X509Utils.generateSelfSignedCertificate(
      template,
      caPubKey,
      caPriKey,
      3650,
      signatureAlgorithm: algorithm,
      issuer: {'CN': 'Custom SKI CA'},
      subject: {'CN': 'Custom SKI CA'},
      basicConstraints: BasicConstraints(isCA: true),
    ));
    var customSki = Uint8List.fromList(List.generate(20, (i) => 0xA0 + i));
    // swap the SKI for an unrelated value (the CA signature no longer verifies, which
    // issuing a leaf does not depend on)
    var index = _indexOfBytes(caDer, [0x04, 0x14, ...publicKeySha1]);
    expect(index, greaterThan(0));
    caDer.setAll(index + 2, customSki);
    var customSkiCa = X509Utils.x509CertificateFromPem(
        '-----BEGIN CERTIFICATE-----\n${base64Encode(caDer)}\n-----END CERTIFICATE-----');
    expect(_subjectKeyIdentifierOf(customSkiCa.plain!), customSki);

    var leaf = CertificateManager.generate(customSkiCa, leafKeys.publicKey as RSAPublicKey, caPriKey, 'example.com');
    expect(_authorityKeyIdentifierOf(leaf), customSki);

    // 2) CA certificate without SKI: fall back to SHA-1 of its public key (RFC 5280 method 1)
    var noSkiCa = X509Utils.x509CertificateFromPem(X509Utils.generateSelfSignedCertificate(
      template,
      caPubKey,
      caPriKey,
      3650,
      signatureAlgorithm: algorithm,
      issuer: {'CN': 'No SKI CA'},
      subject: {'CN': 'No SKI CA'},
    ));
    expect(_subjectKeyIdentifierOf(noSkiCa.plain!), isNull);
    leaf = CertificateManager.generate(noSkiCa, leafKeys.publicKey as RSAPublicKey, caPriKey, 'example.com');
    expect(_authorityKeyIdentifierOf(leaf), publicKeySha1);
  });

  test('importing a p12 picks the certificate matching the key, not bag index 1', () {
    var otherCertPem = _rsaCertificate(ecCaCertPem, 'Other Root');
    // 证书 bag 顺序: 无关证书在前, 与私钥配对的 CA 在后
    var pkcs12 = Pkcs12.generatePkcs12(ecCaKeyPem, [otherCertPem, ecCaCertPem], password: 'pass');
    var pems = Pkcs12.parsePkcs12(pkcs12, password: 'pass');
    expect(pems.first, contains('PRIVATE KEY'));
    expect(pems.length, 3);

    var selection = CertificateManager.selectCaFromPems(pems);
    expect(_subjectOf(selection.ca), 'Test EC CA');
    expect(selection.chain.length, 1);
    expect(_subjectOf(selection.chain.first), 'Other Root');
  });

  test('p12 export keeps the imported chain (round trip)', () {
    var otherCertPem = _rsaCertificate(ecCaCertPem, 'Other Root');
    var certificates = CertificateManager.certificatesForExport(ecCaCertPem, otherCertPem);
    expect(certificates.length, 2);

    var pkcs12 = Pkcs12.generatePkcs12(ecCaKeyPem, certificates, password: 'pass');
    var pems = Pkcs12.parsePkcs12(pkcs12, password: 'pass');
    var subjects = pems.skip(1).map(_subjectOf).toList();
    expect(subjects.length, 2);
    expect(subjects, containsAll(['Test EC CA', 'Other Root']));
  });

  test('an unencrypted p12 keeps an EC private key (export without password)', () {
    // exporting without a password writes an unencrypted keyBag
    var pkcs12 = Pkcs12.generatePkcs12(ecCaKeyPem, [ecCaCertPem], password: null);
    var pems = Pkcs12.parsePkcs12(pkcs12, password: null);
    expect(pems.length, 2);
    expect(pems.first, contains('PRIVATE KEY'));
    expect(_subjectOf(CertificateManager.selectCaFromPems(pems).ca), 'Test EC CA');
  });
}

int _indexOfBytes(List<int> haystack, List<int> needle) {
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) {
      return i;
    }
  }
  return -1;
}
