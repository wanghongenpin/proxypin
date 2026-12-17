import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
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
import 'package:proxypin/network/util/cert/cert_data.dart';
import 'package:proxypin/network/util/cert/emudhra.dart';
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

List<String> _certificateSubjects(String pem) => RegExp(r'-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----')
    .allMatches(pem)
    .map((match) => _subjectOf(match.group(0)!))
    .toList();

/// 以 [template] 为模板签发一张 CA 证书
String _issue(X509CertificateData template, RSAPublicKey publicKey, RSAPrivateKey signerKey, String subject,
    String issuer) {
  return X509Utils.generateSelfSignedCertificate(
    template,
    publicKey,
    signerKey,
    30,
    signatureAlgorithm: X509Utils.signatureAlgorithmFor(signerKey),
    subject: {'CN': subject},
    issuer: {'CN': issuer},
    basicConstraints: BasicConstraints(isCA: true),
  );
}


/// OpenSSL 生成的 RSA 单证书 p12(密码 1234)。
/// 私钥里的 d 按 lcm(p-1,q-1) 计算, PointyCastle 重算出的公钥指数与原指数不同
const opensslRsaP12Base64 = '''MIIJ1wIBAzCCCYUGCSqGSIb3DQEHAaCCCXYEgglyMIIJbjCCA9oGCSqGSIb3DQEHBqCCA8swggPHAgEAMIIDwAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBAnwbdKtak/tFYJhCCRmfsYAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQja+hNH1TYW3sFEEKEnQ2J4CCA1ASheMFM2oUvuJppGtdTbFV37LA6XYcFZhUyIuMqIAfJm8mwMk5TcnKVG2ZOG9OVQ7Q8AIWCcEpcOkh3+AKF6UDKqWiyDWEOO9YVWW+r73GcXleqKWH07Adk/eJAYm+cTHGVpdTf9o2gR/c7rZvr/s3tVp+whs50DrySCoAmp+urm2QbZNvRBGXtEmf+bNjr5HwIT/G5ZmXuzqqbGw0jEejSfItlhEsJs25EBnoVV4DgmLpivxi/4nLoA2sAU6b3dYh5a2b3BT2S2NECFnG1iFs54e5nB1fen5rbxNih0pehvCBkeqBkvKagwhtxaCoJdXOomTqYAey+ZTGziHnAp8zjw5WjDfUSRVuqFrEtHSSCK337v43ywDH1S/NjXz4bzYNw4IuJjNVJr42L0W/5tHEa8RbKrOmlWq2cfUQIZ6PgZu0kfdBlNXhG/BQbMEAG6Ib4L/RemMpUhKEEpg0BsGTuKNNT5Fk1PgQ8Qblp9yNbxxeujeSS4i7Z4O3EvavoGlVHgONBmuuYBzhTfuFOPLyy7XZMNcmCzUTCemoJUUIhTB9uWxomQ6Kc0T0Qhm/gsxv+oIANHMg49tjgsR1HyV7PEu7YHIZDVZmsQ/RQ21MzJQLF1lnZjlZmjRaeX4X0iGBenQzr7nW2b5ylW4JuzXAkeOC1lf30KNFmQajo/Fzj1CyKtlW4Pp0+nlsVF4CwB7UcH4SjKXJ9J8b132xub1oDZERL4Bf4ZnzLHtNFkCUUpCQj469a69KjgnFr1G9Ax3kU5Hd2pIwclGb0oB4oNnzd8uEAksdN6TRT/zcunUN7HI1ALi6oWWoDVErAGkxVYWXXUmH6TMEWQznXERidWC483EfrzjzKZzKsv1CUACYHDkaC8dKlOqrI8aXeFuDl4n26PJIz0D1WxvkKzEzYpc0RgwsWHfTpgNQ8XxtfMY15IGDKZwMa2z6AT9UBVfVYe3NFOAwgULDnEq1Kis5fb0V1IW+jMNFR3ZKY0pohdNtDe/DgRWV7MWfhj1bER7RQznI/seqcHxReXRAxI7MHUbN3X1AGR20nYnM+Pkr9e1TWgCxeYeCnYmo6uniew+/yth0cDHDAJJSustNgA4PwLDIre9ZrVxW4Gn5aNr8+EaoTTCCBYwGCSqGSIb3DQEHAaCCBX0EggV5MIIFdTCCBXEGCyqGSIb3DQEMCgECoIIFOTCCBTUwXwYJKoZIhvcNAQUNMFIwMQYJKoZIhvcNAQUMMCQEEGOyY64aDUxjKkpDwe1VHz0CAggAMAwGCCqGSIb3DQIJBQAwHQYJYIZIAWUDBAEqBBBG2pPrCUIu5ALXEhSEH682BIIE0J4e8xlcLct6R/yTgey54PMhx6CwFXHHJrtGfNLYNuVoMof9a0NBHF5fD8WyNjp0BfklWF9NHel5PWrnSOqL5vQ97izhZ/giF4J2QnvwaBsdlXcHKeyf9Rp8uomMXz9xLAUTm4arUb/7T9nQjIrKlG7ovp4l18y4a2x45om9GMM8DOxgFubbM97VU+Kz0aZaApNAjqEs+4PhSsvIWVDCMvXI10bUipHhWfjn9i/0ahwFdkp5jvz/saL53/kOwNNNFXqDTvni5v0kFXzoe4VyPrPZuRss3yE5upgrK728CtFsqjBvuobLUg6lVPJWBv/yY42TyI9CMCwvAENAha5fTH1kc0/hO+daJ1lHkKRK0kWCrlnKwY5eUeKppNWr6qNkWJVS4uiOI6ZFHLIMp5SAwBdMeEejaYr3jyImp2EQfBQ1d51036DYF1VMXfqF1Sssikc48tLRsXGQYP3mL44OdtgM36LafKLfjUUudzne05Zn2hABY8KRMFB8csN1hY/MMv1Py/dWMCRzNJ37t38t+Fhr9u6iKrBkynBWATk0QRp8a7DxA9WLFVkd8qDfpgQRk4CbjXSw86Lig+jlJhsXMQwxcn3Ii44kCIvW1gdDpFqdE3WaEQ5qW0n0Jel3jj2dROj+uI+rugKTBD8y9kfLWRAPk73vxAPDbBe+hgf6EqKLZCphpH0Xdx8YuOchMd1ndhedzh08HGo7styhr5mKY7CFdSGKZoboByKiwTmEGWfAjGI+y3QIbIYkbIXwR5z4mIRsdUWU7/11dYMLOyVGXbQo7AeohKZTMX+7JNDCfl5kvMZCVk/r7Lk+edb8A7Nwzniv2/joS034mp3pCy24WfP+bXroqKrbXd3OtUPJOi4e6P6bLdXT1u9BUkeBG0w8P5uoEaOir022USqn7+Gd17NrOUUjPd/LnTKIRmJTEG80JeVkBRjJ8Xu44nu0a80Uocsr0Zm0FB49yn4joUUbDRcGo0sFoWhwinv2SDuipDSlXqBjnMNA7/LOB6xSbd4mOXH+40gBkI9pvwgcOG9UvNK+TU0p1xjKPEK91T46Wwn9hsgjEPZBmbxCXzvu/w/E1C+jqbO9w9xL/49N+lhCLK7mODg8B61Z6umBEvkK6M1nNjfJf8D2nZCp097bDvN2utvw1kGWQiD08qAOPGYgrICeGxqJfYM+hMZRhQKGG4CBuWKmo4X7+6V9zFFKVH/OSCADWvhEwkj7vfWXwsJcd/eS1t4VuQDU66J9/v75w2rKNaRJ0u71bzLJKv5kovF3K6qmhH5gunqEFNG/r2ee7UTtgGMq8+acPdo7+FW+qUE86VHB5xvp49SNCZGJ1U9575vYxZX8/n4BvzfJyE/++huQxR61w4GXkyPKcLPhS+YBsSpacElTVqr9eZoNMCLFdDMuCQnzvbCC/ciWX2VB+Gdj3rbRJn1UId6t0EfB9TbfP1KKq0Anqp92lD+22xLLF/+nrbArigpRUmVazOWoDrTCjbpnNqAG9zfzxR9zj1v+vTFl1Yq++5CuacgNnpRiRLziL0s82nwJrdgdCIppvz2pD3Svh0qtlhEkiCynDP+N5f/HwIVDCi+fVLwGOusNPcubRuF0mLFr8y1b3kdrG6cN4BOnifjZbcgTyE/g6IrIMSUwIwYJKoZIhvcNAQkVMRYEFPZxF4WdnoQY3C301SlmwdWitBxyMEkwMTANBglghkgBZQMEAgEFAAQg71djgF4SvWlRNmJ7qjhU5e5jSsuX8iJi7aAX+7VOZ88EEAxoVtU55wzAHeJ1pI6QXHwCAggA''';

/// 压缩点(0x02/0x03)编码的 P-256 CA 证书, 与 compressedP256KeyPem 配对。
/// SPKI 点编码由未压缩改写为压缩, 签名未重算, 仅用于公钥匹配
const compressedP256CertPem = '''-----BEGIN CERTIFICATE-----
MIIBMDCB16ADAgECAhR0x1gzyck2+H9C7X+C/k7gHQnClDAKBggqhkjOPQQDAjAe
MRwwGgYDVQQDDBNDb21wcmVzc2VkIFAtMjU2IENBMB4XDTI2MTEzMDE1NDk1MFoX
DTM2MTEyODE1NDk1MFowHjEcMBoGA1UEAwwTQ29tcHJlc3NlZCBQLTI1NiBDQTA5
MBMGByqGSM49AgEGCCqGSM49AwEHAyIAA6isUgnlZUdhdJKkuAIe0c3g6J9MJZWy
pFFGd64MsLw4oxMwETAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUC
IQDfK2zSQxsImwn7RwvL4Yv6M6Uoor3hqcHexo65Yzw+VwIgNOawvdSH2hin7lTU
FgvDDqc9BXcBfGSTI6NyMG0UmM0=
-----END CERTIFICATE-----''';

const compressedP256KeyPem = '''-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgbXy7WEs0gMDYRLZQ
Sx0FuV2CuO34h1XRDelSCh66beuhRANCAASorFIJ5WVHYXSSpLgCHtHN4OifTCWV
sqRRRneuDLC8OF6HkaoA4h8k0p2SD6pjYMBEES/F5qSmonTQk+4LPP1l
-----END PRIVATE KEY-----''';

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

Uint8List _issuerDnBytesOf(String pem) {
  var tbs = _tbs(pem);
  var hasVersion = tbs.elements!.first is! ASN1Integer;
  return (tbs.elements![hasVersion ? 3 : 2] as ASN1Sequence).encodedBytes!;
}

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
    // digitalSignature | keyEncipherment = 0xA0，末尾有 5 个未使用位
    expect(_extensionValue(pem, '2.5.29.15'), [0x03, 0x02, 0x05, 0xA0]);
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
    // 无关证书不在签发路径上, 排在路径之后保留
    expect(selection.chain.map(_subjectOf).toList(), ['Other Root']);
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

  test('openssl RSA p12 still imports (public exponent is not compared)', () {
    var pems = Pkcs12.parsePkcs12(base64.decode(opensslRsaP12Base64), password: '1234');
    var selection = CertificateManager.selectCaFromPems(pems);
    expect(_subjectOf(selection.ca), 'Test RSA CA');
    expect(selection.chain, isEmpty);
  });

  test('compressed EC certificate matches the uncompressed private key', () {
    var key = CryptoUtils.privateKeyFromPem(compressedP256KeyPem);
    expect((key as ECPrivateKey).parameters?.domainName, 'prime256v1');
    expect(X509Utils.subjectPublicKeyIdentity(compressedP256CertPem), CryptoUtils.publicKeyIdentity(key));
  });

  test('only certificates are persisted into the chain', () {
    var otherKeyPem =
        CryptoUtils.encodeRSAPrivateKeyToPem(CryptoUtils.generateRSAKeyPair().privateKey as RSAPrivateKey);
    var otherCertPem = _rsaCertificate(ecCaCertPem, 'Other Root');

    // 第一个私钥与任何证书都不配对, 第二个私钥才是 p12 的私钥
    var selection = CertificateManager.selectCaFromPems([otherKeyPem, otherCertPem, ecCaKeyPem, ecCaCertPem]);
    expect(selection.key, ecCaKeyPem);
    expect(_subjectOf(selection.ca), 'Test EC CA');
    expect(selection.chain.every((pem) => pem.contains('CERTIFICATE')), isTrue);
    expect(selection.chain.any((pem) => pem.contains('PRIVATE KEY')), isFalse);
  });

  test('chain is ordered from the CA up to the root', () {
    var template = X509Utils.x509CertificateFromPem(ecCaCertPem);

    var rootKeys = CryptoUtils.generateRSAKeyPair();
    var rootPri = rootKeys.privateKey as RSAPrivateKey;
    var rootPem = _issue(template, rootKeys.publicKey as RSAPublicKey, rootPri, 'Root CA', 'Root CA');

    var intermediateKeys = CryptoUtils.generateRSAKeyPair();
    var intermediatePem =
        _issue(template, intermediateKeys.publicKey as RSAPublicKey, rootPri, 'Intermediate CA', 'Root CA');

    var caKeys = CryptoUtils.generateRSAKeyPair();
    var caPri = caKeys.privateKey as RSAPrivateKey;
    var caPem = _issue(template, caKeys.publicKey as RSAPublicKey, caPri, 'Leaf CA', 'Intermediate CA');
    var caKeyPem = CryptoUtils.encodeRSAPrivateKeyToPem(caPri);

    // p12 里的顺序是根在前、CA 在后
    var selection = CertificateManager.selectCaFromPems([caKeyPem, rootPem, caPem, intermediatePem]);
    expect(_subjectOf(selection.ca), 'Leaf CA');
    expect(selection.chain.map(_subjectOf).toList(), ['Intermediate CA', 'Root CA']);

    var leafPem = CertificateManager.generate(X509Utils.x509CertificateFromPem(selection.ca),
        rootKeys.publicKey as RSAPublicKey, caPri, 'example.com');
    var handshakePem =
        CertificateManager.certificateChainForHandshake(leafPem, selection.ca, selection.chain.join('\n'));
    var subjects = _certificateSubjects(handshakePem);
    expect(subjects.first, contains('example.com'));
    expect(subjects.sublist(1), ['Leaf CA', 'Intermediate CA', 'Root CA']);
  });

  test('cross-signed CA variants are followed to a complete path', () {
    var template = X509Utils.x509CertificateFromPem(ecCaCertPem);
    var caKeys = CryptoUtils.generateRSAKeyPair();
    var rootAKeys = CryptoUtils.generateRSAKeyPair();
    var rootBKeys = CryptoUtils.generateRSAKeyPair();

    var rootBPem = _issue(template, rootBKeys.publicKey as RSAPublicKey, rootBKeys.privateKey as RSAPrivateKey, 'Root B', 'Root B');
    var variantA = _issue(template, caKeys.publicKey as RSAPublicKey, rootAKeys.privateKey as RSAPrivateKey, 'Leaf CA', 'Root A');
    var variantB = _issue(template, caKeys.publicKey as RSAPublicKey, rootBKeys.privateKey as RSAPrivateKey, 'Leaf CA', 'Root B');
    var caKeyPem = CryptoUtils.encodeRSAPrivateKeyToPem(caKeys.privateKey as RSAPrivateKey);

    // 选中的是 Root A 签发的变体, Root A 不在包里; 换 Root B 签发的同名变体继续向上
    var selection = CertificateManager.selectCaFromPems([caKeyPem, variantA, variantB, rootBPem]);
    expect(_subjectOf(selection.ca), 'Leaf CA');
    expect(selection.chain.map(_subjectOf).toList(), ['Leaf CA', 'Root B']);
  });

  test('iOS trust check stays on the normal CA while TLS contexts are isolated by chain', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    var dir = await Directory.systemTemp.createTemp('proxypin_cert_test');
    addTearDown(() => dir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (call) async => dir.path);

    // 模拟导入过带链的 CA: 链已在 ca_chain.pem 里
    await File('${dir.path}/ca_chain.pem').writeAsString(compressedP256CertPem);
    addTearDown(CertificateManager.cleanCache);

    var firstChain = EmudhraChains.all.first.id;
    var secondChain = EmudhraChains.all[1].id;
    var normalContext = await CertificateManager.getCertificateContext('example.com');
    var firstContext = await CertificateManager.getCertificateContext('example.com', chainId: firstChain);
    var secondContext = await CertificateManager.getCertificateContext('example.com', chainId: secondChain);
    expect(identical(normalContext, firstContext), isFalse);
    expect(identical(firstContext, secondContext), isFalse);
    expect(CertificateManager.get('example.com'), same(normalContext));
    expect(CertificateManager.get('example.com', chainId: firstChain), same(firstContext));
    expect(CertificateManager.get('example.com', chainId: secondChain), same(secondContext));

    var leafPem = await CertificateManager.generateLeafCertificatePem('example.com');
    expect('BEGIN CERTIFICATE'.allMatches(leafPem).length, 1);
    expect(leafPem.contains('BEGIN RSA') || leafPem.contains('PRIVATE KEY'), isFalse);

    var normalCaPem = CertificateManager.caCert!.plain!;
    expect(_issuerDnBytesOf(leafPem), X509Utils.subjectDnBytesFromPem(normalCaPem));
    expect(_issuerDnBytesOf(leafPem), isNot(EmudhraChains.all.first.issuerDnBytes));

    // 一个链拉取并应用远程证书后，其他已缓存的链也必须能应用同一份远程证书。
    var peer = _TestPeerCertificate(ecCaCertPem);
    expect(await CertificateManager.generateByRemoteCert('example.com', peer, chainId: firstChain), isTrue);
    var firstRemoteContext = CertificateManager.get('example.com', chainId: firstChain);
    expect(firstRemoteContext, isNot(same(firstContext)));
    expect(await CertificateManager.generateByRemoteCert('example.com', peer, chainId: firstChain), isFalse);

    expect(await CertificateManager.generateByRemoteCert('example.com', peer, chainId: secondChain), isTrue);
    expect(CertificateManager.get('example.com', chainId: secondChain), isNot(same(secondContext)));
    expect(await CertificateManager.generateByRemoteCert('example.com', peer, chainId: secondChain), isFalse);
  });
}

class _TestPeerCertificate implements X509Certificate {
  @override
  final String pem;

  _TestPeerCertificate(this.pem);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
