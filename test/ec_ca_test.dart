import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:proxypin/network/util/cert/x509.dart';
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
    );

    expect(pem, contains('BEGIN CERTIFICATE'));
    var leaf = X509Utils.x509CertificateFromPem(pem);
    expect(leaf.subject.values.contains('example.com'), isTrue);
  });
}
