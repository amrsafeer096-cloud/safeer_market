import 'dart:convert';
import 'dart:typed_data';

import 'package:safeer_market/features/admin/data/magazine_project_store.dart';

/// In-memory [MagazineProjectRepository] (no Supabase / hub in tests).
class MemoryMagazineProjects extends MagazineProjectRepository {
  final rows = <String, Map<String, dynamic>>{};
  final assets = <String, Uint8List>{};
  var saves = 0;
  var _clock = 0;

  DateTime _now() => DateTime(2026, 12, 24, 10).add(Duration(minutes: ++_clock));

  @override
  String get modeLabel => 'ذاكرة الاختبار';

  void seed({
    required String id,
    required String title,
    List<String> programIds = const [],
    List<String> programLabels = const [],
    Map<String, dynamic> state = const {},
    int totalPages = 0,
    int savedPagesCount = 0,
  }) {
    rows[id] = {
      'id': id,
      'title': title,
      'program_ids': programIds,
      'program_labels': programLabels,
      'state_json': jsonDecode(jsonEncode(state)),
      'total_pages': totalPages,
      'saved_pages_count': savedPagesCount,
      'last_active_page_index': 0,
      'created_at': _now().toIso8601String(),
      'updated_at': _now().toIso8601String(),
      'is_deleted': false,
    };
  }

  @override
  Future<List<MagazineProjectSummary>> list() async {
    final live = rows.values.where((r) => r['is_deleted'] != true).toList()
      ..sort((a, b) => '${b['updated_at']}'.compareTo('${a['updated_at']}'));
    return [for (final r in live) MagazineProjectSummary.fromJson(r)];
  }

  @override
  Future<MagazineProject?> load(String id) async {
    final row = rows[id];
    if (row == null || row['is_deleted'] == true) return null;
    return MagazineProject(
      summary: MagazineProjectSummary.fromJson(row),
      state: Map<String, dynamic>.from(
        jsonDecode(jsonEncode(row['state_json'])) as Map,
      ),
    );
  }

  @override
  Future<MagazineProjectSummary> save(MagazineProjectDraft d) async {
    saves++;
    final now = _now().toIso8601String();
    final row = rows[d.id] ??
        {'id': d.id, 'created_at': now, 'created_by': d.actor, 'is_deleted': false};
    row
      ..['title'] = d.title
      ..['program_ids'] = d.programIds
      ..['program_labels'] = d.programLabels
      ..['state_json'] = jsonDecode(jsonEncode(d.state))
      ..['total_pages'] = d.totalPages
      ..['saved_pages_count'] = d.savedPagesCount
      ..['last_active_page_index'] = d.lastActivePageIndex
      ..['updated_by'] = d.actor
      ..['updated_at'] = now;
    rows[d.id] = row;
    return MagazineProjectSummary.fromJson(row);
  }

  @override
  Future<void> rename(String id, String title, {String? actor}) async {
    rows[id]!
      ..['title'] = title
      ..['updated_at'] = _now().toIso8601String();
  }

  @override
  Future<void> softDelete(String id, {String? actor}) async {
    rows[id]!['is_deleted'] = true;
  }

  @override
  Future<String> uploadAsset(
    String projectId,
    String name,
    Uint8List bytes,
    String contentType,
  ) async {
    assets['$projectId/$name'] = bytes;
    return '${MagazineAssetCodec.refPrefix}$projectId/$name';
  }

  @override
  Future<Uint8List?> fetchAsset(String ref) async {
    final parsed = parseMagazineAssetRef(ref);
    if (parsed == null) return null;
    return assets['${parsed.projectId}/${parsed.name}'];
  }
}
