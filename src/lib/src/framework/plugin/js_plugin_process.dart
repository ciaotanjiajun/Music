import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quickjs_engine/quickjs_engine.dart';

import '../ipc/json_rpc.dart';
import '../../app_version.dart';
import '../../services/network_router.dart';
import 'plugin_manifest.dart';
import 'plugin_process.dart';

/// 跨平台 JavaScript 插件运行实例（QuickJS-NG，Windows / Android / Linux 同一套运行时）。
///
/// 传输层不再依赖外部可执行文件或平台专属进程：
/// - 脚本入口是插件目录里的 `plugin.js`，导出 `module.exports = { dispatch(method, params) }`；
/// - 宿主提供 `musicHost.request / saveState / log`，脚本用 Promise / async-await 编写业务逻辑；
/// - 宿主在 Dart 侧完成 HTTP 请求并回注结果，脚本本身不依赖任何平台 API 或 Node/浏览器扩展；
/// - 会话状态写入插件自己的文件夹 `<plugins>/<id>/state.json`（Windows / Android 同构），
///   卸载插件并勾选清理数据时一并删除；旧布局 `<数据根>/<id>/state.json` 仅作迁移回退。
class JsPluginProcess implements PluginProcessHandle {
  JsPluginProcess(
    this.manifest, {
    this.onLog,
    this.onEvent,
    this.onPhaseTiming,
  });

  final PluginManifest manifest;
  final void Function(String line)? onLog;
  final void Function(String method, Object? params)? onEvent;

  /// 启动各阶段耗时回调（read / runtime / script / handshake），用于定位启动瓶颈。
  final void Function(String phase, int elapsedMs)? onPhaseTiming;

  QuickJsRuntime2? _runtime;
  PluginState _state = PluginState.discovered;
  String? _lastError;
  String? _lastStateError;
  File? _stateFile;

  /// 单个插件 state.json 的最大字节数。
  ///
  /// 旧上限 2 MB 会静默丢弃酷狗歌词缓存等正常状态；提高到 8 MB，并在超限 /
  /// 写入失败时记录日志、通过 [lastStateError] 暴露错误，不再无声丢失。
  static const int maxStateBytes = 8 * 1024 * 1024;

  /// 单飞队列：同一插件实例一次只处理一个 RPC，避免 QuickJS 单上下文重入。
  Future<void> _queue = Future<void>.value();

  @override
  PluginState get state => _state;

  @override
  String? get lastError => _lastError;

  /// 最近一次插件状态持久化失败的原因（超限 / 磁盘错误）；成功写入后清空。
  String? get lastStateError => _lastStateError;

  @override
  bool get isRunning => _runtime != null && _state == PluginState.ready;

  @override
  int? get pid => null;

  @override
  Future<Map<String, Object?>> start({
    Duration timeout = const Duration(seconds: 20),
    String? dataDir,
  }) async {
    if (_runtime != null) return {'alreadyRunning': true};
    _state = PluginState.starting;
    _lastError = null;
    _lastStateError = null;

    final entry = manifest.entryPath;
    final file = File(entry);
    if (!await file.exists()) {
      _state = PluginState.failed;
      _lastError = '入口不存在：$entry';
      throw RpcException(RpcErrorCode.invalidRequest, _lastError!);
    }

    final readSw = Stopwatch()..start();
    String script;
    try {
      script = await file.readAsString();
      onPhaseTiming?.call('read', readSw.elapsedMilliseconds);
    } catch (e) {
      onPhaseTiming?.call('read', readSw.elapsedMilliseconds);
      _state = PluginState.failed;
      _lastError = '读取插件脚本失败：$e';
      throw RpcException(RpcErrorCode.internalError, _lastError!);
    }

    _stateFile = null;
    String stateJson = '{}';
    try {
      final dir = manifest.dir ??
          (dataDir != null && dataDir.isNotEmpty
              ? Directory('$dataDir${Platform.pathSeparator}${manifest.id}')
              : null);
      if (dir != null) {
        if (!dir.existsSync()) dir.createSync(recursive: true);
        final sf = File('${dir.path}${Platform.pathSeparator}state.json');
        _stateFile = sf;
        if (sf.existsSync()) {
          final raw = sf.readAsStringSync().trim();
          if (raw.startsWith('{')) stateJson = raw;
        } else if (dataDir != null && dataDir.isNotEmpty) {
          // 兼容旧布局：状态文件还在 <数据根>/<id>/state.json。
          final legacy = File('$dataDir${Platform.pathSeparator}${manifest.id}'
              '${Platform.pathSeparator}state.json');
          if (legacy.existsSync()) {
            final raw = legacy.readAsStringSync().trim();
            if (raw.startsWith('{')) {
              stateJson = raw;
              sf.writeAsStringSync(raw, flush: true);
            }
          }
        }
      }
    } catch (_) {
      // 数据目录不可写不阻止插件启动，只是会话态不持久化。
    }

    // 脚本读取是异步 I/O，但 QuickJS 运行时创建与脚本解析执行都在当前
    // isolate 同步完成。让出一次事件循环，避免多个并行启动的插件把各自的
    // 脚本求值堆在同一个事件循环批次里连续阻塞 UI 帧。
    await Future<void>.delayed(Duration.zero);

    try {
      final runtimeSw = Stopwatch()..start();
      final runtime = QuickJsRuntime2(
        memoryLimit: 64 * 1024 * 1024,
        timeout: 30000,
        hostPromiseRejectionHandler: (reason) {
          _log('未处理的 Promise 异常：$reason');
        },
      );
      onPhaseTiming?.call('runtime', runtimeSw.elapsedMilliseconds);
      _runtime = runtime;
      runtime.onMessage('musicHost', _handleHostMessage);

      final scriptSw = Stopwatch()..start();
      try {
        final boot = runtime.evaluate(_bootstrapScript(stateJson));
        if (boot.isError) {
          throw StateError('初始化运行桥失败：${boot.stringResult}');
        }
        runtime.evaluate(
            'var module = { exports: {} }; var exports = module.exports; 1;');
        final evaled = runtime.evaluate(script, sourceUrl: entry);
        if (evaled.isError) {
          throw StateError('插件脚本语法/运行错误：${evaled.stringResult}');
        }
        final bind = runtime.evaluate(
            '(__musicHostBind(module.exports && typeof module.exports.dispatch === "function" '
            '? module.exports : (module.exports && module.exports.default) || module.exports)); 1;');
        if (bind.isError) {
          throw StateError('绑定插件导出失败：${bind.stringResult}');
        }
        final ok = runtime.evaluate(
            '!!(module.exports && (typeof module.exports.dispatch === "function" || '
            'typeof module.exports === "function"))');
        if (ok.stringResult != 'true') {
          throw StateError('插件脚本必须导出 module.exports = { dispatch }');
        }
      } finally {
        onPhaseTiming?.call('script', scriptSw.elapsedMilliseconds);
      }

      final handshakeSw = Stopwatch()..start();
      final hello = await _callNow(
        'handshake',
        {'protocol': kPluginProtocolVersion, 'app': 'music'},
        timeout,
      );
      onPhaseTiming?.call('handshake', handshakeSw.elapsedMilliseconds);
      _state = PluginState.ready;
      _lastError = null;
      return hello is Map
          ? Map<String, Object?>.from(hello)
          : <String, Object?>{};
    } catch (e) {
      _state = PluginState.failed;
      _lastError = '$e';
      await _disposeRuntime();
      if (e is RpcException) {
        throw RpcException(e.code, _lastError!, e.data);
      }
      if (e is TimeoutException) {
        throw RpcException(RpcErrorCode.internalError, '启动超时：${manifest.id}');
      }
      throw RpcException(RpcErrorCode.internalError, _lastError!);
    }
  }

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) {
    final completer = Completer<Object?>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _callNow(method, params, timeout));
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<Object?> _callNow(
    String method,
    Map<String, Object?>? params,
    Duration timeout,
  ) async {
    final rt = _runtime;
    if (rt == null || _state == PluginState.stopped) {
      throw RpcException(RpcErrorCode.internalError, '插件未运行：${manifest.id}');
    }
    final paramsJson = jsonEncode(params ?? const <String, Object?>{});
    final started = rt.evaluate(
        '__musicHostDispatch(${_jsString(method)}, ${_jsString(paramsJson)}); 1;');
    if (started.isError) {
      throw RpcException(
          RpcErrorCode.internalError, 'JS 调用失败：${started.stringResult}');
    }

    final sw = Stopwatch()..start();
    while (true) {
      if (!identical(_runtime, rt) || _state == PluginState.stopped) {
        throw RpcException(RpcErrorCode.internalError, '插件已停止：${manifest.id}');
      }
      rt.executePendingJob();
      final take = rt.evaluate('__musicHostTakeResult()');
      if (take.isError) {
        throw RpcException(
            RpcErrorCode.internalError, 'JS 执行失败：${take.stringResult}');
      }
      final out = take.stringResult;
      if (out.isNotEmpty) {
        Object? decoded;
        try {
          decoded = jsonDecode(out);
        } catch (e) {
          throw RpcException(RpcErrorCode.internalError,
              '插件返回了无法解析的结果：${out.length > 200 ? '${out.substring(0, 200)}…' : out}');
        }
        if (decoded is! Map) {
          throw RpcException(RpcErrorCode.internalError, '插件结果格式异常');
        }
        if (decoded['ok'] == true) {
          return decoded['value'];
        }
        final err = decoded['error'];
        final errMap = err is Map
            ? Map<String, dynamic>.from(err)
            : const <String, dynamic>{};
        final message = (errMap['message'] ?? '插件调用失败').toString();
        final code = (errMap['code'] as num?)?.toInt() ?? -1;
        final payload = errMap['payload'];
        if (code == -32601 || message.startsWith('method not found:')) {
          throw RpcException(RpcErrorCode.methodNotFound, message);
        }
        final payloadMap = payload is Map
            ? Map<String, Object?>.from(payload)
            : <String, Object?>{};
        final redirect =
            (payloadMap['redirectUrl'] ?? payloadMap['url'])?.toString();
        if (redirect != null && redirect.isNotEmpty) {
          throw RpcException(1005, message, {
            'redirectUrl': redirect,
            'sourceCode': code,
          });
        }
        if (code == 301) {
          throw RpcException(RpcErrorCode.notLoggedIn, '需要登录',
              {'sourceCode': code, ...payloadMap});
        }
        throw RpcException(RpcErrorCode.upstreamError, message, {
          'sourceCode': code,
          ...payloadMap,
        });
      }
      if (sw.elapsedMilliseconds >= timeout.inMilliseconds) {
        throw RpcException(RpcErrorCode.internalError, '调用超时：$method');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  void _handleHostMessage(dynamic raw) {
    if (raw is! Map) return;
    final map = Map<String, dynamic>.from(raw);
    final type = (map['type'] ?? '').toString();
    switch (type) {
      case 'saveState':
        _saveState(map['state']);
        break;
      case 'log':
        _log('[${manifest.id}] ${map['message'] ?? ''}');
        break;
      case 'http':
        final id = (map['id'] as num?)?.toInt();
        if (id == null) return;
        final opts = map['headers'] != null
            ? <String, dynamic>{
                'url': map['url'],
                'method': map['method'],
                'headers': map['headers'],
                'body': map['body'],
              }
            : <String, dynamic>{
                'url': map['url'],
                'method': map['method'],
                'body': map['body'],
              };
        // 不在 JS 引擎的 evaluate 栈内重入 evaluate：排到微任务再发请求。
        unawaited(Future<void>.microtask(() => _handleHttp(id, opts)));
        break;
    }
  }

  Future<void> _handleHttp(int id, Map<String, dynamic> opts) async {
    final rt = _runtime;
    if (rt == null) return;
    final url = (opts['url'] ?? '').toString();
    final method = (opts['method'] ?? 'GET').toString().toUpperCase();
    final headers = <String, String>{};
    final rawHeaders = opts['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        final name = k.toString();
        final value = v?.toString() ?? '';
        if (name.isNotEmpty) headers[name] = value;
      });
    }
    final body = opts['body'] is String ? opts['body'] as String : null;

    Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (e) {
      if (identical(_runtime, rt) && _state != PluginState.stopped) {
        rt.evaluate('__musicHostRespond($id, false, 0, "{}", "", '
            '${_jsString(e.toString())}); 1;');
        rt.executePendingJob();
      }
      return;
    }
    final purpose = NetworkRouter.instance.purposeForPlugin(manifest, uri);
    await NetworkRouter.instance.ensureDetected();
    final decisions =
        NetworkRouter.instance.routePlan(purpose, sourceId: manifest.id);

    for (var i = 0; i < decisions.length; i++) {
      final decision = decisions[i];
      final client = NetworkRouter.instance.createHttpClient(
        purpose,
        sourceId: manifest.id,
        decision: decision,
      );
      try {
        final request = await client
            .openUrl(method, uri)
            .timeout(const Duration(seconds: 15));
        request.followRedirects = true;
        request.maxRedirects = 8;
        headers.forEach((k, v) {
          try {
            request.headers.set(k, v);
          } catch (_) {
            // 非法头名跳过，不因单个头失败阻断请求。
          }
        });
        if (body != null) {
          final bytes = Uint8List.fromList(utf8.encode(body));
          request.contentLength = bytes.length;
          request.add(bytes);
        }
        final resp = await request.close().timeout(const Duration(seconds: 30));
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
          builder.add(chunk);
          if (builder.length > 16 * 1024 * 1024) {
            throw StateError('响应体超过 16MB 限制');
          }
        }
        final text = utf8.decode(builder.takeBytes(), allowMalformed: true);
        final respHeaders = <String, String>{};
        resp.headers.forEach((name, values) {
          final lower = name.toLowerCase();
          respHeaders[lower] = values.join(', ');
        });
        if (!identical(_runtime, rt) || _state == PluginState.stopped) return;
        rt.evaluate('__musicHostRespond($id, true, ${resp.statusCode}, '
            '${_jsString(jsonEncode(respHeaders))}, ${_jsString(text)}, ""); 1;');
        rt.executePendingJob();
        return;
      } catch (e) {
        final canRetry =
            i + 1 < decisions.length && NetworkRouter.isNetworkError(e);
        if (canRetry) continue;
        if (identical(_runtime, rt) && _state != PluginState.stopped) {
          rt.evaluate('__musicHostRespond($id, false, 0, "{}", "", '
              '${_jsString(e.toString())}); 1;');
          rt.executePendingJob();
        }
        return;
      } finally {
        try {
          client.close(force: true);
        } catch (_) {}
      }
    }
  }

  void _saveState(dynamic raw) {
    final sf = _stateFile;
    if (sf == null) return;
    _lastStateError = persistState(sf, raw, onLog: _log);
  }

  /// 把插件状态写入 [file]；返回 null 表示成功，否则返回可读错误文本。
  ///
  /// 按 UTF-8 字节数计算上限（不是 String.length，中文 / emoji 不会被低估）。
  static String? persistState(
    File file,
    dynamic raw, {
    int maxBytes = maxStateBytes,
    void Function(String line)? onLog,
  }) {
    try {
      final text = jsonEncode(raw is Map ? raw : <String, dynamic>{});
      final bytes = utf8.encode(text);
      if (bytes.length > maxBytes) {
        final mb = (maxBytes / (1024 * 1024)).toStringAsFixed(0);
        final error = '保存状态失败：状态大小 ${bytes.length} 字节超过上限 $mb MB，'
            '未写入 ${file.path} · 请清理插件缓存或减少持久化数据';
        onLog?.call(error);
        return error;
      }
      file.writeAsStringSync(text, flush: true);
      return null;
    } catch (e) {
      final error = '保存状态失败：$e';
      onLog?.call(error);
      return error;
    }
  }

  Future<void> _disposeRuntime() async {
    final rt = _runtime;
    _runtime = null;
    if (rt == null) return;
    try {
      rt.dispose();
    } catch (e) {
      _log('释放 JS 运行时异常：$e');
    }
  }

  @override
  Future<void> stop({bool graceful = true}) async {
    if (_state == PluginState.stopped && _runtime == null) return;
    _state = PluginState.stopped;
    await _disposeRuntime();
  }

  void _log(String line) => onLog?.call(line);

  static String _jsString(String s) {
    final encoded = jsonEncode(s);
    return encoded
        .replaceAll('\u2028', r'\u2028')
        .replaceAll('\u2029', r'\u2029');
  }

  String _bootstrapScript(String stateJson) {
    return r'''
(function () {
  var pending = {};
  var nextId = 1;
  var pluginExports = null;
  function sendHost(obj) {
    sendMessage('musicHost', JSON.stringify(obj));
  }
  globalThis.musicHost = {
    state: JSON.parse(__STATE_LITERAL__),
    saveState: function (s) {
      sendHost({ type: 'saveState', state: s || {} });
    },
    log: function (m) {
      sendHost({ type: 'log', message: String(m) });
    },
    request: function (opts) {
      return new Promise(function (resolve, reject) {
        var id = nextId++;
        pending[id] = { resolve: resolve, reject: reject };
        opts = opts || {};
        sendHost({
          type: 'http',
          id: id,
          url: String(opts.url || ''),
          method: String(opts.method || 'GET'),
          headers: opts.headers || {},
          body: (opts.body !== undefined && opts.body !== null) ? String(opts.body) : null
        });
      });
    }
  };
  globalThis.__musicHostRespond = function (id, ok, status, headersJson, body, err) {
    var p = pending[id];
    if (!p) return;
    delete pending[id];
    if (ok) {
      var headers = {};
      try { headers = JSON.parse(headersJson || '{}'); } catch (e) {}
      p.resolve({ status: status, headers: headers, body: body || '' });
    } else {
      p.reject(new Error(err || 'network error'));
    }
  };
  globalThis.__musicHostResult = '';
  globalThis.__musicHostDispatch = function (method, paramsJson) {
    globalThis.__musicHostResult = '';
    Promise.resolve().then(function () {
      if (!pluginExports || typeof pluginExports.dispatch !== 'function') {
        throw new Error('插件未导出 dispatch 方法');
      }
      return pluginExports.dispatch(method, JSON.parse(paramsJson || '{}'));
    }).then(function (value) {
      globalThis.__musicHostResult = JSON.stringify({
        ok: true,
        value: value === undefined ? null : value
      });
    }, function (err) {
      var message = err && err.message ? String(err.message) : String(err);
      var code = err && typeof err.code === 'number' ? err.code : -1;
      var payload = null;
      if (err && err.payload !== undefined) {
        try { payload = err.payload; } catch (e) {}
      }
      globalThis.__musicHostResult = JSON.stringify({
        ok: false,
        error: { message: message, code: code, payload: payload }
      });
    });
  };
  globalThis.__musicHostTakeResult = function () {
    var r = globalThis.__musicHostResult;
    return r || '';
  };
  globalThis.__musicHostBind = function (exp) {
    pluginExports = exp;
    return true;
  };
  // 平台信息只读暴露，供脚本做兼容判断（非必需）。
  globalThis.musicHost.platform = __PLATFORM_LITERAL__;
  globalThis.musicHost.appVersion = __APP_VERSION_LITERAL__;
})();
'''
        .replaceFirst('__STATE_LITERAL__', _jsString(stateJson))
        .replaceFirst('__PLATFORM_LITERAL__', _jsString(_platformName()))
        .replaceFirst('__APP_VERSION_LITERAL__', _jsString(AppVersion.full));
  }

  static String _platformName() => Platform.operatingSystem;
}
