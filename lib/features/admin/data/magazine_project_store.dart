import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';

/// «مشاريع مجلة العروض»: one saved Magazine Studio project (list row).
class MagazineProjectSummary {
  const MagazineProjectSummary({
    required this.id,
    required this.title,
    this.programIds = const [],
    this.programLabels = const [],
    this.totalPages = 0,
    this.savedPagesCount = 0,
    this.lastActivePageIndex = 0,
    this.createdBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory MagazineProjectSummary.fromJson(Map<String, dynamic> json) {
    List<String> strings(Object? raw) => [
          if (raw is List)
            for (final v in raw)
              if ('${v ?? ''}'.trim().isNotEmpty) '$v'.trim(),
        ];
    int int_(Object? raw) => int.tryParse('${raw ?? ''}') ?? 0;
    return MagazineProjectSummary(
      id: '${json['id']}',
      title: '${json['title'] ?? ''}'.trim().isEmpty
          ? 'مجلة عروض'
          : '${json['title']}'.trim(),
      programIds: strings(json['program_ids']),
      programLabels: strings(json['program_labels']),
      totalPages: int_(json['total_pages']),
      savedPagesCount: int_(json['saved_pages_count']),
      lastActivePageIndex: int_(json['last_active_page_index']),
      createdBy: json['created_by']?.toString(),
      updatedBy: json['updated_by']?.toString(),
      createdAt: DateTime.tryParse('${json['created_at'] ?? ''}')?.toLocal(),
      updatedAt: DateTime.tryParse('${json['updated_at'] ?? ''}')?.toLocal(),
    );
  }

  final String id;
  final String title;

  /// Selected promotion programs, in magazine order.
  final List<String> programIds;

  /// «#1716 — عروض اللحوم» per program, same order as [programIds].
  final List<String> programLabels;
  final int totalPages;
  final int savedPagesCount;
  final int lastActivePageIndex;
  final String? createdBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;
}

class MagazineProject {
  const MagazineProject({required this.summary, required this.state});

  final MagazineProjectSummary summary;

  /// Serialized studio state; images are `asset:<project>/<file>` refs.
  final Map<String, dynamic> state;
}

/// What the studio writes on «حفظ المشروع» / auto-save.
class MagazineProjectDraft {
  const MagazineProjectDraft({
    required this.id,
    required this.title,
    required this.state,
    this.programIds = const [],
    this.programLabels = const [],
    this.totalPages = 0,
    this.savedPagesCount = 0,
    this.lastActivePageIndex = 0,
    this.actor,
    this.isNew = false,
  });

  final String id;
  final String title;
  final Map<String, dynamic> state;
  final List<String> programIds;
  final List<String> programLabels;
  final int totalPages;
  final int savedPagesCount;
  final int lastActivePageIndex;

  /// Active staff name (created_by / updated_by).
  final String? actor;
  final bool isNew;
}

/// Random v4 UUID (project ids are created client-side so images can be
/// uploaded under the project before its first save).
String newMagazineProjectId() {
  final rnd = math.Random.secure();
  final b = List<int>.generate(16, (_) => rnd.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String hex(int from, int to) => [
        for (var i = from; i < to; i++) b[i].toRadixString(16).padLeft(2, '0'),
      ].join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// Storage for magazine projects: the Local Hub (SQLite + outbox) when the
/// dashboard runs from the hub, otherwise Supabase.
abstract class MagazineProjectRepository {
  /// Tests inject an in-memory store here.
  static MagazineProjectRepository? debugOverride;

  static MagazineProjectRepository get active {
    final override = debugOverride;
    if (override != null) return override;
    final cloud = SupabaseMagazineProjectRepository();
    if (HubApi.instance.usable) return HubMagazineProjectRepository(cloud);
    return cloud;
  }

  /// «الهب المحلي» / «السحابة» for the save status tooltip.
  String get modeLabel;

  Future<List<MagazineProjectSummary>> list();
  Future<MagazineProject?> load(String id);
  Future<MagazineProjectSummary> save(MagazineProjectDraft draft);
  Future<void> rename(String id, String title, {String? actor});
  Future<void> softDelete(String id, {String? actor});

  /// Stores [bytes] as `<projectId>/<name>`; returns `asset:<projectId>/<name>`.
  Future<String> uploadAsset(
    String projectId,
    String name,
    Uint8List bytes,
    String contentType,
  );

  /// Bytes of an `asset:` reference, or null when it cannot be found.
  Future<Uint8List?> fetchAsset(String ref);

  /// «نسخ كمشروع جديد»: same state under a new id (images are shared refs).
  Future<MagazineProjectSummary> duplicate(String id, {String? actor}) async {
    final project = await load(id);
    if (project == null) throw StateError('المشروع غير موجود');
    final s = project.summary;
    return save(MagazineProjectDraft(
      id: newMagazineProjectId(),
      title: 'نسخة من ${s.title}',
      state: project.state,
      programIds: s.programIds,
      programLabels: s.programLabels,
      totalPages: s.totalPages,
      savedPagesCount: s.savedPagesCount,
      lastActivePageIndex: s.lastActivePageIndex,
      actor: actor,
      isNew: true,
    ));
  }
}

({String projectId, String name})? parseMagazineAssetRef(String ref) {
  if (!ref.startsWith(MagazineAssetCodec.refPrefix)) return null;
  final rest = ref.substring(MagazineAssetCodec.refPrefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0 || slash == rest.length - 1) return null;
  return (projectId: rest.substring(0, slash), name: rest.substring(slash + 1));
}

class SupabaseMagazineProjectRepository extends MagazineProjectRepository {
  SupabaseMagazineProjectRepository([SupabaseClient? client])
      : _clientOverride = client;

  static const table = 'magazine_projects';
  static const bucket = 'magazines';
  static const folder = 'magazine_assets';
  static const _listColumns =
      'id, title, program_ids, program_labels, total_pages, saved_pages_count, '
      'last_active_page_index, created_by, updated_by, created_at, updated_at';

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? Supabase.instance.client;

  @override
  String get modeLabel => 'السحابة';

  @override
  Future<List<MagazineProjectSummary>> list() async {
    final rows = await _client
        .from(table)
        .select(_listColumns)
        .eq('is_deleted', false)
        .order('updated_at', ascending: false)
        .limit(200);
    return [
      for (final row in List<Map<String, dynamic>>.from(rows as List))
        MagazineProjectSummary.fromJson(row),
    ];
  }

  @override
  Future<MagazineProject?> load(String id) async {
    final row = await _client
        .from(table)
        .select('*')
        .eq('id', id)
        .eq('is_deleted', false)
        .maybeSingle();
    if (row == null) return null;
    final state = row['state_json'];
    return MagazineProject(
      summary: MagazineProjectSummary.fromJson(row),
      state: state is Map ? Map<String, dynamic>.from(state) : {},
    );
  }

  @override
  Future<MagazineProjectSummary> save(MagazineProjectDraft d) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final row = <String, dynamic>{
      'id': d.id,
      'title': d.title.trim().isEmpty ? 'مجلة عروض' : d.title.trim(),
      'program_ids': d.programIds,
      'program_labels': d.programLabels,
      'state_json': d.state,
      'total_pages': d.totalPages,
      'saved_pages_count': d.savedPagesCount,
      'last_active_page_index': d.lastActivePageIndex,
      'updated_by': d.actor,
      'updated_at': now,
      if (d.isNew) 'created_by': d.actor,
      if (d.isNew) 'created_at': now,
    };
    final saved = await _client
        .from(table)
        .upsert(row, onConflict: 'id')
        .select(_listColumns)
        .single();
    return MagazineProjectSummary.fromJson(saved);
  }

  @override
  Future<void> rename(String id, String title, {String? actor}) async {
    await _client.from(table).update({
      'title': title.trim(),
      'updated_by': actor,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id);
  }

  @override
  Future<void> softDelete(String id, {String? actor}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _client.from(table).update({
      'is_deleted': true,
      'deleted_at': now,
      'updated_at': now,
      if (actor != null) 'updated_by': actor,
    }).eq('id', id);
  }

  @override
  Future<String> uploadAsset(
    String projectId,
    String name,
    Uint8List bytes,
    String contentType,
  ) async {
    await _client.storage.from(bucket).uploadBinary(
          '$folder/$projectId/$name',
          bytes,
          fileOptions: FileOptions(upsert: true, contentType: contentType),
        );
    return '${MagazineAssetCodec.refPrefix}$projectId/$name';
  }

  @override
  Future<Uint8List?> fetchAsset(String ref) async {
    final parsed = parseMagazineAssetRef(ref);
    if (parsed == null) return null;
    try {
      return await _client.storage
          .from(bucket)
          .download('$folder/${parsed.projectId}/${parsed.name}');
    } on StorageException catch (e) {
      debugPrint('magazine asset $ref: $e');
      return null;
    }
  }
}

/// Local Hub (`/api/magazine/*`); falls back to Supabase when the hub
/// itself cannot be reached.
class HubMagazineProjectRepository extends MagazineProjectRepository {
  HubMagazineProjectRepository(this._cloud);

  final SupabaseMagazineProjectRepository _cloud;
  HubApi get _hub => HubApi.instance;

  @override
  String get modeLabel => 'الهب المحلي';

  Future<T> _orCloud<T>(
    Future<T> Function() viaHub,
    Future<T> Function() viaCloud,
  ) async {
    try {
      return await viaHub();
    } on HubApiException catch (e) {
      if (!e.isUnreachable) rethrow;
      return viaCloud();
    }
  }

  Map<String, dynamic> _body(MagazineProjectDraft d) => {
        'id': d.id,
        'title': d.title,
        'program_ids': d.programIds,
        'program_labels': d.programLabels,
        'state_json': d.state,
        'total_pages': d.totalPages,
        'saved_pages_count': d.savedPagesCount,
        'last_active_page_index': d.lastActivePageIndex,
        'updated_by': d.actor,
        if (d.isNew) 'created_by': d.actor,
      };

  @override
  Future<List<MagazineProjectSummary>> list() => _orCloud(
        () async => [
          for (final row in await _hub.list(
            '/api/magazine/projects',
            timeout: const Duration(seconds: 15),
          ))
            MagazineProjectSummary.fromJson(row),
        ],
        _cloud.list,
      );

  @override
  Future<MagazineProject?> load(String id) => _orCloud(
        () async {
          try {
            final json = await _hub.get(
              '/api/magazine/projects/$id',
              timeout: const Duration(seconds: 20),
            );
            final map = Map<String, dynamic>.from(json as Map);
            final state = map['state_json'];
            return MagazineProject(
              summary: MagazineProjectSummary.fromJson(map),
              state: state is Map ? Map<String, dynamic>.from(state) : {},
            );
          } on HubApiException catch (e) {
            if (e.status == 404) return null;
            rethrow;
          }
        },
        () => _cloud.load(id),
      );

  @override
  Future<MagazineProjectSummary> save(MagazineProjectDraft d) => _orCloud(
        () async => MagazineProjectSummary.fromJson(Map<String, dynamic>.from(
          await _hub.put(
            '/api/magazine/projects/${d.id}',
            _body(d),
            timeout: const Duration(seconds: 30),
          ) as Map,
        )),
        () => _cloud.save(d),
      );

  @override
  Future<void> rename(String id, String title, {String? actor}) => _orCloud(
        () async {
          await _hub.put('/api/magazine/projects/$id', {
            'title': title.trim(),
            'updated_by': actor,
          });
        },
        () => _cloud.rename(id, title, actor: actor),
      );

  @override
  Future<void> softDelete(String id, {String? actor}) => _orCloud(
        () async {
          await _hub.patch('/api/magazine/projects/$id/soft-delete', const {});
        },
        () => _cloud.softDelete(id, actor: actor),
      );

  @override
  Future<String> uploadAsset(
    String projectId,
    String name,
    Uint8List bytes,
    String contentType,
  ) =>
      _orCloud(
        () async {
          final json = await _hub.postBytes(
            '/api/magazine/assets/upload',
            bytes,
            query: {'project_id': projectId, 'name': name},
            contentType: contentType,
          );
          final ref = json is Map ? json['ref']?.toString() : null;
          return ref ?? '${MagazineAssetCodec.refPrefix}$projectId/$name';
        },
        () => _cloud.uploadAsset(projectId, name, bytes, contentType),
      );

  @override
  Future<Uint8List?> fetchAsset(String ref) async {
    final parsed = parseMagazineAssetRef(ref);
    if (parsed == null) return null;
    try {
      final bytes = await _hub.getBytes(
        '/api/magazine/assets/${parsed.projectId}/${parsed.name}',
      );
      if (bytes != null && bytes.isNotEmpty) return bytes;
    } on HubApiException catch (e) {
      debugPrint('hub magazine asset $ref: $e');
    }
    try {
      return await _cloud.fetchAsset(ref);
    } catch (_) {
      return null;
    }
  }
}

/// Moves image bytes out of the project JSON and back.
///
/// Every studio model writes images as `…B64` keys (`customImagesB64`,
/// `backgroundB64`, `imageB64`, …). On save those strings become
/// `asset:<project>/<hash>.<ext>` (uploaded once, deduped by content hash);
/// on open they are downloaded and turned back into base64 so the models
/// decode them unchanged. If an upload fails the image stays inline.
class MagazineAssetCodec {
  MagazineAssetCodec(this.repository);

  static const refPrefix = 'asset:';

  /// Images larger than this are re-encoded before upload.
  static const _maxUploadBytes = 2500 * 1024;
  static const _maxUploadSide = 2400;

  final MagazineProjectRepository repository;

  /// base64 → asset ref, shared across saves of one studio session.
  final Map<String, String> _refs = {};
  final Map<String, String> _b64ByRef = {};

  /// Images that failed to upload in the last [externalize] (kept inline).
  int inlineFallbacks = 0;

  static bool _isImageKey(String key) => key.endsWith('B64');

  /// Returns a copy of [json] with every image replaced by an asset ref.
  Future<Map<String, dynamic>> externalize(
    Map<String, dynamic> json,
    String projectId,
  ) async {
    inlineFallbacks = 0;
    final pending = <String, Future<String>>{};
    Future<String> refFor(String b64) {
      if (b64.startsWith(refPrefix)) return Future.value(b64);
      final known = _refs[b64];
      if (known != null) return Future.value(known);
      return pending[b64] ??= _upload(b64, projectId);
    }

    final resolved = <String, String>{};
    void collect(Object? node) {
      if (node is Map) {
        for (final entry in node.entries) {
          final value = entry.value;
          if (_isImageKey('${entry.key}')) {
            if (value is String && value.isNotEmpty) unawaited(refFor(value));
            if (value is List) {
              for (final v in value) {
                if (v is String && v.isNotEmpty) unawaited(refFor(v));
              }
            }
          } else {
            collect(value);
          }
        }
      } else if (node is List) {
        for (final v in node) {
          collect(v);
        }
      }
    }

    collect(json);
    for (final entry in pending.entries) {
      resolved[entry.key] = await entry.value;
    }

    Object? rewrite(Object? node) {
      if (node is Map) {
        return <String, dynamic>{
          for (final entry in node.entries)
            '${entry.key}': _isImageKey('${entry.key}')
                ? _swap(entry.value, resolved)
                : rewrite(entry.value),
        };
      }
      if (node is List) return [for (final v in node) rewrite(v)];
      return node;
    }

    return rewrite(json)! as Map<String, dynamic>;
  }

  Object? _swap(Object? value, Map<String, String> resolved) {
    String one(String v) => resolved[v] ?? _refs[v] ?? v;
    if (value is String) return value.isEmpty ? value : one(value);
    if (value is List) {
      return [for (final v in value) v is String && v.isNotEmpty ? one(v) : v];
    }
    return value;
  }

  Future<String> _upload(String b64, String projectId) async {
    try {
      final raw = base64Decode(_stripDataUrl(b64));
      final bytes = _optimize(raw);
      final ext = _extension(bytes);
      final name = '${_hash(bytes)}.$ext';
      final ref = await repository.uploadAsset(
        projectId,
        name,
        bytes,
        ext == 'jpg' ? 'image/jpeg' : 'image/$ext',
      );
      _refs[b64] = ref;
      _b64ByRef[ref] = b64;
      return ref;
    } catch (e) {
      debugPrint('magazine asset upload failed, kept inline: $e');
      inlineFallbacks++;
      return b64;
    }
  }

  /// Returns a copy of [json] with every asset ref downloaded as base64.
  /// Missing images are dropped (the card falls back to the app photo).
  Future<Map<String, dynamic>> hydrate(Map<String, dynamic> json) async {
    final refs = <String>{};
    void collect(Object? node) {
      if (node is Map) {
        for (final entry in node.entries) {
          final value = entry.value;
          if (_isImageKey('${entry.key}')) {
            if (value is String && value.startsWith(refPrefix)) refs.add(value);
            if (value is List) {
              for (final v in value) {
                if (v is String && v.startsWith(refPrefix)) refs.add(v);
              }
            }
          } else {
            collect(value);
          }
        }
      } else if (node is List) {
        for (final v in node) {
          collect(v);
        }
      }
    }

    collect(json);
    final loaded = <String, String?>{};
    final queue = [...refs];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final ref = queue.removeLast();
        final cached = _b64ByRef[ref];
        if (cached != null) {
          loaded[ref] = cached;
          continue;
        }
        Uint8List? bytes;
        try {
          bytes = await repository.fetchAsset(ref);
        } catch (e) {
          debugPrint('magazine asset $ref: $e');
        }
        if (bytes == null || bytes.isEmpty) {
          loaded[ref] = null;
          continue;
        }
        final b64 = base64Encode(bytes);
        loaded[ref] = b64;
        _refs[b64] = ref;
        _b64ByRef[ref] = b64;
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);

    Object? rewrite(Object? node) {
      if (node is Map) {
        final out = <String, dynamic>{};
        for (final entry in node.entries) {
          final key = '${entry.key}';
          final value = entry.value;
          if (!_isImageKey(key)) {
            out[key] = rewrite(value);
          } else if (value is String && value.startsWith(refPrefix)) {
            final b64 = loaded[value];
            if (b64 != null) out[key] = b64;
          } else if (value is List) {
            out[key] = [
              for (final v in value)
                if (v is String && v.startsWith(refPrefix))
                  if (loaded[v] case final b64?) b64 else null
                else
                  v,
            ].whereType<Object>().toList();
          } else {
            out[key] = value;
          }
        }
        return out;
      }
      if (node is List) return [for (final v in node) rewrite(v)];
      return node;
    }

    return rewrite(json)! as Map<String, dynamic>;
  }

  static String _stripDataUrl(String s) {
    final comma = s.startsWith('data:') ? s.indexOf(',') : -1;
    return comma >= 0 ? s.substring(comma + 1) : s;
  }

  static String _extension(Uint8List b) {
    if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50) return 'png';
    if (b.length > 2 && b[0] == 0xFF && b[1] == 0xD8) return 'jpg';
    if (b.length > 11 && b[0] == 0x52 && b[8] == 0x57) return 'webp';
    if (b.length > 3 && b[0] == 0x47 && b[1] == 0x49) return 'gif';
    return 'png';
  }

  /// Oversized photos → ≤2400px (still sharp at A4 print size); PNG keeps
  /// transparency, everything else becomes JPEG 90.
  static Uint8List _optimize(Uint8List raw) {
    if (raw.length <= _maxUploadBytes) return raw;
    try {
      final decoded = img.decodeImage(raw);
      if (decoded == null) return raw;
      var image = decoded;
      final side = math.max(image.width, image.height);
      if (side > _maxUploadSide) {
        image = image.width >= image.height
            ? img.copyResize(image, width: _maxUploadSide)
            : img.copyResize(image, height: _maxUploadSide);
      }
      final hasAlpha = image.hasAlpha && _extension(raw) == 'png';
      final out = hasAlpha
          ? img.encodePng(image, level: 6)
          : img.encodeJpg(image, quality: 90);
      return out.length < raw.length ? Uint8List.fromList(out) : raw;
    } catch (_) {
      return raw;
    }
  }

  /// Two FNV-1a 32-bit passes + length: stable file names, so the same image
  /// is uploaded once per project.
  static String _hash(Uint8List b) {
    // x * 0x01000193 split as (x << 24) + x * 0x193 so web doubles stay exact.
    int mul(int x) => (((x << 24) & 0xffffffff) + x * 0x193) & 0xffffffff;
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193 ^ b.length;
    for (var i = 0; i < b.length; i++) {
      h1 = mul(h1 ^ b[i]);
      h2 = (mul(h2 ^ b[b.length - 1 - i]) + i) & 0xffffffff;
    }
    String hex(int v) => v.toRadixString(16).padLeft(8, '0');
    return '${hex(h1)}${hex(h2)}${b.length.toRadixString(16)}';
  }
}
