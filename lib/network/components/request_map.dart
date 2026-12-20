/*
 * Copyright 2025 Hongen Wang All rights reserved.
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

import 'dart:convert';
import 'dart:io';

import 'package:proxypin/network/components/interceptor.dart';
import 'package:proxypin/network/components/manager/environment_manager.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/file_read.dart';

import 'js/script_engine.dart';
import 'manager/request_map_manager.dart';
import 'manager/script_manager.dart';

///  RequestRewriteComponent is a component that can rewrite the request before sending it to the server.
/// @author Hongen Wang
class RequestMapInterceptor extends Interceptor {
  static RequestMapInterceptor instance = RequestMapInterceptor._();
  static JavaScriptRuntimePool? flutterJsPool;
  static Map<dynamic, dynamic> scriptSession = {};

  final managerInstance = RequestMapManager.instance;

  RequestMapInterceptor._();

  /// 用环境变量渲染 {{name}}。若 EnvironmentManager 未加载或未启用,返回原字符串。
  static String? _renderEnv(String? input) => EnvironmentManager.tryRender(input);

  ///脚本上下文
  Map<String, dynamic> scriptContext(RequestMapRule rule) {
    final env = EnvironmentManager.instanceOrNull?.flatMap() ?? const <String, String>{};
    return {
      'scriptName': rule.name,
      'os': Platform.operatingSystem,
      'session': scriptSession,
      'env': env,
    };
  }

  @override
  Future<HttpResponse?> execute(HttpRequest request) async {
    final manager = await managerInstance;
    if (!manager.enabled) {
      return null;
    }
    RequestMapRule? mapRule = manager.findMatch(request.requestUrl, method: request.method);
    if (mapRule == null) {
      return null;
    }
    var item = await manager.getMapItem(mapRule);
    if (item == null) {
      return null;
    }

    HttpResponse? response;
    if (mapRule.type == RequestMapType.local) {
      // 本地映射
      response = await mapLocalResponse(mapRule, item);
    } else if (mapRule.type == RequestMapType.script && item.script != null) {
      response = await executeScript(request, mapRule, item.script!);
    }

    if (response == null) {
      return null;
    }

    response.request = request;
    request.response = response;
    return response;
  }

  /// 重写响应
  Future<HttpResponse> mapLocalResponse(RequestMapRule rule, RequestMapItem item) async {
    HttpResponse response = HttpResponse(HttpStatus.valueOf(item.statusCode ?? 200));
    item.headers?.forEach((key, value) {
      response.headers.set(key, _renderEnv(value) ?? value);
    });
    if (item.bodyType == MapBodyType.file.name) {
      final bodyFile = _renderEnv(item.bodyFile);
      if (bodyFile == null) return response;
      response.body = await FileRead.readFile(bodyFile);
    } else if (item.body != null) {
      final body = _renderEnv(item.body) ?? item.body!;
      response.body =
          response.charset == 'utf-8' || response.charset == 'utf8' ? utf8.encode(body) : body.codeUnits;
    }
    return response;
  }

  /// script执行
  Future<HttpResponse?> executeScript(HttpRequest request, RequestMapRule rule, String script) async {
    flutterJsPool ??=
        JavaScriptRuntimePool(size: JavaScriptEngine.defaultRuntimePoolSize, consoleLog: ScriptManager.consoleLog);
    final ctxMap = scriptContext(rule);
    final envBefore = Map<String, String>.from(ctxMap['env'] as Map);
    var context = jsonEncode(ctxMap);
    var jsRequest = jsonEncode(await JavaScriptEngine.convertJsRequest(request));

    var result = await flutterJsPool!.run((flutterJs) async {
      var jsResult = await flutterJs.evaluateAsync(
          """var request = $jsRequest, context = $context;  request['scriptContext'] = context; $script\n  onRequest(context, request)""");
      return await JavaScriptEngine.jsResultResolve(flutterJs, jsResult);
    });
    if (result == null) {
      return null;
    }

    if (result['scriptContext']?['session'] != null) {
      scriptSession = result['scriptContext']['session'];
    }
    // 应用脚本对 env 的写入
    final scriptCtx = result['scriptContext'];
    if (scriptCtx is Map && scriptCtx['env'] is Map) {
      final mgr = EnvironmentManager.instanceOrNull;
      if (mgr != null && mgr.enabled) {
        if (mgr.applyScriptEnvChanges(envBefore, scriptCtx['env'] as Map)) {
          await mgr.flushConfig();
        }
      }
    }
    HttpResponse response = HttpResponse(HttpStatus.valueOf(200));
    response = JavaScriptEngine.convertHttpResponse(response, result);
    return response;
  }
}
