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

import 'dart:async';
import 'dart:core';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart';
import 'package:proxypin/network/util/cert/pkcs12.dart';
import 'package:proxypin/network/util/cert/x509.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/random.dart';
import 'package:proxypin/utils/lang.dart';

import 'cache.dart';
import 'cert/basic_constraints.dart';
import 'cert/boringfail.dart';
import 'cert/cert_data.dart';
import 'cert/emudhra.dart';
import 'cert/extension.dart';
import 'cert/key_usage.dart';
import 'crypto.dart';
import 'file_read.dart';

Future<void> main() async {
  await CertificateManager.getCertificateContext('www.jianshu.com');
}

enum StartState { uninitialized, initializing, initialized }

class CertificateManager {
  /// 证书缓存
  static final ExpiringCache<String, SecurityContext> _certificateMap =
      ExpiringCache<String, SecurityContext>(const Duration(minutes: 30));

  /// 远程服务器真实证书缓存(ssl验证失败时拉取, 用于生成更贴近真实证书的叶子证书)
  static final ExpiringCache<String, X509CertificateData> _remoteCertMap =
      ExpiringCache<String, X509CertificateData>(const Duration(minutes: 15));

  /// 已把远程证书应用到哪些 host+签名链上下文；远程证书数据本身仍按 host 共享。
  static final Set<String> _remoteCertApplied = {};

  /// CVE-2026-114015 模式下失败的 host+端口；避免每次握手都重复超时拉取。
  static final Set<String> _boringfailFailed = {};

  /// 正在生成中的 CVE-2026-114015 证书上下文，按 host+端口合并并发请求。
  static final Map<String, Future<SecurityContext?>> _boringfailInFlight = {};

  /// 清理缓存时递增，防止旧的异步拉取结果写回新一代缓存。
  static int _boringfailGeneration = 0;

  /// CVE-2026-114015 畸形叶子证书使用的进程级私钥(独立于普通 CA)。
  static AsymmetricKeyPair? _boringfailKeyPair;

  @visibleForTesting
  static Future<String> Function(String host, int port)? debugBoringfailChainLoader;

  /// 服务端密钥
  static AsymmetricKeyPair _serverKeyPair = CryptoUtils.generateRSAKeyPair();

  /// ca证书
  static X509CertificateData? _caCert;

  /// ca私钥
  static late AsymmetricKey _caPriKey;

  /// 自定义 CA 的中间证书链 PEM(可能为空), 握手时与叶子证书一起下发
  static String _caChainPem = '';

  /// ca证书 subject DN 的原始 ASN.1 字节, 用作签发叶子证书的 issuer, 保证与 CA 二进制精确匹配
  static Uint8List? _caSubjectDnBytes;

  /// 是否初始化
  static StartState _state = StartState.uninitialized;
  static Completer<void> _initializationCompleter = Completer<void>();

  /// 获取已缓存的 TLS 上下文；[chainId] 为本次连接解析出的固定兼容链，null 表示普通 CA。
  /// [boringfail] 为 true 时返回 CVE-2026-114015 的畸形叶子上下文(按 host+端口隔离)。
  static SecurityContext? get(String host, {String? chainId, bool boringfail = false, int port = 443}) {
    return _certificateMap[_cacheKey(host, EmudhraChains.byId(chainId)?.id, boringfail: boringfail, port: port)];
  }

  static X509CertificateData? get caCert => _caCert;

  /// 不同签名链的叶子和私钥上下文必须分开缓存，不能跨连接复用。
  static String _cacheKey(String host, String? chainId, {bool boringfail = false, int port = 443}) =>
      boringfail ? 'boringfail:$port::${BoringfailCert.normalizeHost(host)}' : '${chainId ?? 'normal'}::$host';

  /// 清除缓存
  static void cleanCache() {
    _certificateMap.clear();
    _remoteCertMap.clear();
    _remoteCertApplied.clear();
    _boringfailGeneration++;
    _boringfailFailed.clear();
    _boringfailInFlight.clear();
  }

  /// 获取域名自签名证书；[chainId] 必须是本次连接在握手前解析出的固定兼容链。
  static Future<SecurityContext> getCertificateContext(
    String host, {
    String? chainId,
    bool boringfail = false,
    int port = 443,
  }) async {
    return (await getCertificateContextWithMode(host, chainId: chainId, boringfail: boringfail, port: port)).context;
  }

  /// 同时返回本次上下文是否真的使用了畸形叶子证书，供握手失败处理区分回退场景。
  static Future<({SecurityContext context, bool boringfail})> getCertificateContextWithMode(
    String host, {
    String? chainId,
    bool boringfail = false,
    int port = 443,
  }) async {
    var normalizedHost = boringfail ? BoringfailCert.normalizeHost(host) : host;
    var legacy = boringfail ? null : EmudhraChains.byId(chainId);
    var cacheKey = _cacheKey(normalizedHost, legacy?.id, boringfail: boringfail, port: port);
    SecurityContext? securityContext = _certificateMap[cacheKey];
    if (securityContext != null) {
      return (context: securityContext, boringfail: boringfail);
    }

    if (_state != StartState.initialized) {
      await initCAConfig();
    }

    if (boringfail) {
      var malformed = await _getBoringfailContext(normalizedHost, port, cacheKey);
      if (malformed != null) {
        return (context: malformed, boringfail: true);
      }
      // 拉取或构建失败时回退普通 ProxyPin CA，与 mitmproxy 的行为保持一致。
      var normalContext = _certificateMap[_cacheKey(normalizedHost, null)];
      if (normalContext != null) {
        return (context: normalContext, boringfail: false);
      }
    }

    return (
      context: _createSecurityContext(normalizedHost, legacy: legacy, remoteCert: _remoteCertMap[normalizedHost]),
      boringfail: false,
    );
  }

  /// 获取或构建 CVE-2026-114015 的 TLS 上下文；失败返回 null 并负缓存该 host+端口。
  static Future<SecurityContext?> _getBoringfailContext(String host, int port, String cacheKey) {
    if (_boringfailFailed.contains(cacheKey)) {
      return Future.value(null);
    }
    var inFlight = _boringfailInFlight[cacheKey];
    if (inFlight != null) {
      return inFlight;
    }
    var generation = _boringfailGeneration;
    var future = _loadBoringfailContext(host, port, cacheKey, generation);
    _boringfailInFlight[cacheKey] = future;
    return future;
  }

  static Future<SecurityContext?> _loadBoringfailContext(
      String host, int port, String cacheKey, int generation) async {
    try {
      var context = await _createBoringfailContext(host, port);
      if (generation == _boringfailGeneration) {
        _certificateMap[cacheKey] = context;
      }
      return context;
    } catch (e, t) {
      logger.w('CVE-2026-114015 setup failed for $host: $e', error: e, stackTrace: t);
      if (generation == _boringfailGeneration) {
        _boringfailFailed.add(cacheKey);
      }
      return null;
    } finally {
      // 清理缓存会递增 generation，旧任务不能删除新一代的同 key Future。
      if (generation == _boringfailGeneration) {
        _boringfailInFlight.remove(cacheKey);
      }
    }
  }

  static Future<SecurityContext> _createBoringfailContext(String host, int port) async {
    if (host.isEmpty) {
      throw ArgumentError('empty host name');
    }
    var keyPair = _boringfailKeyPair ??= CryptoUtils.generateRSAKeyPair();
    var publicKey = keyPair.publicKey as RSAPublicKey;
    var privateKey = keyPair.privateKey as RSAPrivateKey;
    var leafPem = BoringfailCert.buildMalformedLeafPem(
      host,
      template: _caCert!,
      publicKey: publicKey,
      privateKey: privateKey,
    );
    var chainLoader = debugBoringfailChainLoader ??
        (String host, int port) => BoringfailCert.fetchGenuineChainPem(host, port: port);
    var genuineChainPem = await chainLoader(host, port);
    var chainPem = '$leafPem\n$genuineChainPem';
    var privateKeyPem = CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privateKey);

    var context = SecurityContext(withTrustedRoots: true)
      ..useCertificateChainBytes(chainPem.codeUnits)
      ..allowLegacyUnsafeRenegotiation = true
      ..usePrivateKeyBytes(privateKeyPem.codeUnits);
    logger.d('CVE-2026-114015 intercepting $host:$port with malformed-leaf chain');
    return context;
  }

  /// ssl验证失败时, 根据远程服务器真实证书重新生成叶子证书并刷新缓存
  ///
  /// [host] 域名
  /// [peerCertificate] 远程服务器证书(来自 [SecureSocket.peerCertificate])
  /// [chainId] 失败连接本次使用的兼容链；重新生成时不能改用其他签名者
  ///
  /// 返回 true 表示成功刷新了当前链的证书缓存; 若该链已应用过远程证书, 或解析失败, 返回 false
  static Future<bool> generateByRemoteCert(String host, X509Certificate? peerCertificate,
      {String? chainId}) async {
    if (peerCertificate == null) {
      return false;
    }

    var cacheKey = _cacheKey(host, EmudhraChains.byId(chainId)?.id);
    var remoteCert = _remoteCertMap[host];
    //同一域名只拉取一次远程证书；但不同签名链的上下文需要分别应用这份证书。
    if (remoteCert != null && _remoteCertApplied.contains(cacheKey)) {
      return false;
    }

    try {
      if (remoteCert == null) {
        remoteCert = X509Utils.x509CertificateFromPem(peerCertificate.pem);
        _remoteCertMap[host] = remoteCert;
      }

      if (_state != StartState.initialized) {
        await initCAConfig();
      }

      _createSecurityContext(host, legacy: EmudhraChains.byId(chainId), remoteCert: remoteCert);
      logger.d('regenerate certificate by remote cert for $host');
      return true;
    } catch (e, t) {
      logger.e('generate certificate by remote cert error: $host', error: e, stackTrace: t);
      return false;
    }
  }

  /// 生成域名叶子证书的 [SecurityContext] 并写入缓存
  static SecurityContext _createSecurityContext(String host,
      {EmudhraChain? legacy, X509CertificateData? remoteCert}) {
    var caCert = legacy?.issuerCert ?? _caCert!;
    var caPriKey = legacy?.privateKey ?? _caPriKey;
    var issuerDnBytes = legacy?.issuerDnBytes ?? _caSubjectDnBytes;
    var chainPem = legacy?.chainPem ?? _caChainPem;

    var leafPem = generate(caCert, _serverKeyPair.publicKey as RSAPublicKey, caPriKey, host,
        remoteCert: remoteCert, issuerRawBytes: issuerDnBytes);
    var cer = certificateChainForHandshake(leafPem, caCert.plain!, chainPem);
    var rsaPrivateKey = _serverKeyPair.privateKey as RSAPrivateKey;

    var securityContext = SecurityContext(withTrustedRoots: true)
      ..useCertificateChainBytes(cer.codeUnits)
      ..allowLegacyUnsafeRenegotiation = true
      ..usePrivateKeyBytes(CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(rsaPrivateKey).codeUnits);

    var cacheKey = _cacheKey(host, legacy?.id);
    _certificateMap[cacheKey] = securityContext;
    if (remoteCert == null) {
      _remoteCertApplied.remove(cacheKey);
    } else {
      _remoteCertApplied.add(cacheKey);
    }
    return securityContext;
  }

  /// TLS 握手证书链：叶子之后必须紧跟实际签发它的 CA，再跟上各级签发证书。
  static String certificateChainForHandshake(String leafPem, String caPem, [String? chainPem]) {
    return [leafPem, caPem, if (chainPem?.isNotEmpty ?? false) chainPem!].join('\n');
  }

  /// 生成域名证书 PEM（仅证书，不含私钥）
  static Future<String> generateLeafCertificatePem(String host) async {
    if (_state != StartState.initialized) {
      await initCAConfig();
    }
    //只返回叶子证书: iOS 的信任检查(SecCertificateCreateWithData)一次只接受一张证书,
    //证书链只在 TLS 的 SecurityContext 里附加。
    //这里必须始终使用普通 CA, 不能被旧客户端兼容链覆盖, 否则安装状态检查会去评估已泄露的中间 CA。
    return generate(_caCert!, _serverKeyPair.publicKey as RSAPublicKey, _caPriKey, host,
        issuerRawBytes: _caSubjectDnBytes);
  }

  /// 生成证书
  ///
  /// [remoteCert] 远程服务器真实证书, 若提供则复制其 Subject、SAN、有效期, 以通过客户端严格校验
  /// [issuerRawBytes] 实际签发 CA 的 subject DN 原始字节; 未提供时从 [caRoot] 提取
  static String generate(X509CertificateData caRoot, RSAPublicKey serverPubKey, AsymmetricKey caPriKey, String host,
      {X509CertificateData? remoteCert, Uint8List? issuerRawBytes}) {
    //默认 subject 模板, 以及仅包含域名本身的 SAN
    Map<String, String> x509Subject = {
      'C': 'CN',
      'ST': 'BJ',
      'L': 'Beijing',
      'O': 'Proxy',
      'OU': 'ProxyPin',
      'CN': host,
    };
    List<String> sans = [host];
    DateTime? notBefore;
    DateTime? notAfter;

    //存在远程真实证书时, 复制其 Subject、SAN、有效期, 以通过客户端严格校验
    if (remoteCert != null) {
      x509Subject = _remoteSubject(remoteCert) ?? x509Subject;
      sans = _remoteSans(remoteCert) ?? sans;
      notBefore = remoteCert.validity.notBefore;
      notAfter = remoteCert.validity.notAfter;
    }

    return X509Utils.generateSelfSignedCertificate(caRoot, serverPubKey, caPriKey, 36,
        //签名算法由实际签名的私钥决定, 不能沿用 CA 证书自身的算法: CA 证书可能由另一种密钥签发
        //(EC CA 被 RSA 根交叉签名, 或 RSA CA 被 EC 根签发), 沿用会让声明的算法与实际签名不符
        signatureAlgorithm: X509Utils.signatureAlgorithmFor(caPriKey),
        sans: sans,
        serialNumber: Random().nextInt(1000000).toString(),
        subject: x509Subject,
        issuerRawBytes: issuerRawBytes ?? X509Utils.subjectDnBytesFromPem(caRoot.plain!),
        basicConstraints: BasicConstraints(isCA: false),
        keyUsage: ExtensionKeyUsage(ExtensionKeyUsage.digitalSignature | ExtensionKeyUsage.keyEncipherment),
        extKeyUsage: [ExtendedKeyUsage.SERVER_AUTH],
        notBefore: notBefore,
        notAfter: notAfter);
  }

  /// 提取远程证书的 subject (key 为 OID 字符串, 如 2.5.4.3=CN), 整体替换默认模板避免 CN 重复; 为空返回 null
  static Map<String, String>? _remoteSubject(X509CertificateData remoteCert) {
    Map<String, String> subject = {};
    remoteCert.subject.forEach((key, value) {
      if (value != null && value.isNotEmpty) {
        subject[key] = value;
      }
    });
    return subject.isEmpty ? null : subject;
  }

  /// 提取远程证书的 DNS 类型 SAN, 过滤 DirName 等非 DNS 条目; 为空返回 null
  static List<String>? _remoteSans(X509CertificateData remoteCert) {
    var sans = remoteCert.subjectAlternativNames?.where((e) => !e.startsWith('DirName:')).toList();
    return (sans == null || sans.isEmpty) ? null : sans;
  }

  /// 获取证书主题hash
  static Future<String> systemCertificateName() async {
    if (_state != StartState.initialized) {
      await initCAConfig();
    }

    var subject = caCert!.subject;
    return '${X509Utils.getSubjectHashName(subject)}.0';
  }

  //重新生成根证书
  static Future<void> generateNewRootCA() async {
    if (_state != StartState.initialized) {
      await initCAConfig();
    }

    var generateRSAKeyPair = CryptoUtils.generateRSAKeyPair();
    var serverPubKey = generateRSAKeyPair.publicKey as RSAPublicKey;
    var serverPriKey = generateRSAKeyPair.privateKey as RSAPrivateKey;

    //根据CA证书subject来动态生成目标服务器证书的issuer和subject
    Map<String, String> x509Subject = {
      'C': 'CN',
      'ST': 'BJ',
      'L': 'Beijing',
      'O': 'Proxy',
      'OU': 'ProxyPin',
    };
    x509Subject['CN'] = 'ProxyPin CA (${DateTime.now().dateFormat()},${RandomUtil.randomString(6).toUpperCase()})';

    var csrPem = X509Utils.generateSelfSignedCertificate(
      _caCert!,
      serverPubKey,
      serverPriKey,
      825,
      sans: [x509Subject['CN']!],
      serialNumber: DateTime.now().millisecondsSinceEpoch.toString(),
      //新私钥固定为 RSA: 必须显式指定算法, 否则会沿用旧 CA 证书(可能是 EC)的签名算法
      signatureAlgorithm: X509Utils.signatureAlgorithmFor(serverPriKey),
      issuer: x509Subject,
      subject: x509Subject,
      keyUsage: ExtensionKeyUsage(ExtensionKeyUsage.keyCertSign),
      extKeyUsage: [ExtendedKeyUsage.SERVER_AUTH],
      basicConstraints: BasicConstraints(isCA: true),
    );

    //重新写入根证书
    var caFile = await certificateFile();
    await caFile.writeAsString(csrPem);

    //私钥
    var serverPriKeyPem = CryptoUtils.encodeRSAPrivateKeyToPem(serverPriKey);
    var keyFile = await privateKeyFile();
    await keyFile.writeAsString(serverPriKeyPem);

    //新生成的根证书不带链, 清掉旧链
    var chainFile = await certificateChainFile();
    if (await chainFile.exists()) {
      await chainFile.delete();
    }
    cleanCache();
    _state = StartState.uninitialized;
  }

  ///重置默认根证书
  static Future<void> resetDefaultRootCA() async {
    var caFile = await certificateFile();
    await caFile.delete();

    var keyFile = await privateKeyFile();
    await keyFile.delete();

    var chainFile = await certificateChainFile();
    if (await chainFile.exists()) {
      await chainFile.delete();
    }
    cleanCache();
    _state = StartState.uninitialized;
    initCAConfig();
  }

  static Future<void> initCAConfig() async {
    if (_state == StartState.initialized || _state == StartState.initializing) {
      return _initializationCompleter.future;
    }

    var startTime = DateTime.now().millisecondsSinceEpoch;

    _state = StartState.initializing;
    _initializationCompleter = Completer<void>();

    try {
      _serverKeyPair = CryptoUtils.generateRSAKeyPair();

      //从项目目录加入ca根证书
      var caPemFile = await certificateFile();
      var caPem = await caPemFile.readAsString();
      _caCert = X509Utils.x509CertificateFromPem(caPem);
      //提取 CA subject DN 原始字节, 供签发叶子证书时作为 issuer, 保证与 CA 二进制精确匹配(兼容 iOS 严格校验)
      _caSubjectDnBytes = X509Utils.subjectDnBytesFromPem(caPem);
      //根据CA证书subject来动态生成目标服务器证书的issuer和subject

      //从项目目录加入ca私钥(RSA 或 EC)
      var keyFile = await privateKeyFile();
      _caPriKey = CryptoUtils.privateKeyFromPem(await keyFile.readAsString());

      //自定义 CA 带中间证书链时, 叶子证书需一并下发
      var chainFile = await certificateChainFile();
      _caChainPem = await chainFile.exists() ? (await chainFile.readAsString()).trim() : '';

      _state = StartState.initialized;
      _initializationCompleter.complete();
    } catch (e) {
      logger.e('init ca config error:$e');
      _state = StartState.uninitialized;
      _initializationCompleter.completeError(e);
    }

    logger.d('init ca config end cost:${DateTime.now().millisecondsSinceEpoch - startTime}');

    return _initializationCompleter.future;
  }

  /// 证书文件
  static Future<File> certificateFile() async {
    final String appPath = await getApplicationSupportDirectory().then((value) => value.path);
    var caFile = File("$appPath${Platform.pathSeparator}ca.crt");
    if (!(await caFile.exists())) {
      var body = await FileRead.read('assets/certs/ca.crt');
      await caFile.writeAsBytes(body.buffer.asUint8List());
    }

    return caFile;
  }

  /// 证书链文件(自定义 CA 的中间证书, 导入时写入)
  static Future<File> certificateChainFile() async {
    final String appPath = await getApplicationSupportDirectory().then((value) => value.path);
    return File("$appPath${Platform.pathSeparator}ca_chain.pem");
  }

  ///证书pem格式内容
  static Future<String> certificatePem() async {
    var caFile = await certificateFile();
    return caFile.readAsString();
  }

  /// 私钥文件
  static Future<File> privateKeyFile() async {
    final String appPath = await getApplicationSupportDirectory().then((value) => value.path);
    var caFile = File("$appPath${Platform.pathSeparator}ca_key.pem");
    if (!(await caFile.exists())) {
      var body = await FileRead.read('assets/certs/ca_key.pem');
      await caFile.writeAsBytes(body.buffer.asUint8List());
    }

    return caFile;
  }

  ///生成 p12文件
  static Future<Uint8List> generatePkcs12(String? password) async {
    var caFile = await CertificateManager.certificateFile();
    var keyFile = await CertificateManager.privateKeyFile();
    var chainFile = await certificateChainFile();
    var chainPem = await chainFile.exists() ? await chainFile.readAsString() : null;
    var certificates = certificatesForExport(await caFile.readAsString(), chainPem);
    return Pkcs12.generatePkcs12(await keyFile.readAsString(), certificates, password: password);
  }

  /// 导出 p12 用的证书列表: CA 证书在前, 其后是导入时保存的链证书(去重)
  ///
  /// 不带上链证书的话, 导入自定义 CA 后导出再导入会丢链
  static List<String> certificatesForExport(String caPem, String? chainPem) {
    var certificates = [caPem];
    if (chainPem != null) {
      var regex = RegExp(r'-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----');
      for (var match in regex.allMatches(chainPem)) {
        var pem = match.group(0)!.trim();
        if (!certificates.contains(pem)) {
          certificates.add(pem);
        }
      }
    }
    return certificates;
  }

  ///import p12文件
  static Future<void> importPkcs12(Uint8List pkcs12, String? password) async {
    var decodePkcs12 = Pkcs12.parsePkcs12(pkcs12, password: password);

    //p12 内 safe bag 顺序没有保证(私钥、根证书都可能在前面), 按公钥匹配私钥与 CA 证书
    var selection = selectCaFromPems(decodePkcs12);

    var caFile = await CertificateManager.certificateFile();
    var keyFile = await CertificateManager.privateKeyFile();
    await keyFile.writeAsString(selection.key);
    await caFile.writeAsString(selection.ca);

    //其余证书去重后作为中间链保存; 没有则清除旧链
    var chainFile = await certificateChainFile();
    if (selection.chain.isEmpty) {
      if (await chainFile.exists()) {
        await chainFile.delete();
      }
    } else {
      await chainFile.writeAsString(selection.chain.join('\n'));
    }

    cleanCache();
    _state = StartState.uninitialized;
    initCAConfig();
  }

  /// 从 p12 解出的 PEM 中选出私钥及其配对的 CA 证书
  ///
  /// safe bag 的顺序没有保证(私钥、根证书都可能在首位), 因此按公钥身份匹配;
  /// 只有证书会进入证书链(私钥 bag 不能写进 ca_chain.pem), 并按签发关系排序
  static ({String key, String ca, List<String> chain}) selectCaFromPems(List<String> pems) {
    var keys = pems.where((pem) => pem.contains('PRIVATE KEY')).toList();
    var certificates = pems.where((pem) => pem.contains('CERTIFICATE')).toList();
    if (keys.isEmpty || certificates.isEmpty) {
      throw Exception('Invalid pkcs12 file: private key or certificate missing');
    }

    for (var keyPem in keys) {
      var identity = CryptoUtils.publicKeyIdentity(CryptoUtils.privateKeyFromPem(keyPem));
      for (var certPem in certificates) {
        if (X509Utils.subjectPublicKeyIdentity(certPem) == identity) {
          var rest = certificates.where((pem) => pem != certPem).toList();
          return (key: keyPem, ca: certPem, chain: _orderChain(certPem, rest));
        }
      }
    }
    throw Exception('Invalid pkcs12 file: no certificate matches the private key');
  }

  /// 按签发关系排列中间证书: 紧挨着 CA 的签发证书在前, 依次向上直到根
  ///
  /// p12 里证书顺序任意, 直接下发可能出现 root -> intermediate 这种逆序。
  /// 交叉签名的 CA 会有多张同名(同公钥)但签发者不同的证书, 一张走完后换下一个变体继续向上,
  /// 这样每条到根的路径都是有序的; 与路径无关的证书去重后放在最后
  static List<String> _orderChain(String caPem, List<String> candidates) {
    var ca = X509Utils.x509CertificateFromPem(caPem);
    var caSubject = _dnKey(ca.subject);
    var chain = <String>[];
    var pool = [...candidates];
    var current = ca;

    while (pool.isNotEmpty) {
      var issuer = _dnKey(current.issuer);
      var index = pool.indexWhere((pem) => _dnKey(X509Utils.x509CertificateFromPem(pem).subject) == issuer);
      if (index < 0) {
        //交叉签名的同名证书: 换一个签发者不同的变体继续向上
        index = pool.indexWhere((pem) => _dnKey(X509Utils.x509CertificateFromPem(pem).subject) == caSubject);
      }
      if (index < 0) {
        break;
      }
      var pem = pool.removeAt(index);
      chain.add(pem);
      current = X509Utils.x509CertificateFromPem(pem);
    }

    for (var pem in pool) {
      if (!chain.contains(pem)) {
        chain.add(pem);
      }
    }
    return chain;
  }

  static String _dnKey(Map<String, String?> dn) {
    var entries = dn.entries.map((entry) => '${entry.key}=${entry.value}').toList()..sort();
    return entries.join('|');
  }

  /// 获取证书详细信息
  static Future<X509CertificateData> getCertificateDetails() async {
    if (_state != StartState.initialized) {
      await initCAConfig();
    }
    return caCert!;
  }
}
