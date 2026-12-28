import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Which backend the dashboard talks to first.
///
/// Opened from the Local Hub (`http://<LAN-IP>:8000`, localhost, …) → hub
/// mode: same-origin `/api/*` on the shop LAN, with Supabase still used for
/// everything the hub does not serve. Opened from the public site → cloud.
abstract final class BackendMode {
  static final bool isHub = kIsWeb && isLocalHost(Uri.base.host);

  static bool isLocalHost(String host) {
    final h = host.trim().toLowerCase();
    if (h.isEmpty) return false;
    if (h == 'localhost' || h == '127.0.0.1' || h == '::1' || h == '[::1]') {
      return true;
    }
    final parts = h.split('.');
    if (parts.length != 4) return false;
    final octets = [for (final p in parts) int.tryParse(p)];
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    final a = octets[0]!, b = octets[1]!, c = octets[2]!;
    if (a == 10) return true;
    if (a == 192 && b == 168) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 40 && b == 40 && c == 40) return true;
    return false;
  }
}

/// Shown when a cloud-only feature is used while the hub reports no internet.
const kOfflineMediaMessage =
    'رفع الصور والملفات يحتاج إنترنت — النت فاصل حالياً، أعد المحاولة بعد رجوع الاتصال';

class HubApiException implements Exception {
  const HubApiException(this.status, this.code, this.message);

  /// 0 = hub unreachable / timeout.
  final int status;
  final String code;
  final String message;

  bool get isUnreachable => status == 0;

  @override
  String toString() => message;
}

/// True for transport failures (no internet / DNS / timeout), not for
/// Postgres errors that came back from a reachable server.
bool looksLikeNetworkError(Object error) {
  if (error is TimeoutException || error is http.ClientException) return true;
  final text = '$error'.toLowerCase();
  return text.contains('failed to fetch') ||
      text.contains('xmlhttprequest') ||
      text.contains('networkerror') ||
      text.contains('network error') ||
      text.contains('socketexception') ||
      text.contains('connection refused') ||
      text.contains('connection closed') ||
      text.contains('err_internet_disconnected') ||
      text.contains('err_name_not_resolved') ||
      text.contains('timed out');
}

class HubHealth {
  const HubHealth({
    required this.reachable,
    this.cloudOnline = false,
    this.fujitsuOnline,
    this.pendingOutbox = 0,
    this.lastCloudSyncAt,
    this.lanUrls = const [],
    this.version,
    this.dryRun = false,
    this.ttsAvailable = false,
    this.ttsEdgeAvailable = false,
    this.ttsElevenLabsConfigured = false,
  });

  const HubHealth.unreachable() : this(reachable: false);

  factory HubHealth.fromJson(Map<String, dynamic> json) => HubHealth(
        reachable: true,
        cloudOnline: json['cloud_online'] == true,
        fujitsuOnline: json['fujitsu_online'] is bool
            ? json['fujitsu_online'] as bool
            : null,
        pendingOutbox: (json['pending_outbox_count'] as num?)?.toInt() ?? 0,
        lastCloudSyncAt:
            DateTime.tryParse('${json['last_cloud_sync_at'] ?? ''}')?.toLocal(),
        lanUrls: [
          for (final u in (json['lan_urls'] as List? ?? const [])) '$u',
        ],
        version: json['version']?.toString(),
        dryRun: json['dry_run'] == true,
        ttsAvailable: json['tts_available'] == true ||
            json['tts_edge_available'] == true,
        ttsEdgeAvailable: json['tts_edge_available'] == true ||
            json['tts_available'] == true,
        ttsElevenLabsConfigured: json['tts_elevenlabs_configured'] == true,
      );

  final bool reachable;
  final bool cloudOnline;
  final bool? fujitsuOnline;
  final int pendingOutbox;
  final DateTime? lastCloudSyncAt;
  final List<String> lanUrls;
  final String? version;
  final bool dryRun;

  /// Local hub can synthesize Egyptian neural speech (`edge-tts`).
  final bool ttsAvailable;
  final bool ttsEdgeAvailable;
  final bool ttsElevenLabsConfigured;
}

/// Same-origin client for the Local Hub REST API.
class HubApi {
  HubApi._();

  static final instance = HubApi._();

  static const _tokenKey = 'safeer_hub_token_v1';
  static const _timeout = Duration(seconds: 6);

  String? _token;
  var _tokenLoaded = false;
  HubHealth? lastHealth;

  bool get enabled => BackendMode.isHub;

  /// Hub mode with a staff token (issued at staff login).
  bool get usable => enabled && (_token?.isNotEmpty ?? false);

  /// The hub answered and says Supabase is unreachable.
  bool get cloudKnownOffline {
    final h = lastHealth;
    return enabled && h != null && h.reachable && !h.cloudOnline;
  }

  Future<void> loadToken() async {
    if (_tokenLoaded || !enabled) return;
    _tokenLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _token = prefs.getString(_tokenKey);
    } catch (_) {}
  }

  Future<void> setToken(String? token) async {
    _token = token;
    _tokenLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (token == null || token.isEmpty) {
        await prefs.remove(_tokenKey);
      } else {
        await prefs.setString(_tokenKey, token);
      }
    } catch (_) {}
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final origin = Uri.parse(Uri.base.origin);
    return origin.replace(
      path: path,
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (_token != null && _token!.isNotEmpty)
          'Authorization': 'Bearer $_token',
      };

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Duration? timeout,
  }) async {
    final uri = path.contains('?')
        ? Uri.parse('${Uri.base.origin}$path')
        : _uri(path, query);
    final encoded = body == null ? null : jsonEncode(body);
    late http.Response res;
    try {
      final future = switch (method) {
        'POST' => http.post(uri, headers: _headers, body: encoded),
        'PATCH' => http.patch(uri, headers: _headers, body: encoded),
        'PUT' => http.put(uri, headers: _headers, body: encoded),
        _ => http.get(uri, headers: _headers),
      };
      res = await future.timeout(timeout ?? _timeout);
    } catch (error) {
      throw HubApiException(0, 'unreachable', 'تعذّر الوصول للهب المحلي: $error');
    }
    final text = utf8.decode(res.bodyBytes);
    final decoded = text.isEmpty ? null : _tryJson(text);
    if (res.statusCode >= 200 && res.statusCode < 300) return decoded;
    var code = 'http_${res.statusCode}';
    var message = 'خطأ من الهب المحلي (${res.statusCode})';
    final detail = decoded is Map ? (decoded['detail'] ?? decoded) : null;
    if (detail is Map) {
      code = '${detail['error'] ?? code}';
      message = '${detail['message'] ?? message}';
    } else if (detail is String) {
      code = detail;
    }
    throw HubApiException(res.statusCode, code, message);
  }

  static dynamic _tryJson(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      return text;
    }
  }

  Future<dynamic> get(String path, {Map<String, String>? query, Duration? timeout}) =>
      _send('GET', path, query: query, timeout: timeout);

  Future<dynamic> post(String path, [Object? body]) =>
      _send('POST', path, body: body ?? const {});

  Future<dynamic> patch(String path, Object body) =>
      _send('PATCH', path, body: body);

  Future<dynamic> put(String path, Object body, {Duration? timeout}) =>
      _send('PUT', path, body: body, timeout: timeout);

  Future<dynamic> postJson(String path, Object body, {Duration? timeout}) =>
      _send('POST', path, body: body, timeout: timeout);

  /// Raw upload (image bytes); the response is JSON.
  Future<dynamic> postBytes(
    String path,
    Uint8List bytes, {
    Map<String, String>? query,
    String contentType = 'application/octet-stream',
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final uri = _uri(path, query);
    late http.Response res;
    try {
      res = await http
          .post(
            uri,
            headers: {..._headers, 'Content-Type': contentType},
            body: bytes,
          )
          .timeout(timeout);
    } catch (error) {
      throw HubApiException(0, 'unreachable', 'تعذّر الوصول للهب المحلي: $error');
    }
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return text.isEmpty ? null : _tryJson(text);
    }
    throw HubApiException(
      res.statusCode,
      'http_${res.statusCode}',
      'خطأ من الهب المحلي (${res.statusCode})',
    );
  }

  /// POST JSON and return audio bytes. Null when the hub has no clip.
  Future<Uint8List?> postForBytes(
    String path,
    Object body, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    late http.Response res;
    try {
      res = await http
          .post(_uri(path), headers: _headers, body: jsonEncode(body))
          .timeout(timeout);
    } catch (error) {
      throw HubApiException(0, 'unreachable', 'تعذّر الوصول للهب المحلي: $error');
    }
    if (res.statusCode == 404 || res.statusCode == 503) return null;
    if (res.statusCode >= 400) {
      throw HubApiException(
        res.statusCode,
        'http_${res.statusCode}',
        'خطأ من الهب المحلي (${res.statusCode})',
      );
    }
    final type = res.headers['content-type'] ?? '';
    if (!type.contains('audio') && res.bodyBytes.length < 32) return null;
    return res.bodyBytes;
  }

  /// Raw download; null on 404.
  Future<Uint8List?> getBytes(
    String path, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    late http.Response res;
    try {
      final uri = path.contains('?')
          ? Uri.parse('${Uri.base.origin}$path')
          : _uri(path);
      res = await http.get(uri, headers: _headers).timeout(timeout);
    } catch (error) {
      throw HubApiException(0, 'unreachable', 'تعذّر الوصول للهب المحلي: $error');
    }
    if (res.statusCode == 404) return null;
    if (res.statusCode >= 400) {
      throw HubApiException(
        res.statusCode,
        'http_${res.statusCode}',
        'خطأ من الهب المحلي (${res.statusCode})',
      );
    }
    return res.bodyBytes;
  }

  Future<HubHealth> health() async {
    try {
      final json = await get('/api/health', timeout: const Duration(seconds: 3));
      lastHealth = HubHealth.fromJson(Map<String, dynamic>.from(json as Map));
    } catch (_) {
      lastHealth = const HubHealth.unreachable();
    }
    return lastHealth!;
  }

  Future<Map<String, dynamic>> staffLogin(String username, String password) async {
    final json = await post('/api/auth/staff-login', {
      'username': username,
      'password': password,
    });
    final map = Map<String, dynamic>.from(json as Map);
    await setToken(map['token']?.toString());
    return Map<String, dynamic>.from(map['staff'] as Map);
  }

  Future<Set<String>> permissions() async {
    final json = await get('/api/auth/me');
    final map = Map<String, dynamic>.from(json as Map);
    return {for (final k in (map['permissions'] as List? ?? const [])) '$k'};
  }

  Future<List<Map<String, dynamic>>> list(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) async {
    final json = await get(path, query: query, timeout: timeout);
    return [
      for (final row in (json as List? ?? const []))
        Map<String, dynamic>.from(row as Map),
    ];
  }

  Future<void> patchOrder(String orderId, Map<String, dynamic> patch) =>
      this.patch('/api/orders/$orderId', {'patch': patch});

  /// Mirrors a Supabase write into the hub list right away (best effort).
  Future<void> echoOrder(String orderId, Map<String, dynamic> patch) async {
    try {
      await post('/api/orders/$orderId/echo', {'patch': _jsonSafe(patch)});
    } catch (_) {}
  }

  Future<void> triggerSync() => post('/api/sync/trigger');

  static Map<String, dynamic> _jsonSafe(Map<String, dynamic> map) => {
        for (final e in map.entries)
          e.key: e.value is DateTime
              ? (e.value as DateTime).toUtc().toIso8601String()
              : e.value,
      };
}

/// Polls `/api/health` every 2s in hub mode (null in cloud mode).
final hubHealthProvider = StreamProvider<HubHealth?>((ref) {
  final api = HubApi.instance;
  if (!api.enabled) return Stream.value(null);
  final controller = StreamController<HubHealth?>();
  Timer? timer;
  var disposed = false;
  Future<void> tick() async {
    final h = await api.health();
    if (!disposed) controller.add(h);
  }

  unawaited(tick());
  timer = Timer.periodic(const Duration(seconds: 2), (_) => unawaited(tick()));
  ref.onDispose(() {
    disposed = true;
    timer?.cancel();
    unawaited(controller.close());
  });
  return controller.stream;
});

/// `orders.update(patch).eq('id', orderId)` routed through [gatewayUpdateOrder].
Future<void> updateOrderRow(
  SupabaseClient client,
  String orderId,
  Map<String, dynamic> patch,
) =>
    gatewayUpdateOrder(
      () => client.from('orders').update(patch).eq('id', orderId),
      orderId,
      patch,
    );

/// Supabase order header write with hub fallback.
///
/// Online: unchanged Supabase update (triggers, Fujitsu queue, pushes), then
/// an echo so the hub-served list updates instantly. Hub says the internet is
/// down, or the request fails on the network: the hub stores it and uploads
/// it later in order.
Future<void> gatewayUpdateOrder(
  Future<void> Function() cloudWrite,
  String orderId,
  Map<String, dynamic> patch,
) async {
  final hub = HubApi.instance;
  Future<void> viaHub() async {
    try {
      await hub.patchOrder(orderId, HubApi._jsonSafe(patch));
    } on HubApiException catch (error) {
      // Call sites already surface PostgrestException in a SnackBar.
      throw PostgrestException(message: error.message, code: 'hub_${error.code}');
    }
  }

  if (hub.usable && hub.cloudKnownOffline) return viaHub();
  try {
    await cloudWrite();
  } catch (error) {
    if (hub.usable && looksLikeNetworkError(error)) return viaHub();
    rethrow;
  }
  if (hub.usable) unawaited(hub.echoOrder(orderId, patch));
}
