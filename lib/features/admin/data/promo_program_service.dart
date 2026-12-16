import 'package:supabase_flutter/supabase_flutter.dart';

import '../../home/data/models/product_model.dart';
import '../../home/domain/entities/product.dart';
import '../domain/product_search_filter.dart';

/// Phase-1 ترويج صنف program API (Supabase → local Fujitsu bridge).
class PromoProgramService {
  PromoProgramService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  static const promTypeItem = 3;

  Future<int?> previewNextPromId() async {
    try {
      final row = await _client
          .from('app_settings')
          .select('value')
          .eq('key', 'fujitsu_promo_meta')
          .maybeSingle();
      final value = row?['value'];
      if (value is Map && value['next_prom_id'] != null) {
        return int.tryParse('${value['next_prom_id']}');
      }
    } catch (_) {}
    return null;
  }

  static const _searchColumns =
      'id, barcode, name, price, discount_price, unit, category, '
      'category_id, stock_quantity, is_active, image_url, is_weight_based, '
      'pieces, pos_item_ean, last_cost';

  /// Network fallback when the local catalog snapshot is not ready.
  /// Token matching matches «تلقي الطلبات» (normalized Arabic, any order)
  /// and also the Fujitsu item code.
  Future<List<Product>> searchProducts({
    required String query,
    ProductSearchFilterMode stock = ProductSearchFilterMode.inStock,
    bool offersOnly = false,
    String unitFilter = 'الكل',
    List<String> categories = const [],
    bool allowEmptyQuery = false,
    int limit = 500,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty && categories.isEmpty && !allowEmptyQuery) {
      return const [];
    }
    final words =
        trimmed.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
    var filter = _client.from('products').select(_searchColumns);
    filter = switch (stock) {
      ProductSearchFilterMode.inStock =>
        filter.eq('is_active', true).gt('stock_quantity', 0),
      ProductSearchFilterMode.outOfStock => filter.lte('stock_quantity', 0),
      ProductSearchFilterMode.allItems ||
      ProductSearchFilterMode.offers =>
        filter,
    };
    if (offersOnly || stock == ProductSearchFilterMode.offers) {
      filter = filter.not('discount_price', 'is', null).gt('discount_price', 0);
    }
    if (categories.isNotEmpty) {
      filter = filter.inFilter('category', categories);
    }
    if (words.isNotEmpty) {
      if (RegExp(r'^\d{4,}$').hasMatch(trimmed)) {
        final code = trimmed.replaceAll(',', '');
        filter = filter.or(
          'barcode.ilike.$code*,name.ilike.*$code*,pos_item_ean.ilike.*$code*',
        );
      } else {
        for (final word in words) {
          final escaped = word.replaceAll(',', ' ').replaceAll('%', '');
          filter = filter.or(
            'name.ilike.*$escaped*,barcode.ilike.*$escaped*,'
            'pos_item_ean.ilike.*$escaped*',
          );
        }
      }
    }
    final rows = List<Map<String, dynamic>>.from(
      await filter.order('name').limit(limit),
    );
    final products = [for (final row in rows) ProductModel.fromJson(row)];
    return [
      for (final product in products)
        if (_matchesUnit(product, unitFilter) &&
            _matchesTokens(product, words, trimmed))
          product,
    ];
  }

  bool _matchesTokens(Product product, List<String> words, String trimmed) {
    if (words.isEmpty) return true;
    final name = product.name;
    final barcode = product.barcode ?? '';
    final ean = product.posItemEan ?? '';
    if (RegExp(r'^\d{4,}$').hasMatch(trimmed)) {
      return barcode.startsWith(trimmed) ||
          ean.startsWith(trimmed) ||
          arabicSearchContains(name, trimmed) ||
          arabicSearchContains(barcode, trimmed) ||
          arabicSearchContains(ean, trimmed);
    }
    return words.every(
      (word) =>
          arabicSearchContains(name, word) ||
          arabicSearchContains(barcode, word) ||
          arabicSearchContains(ean, word),
    );
  }

  bool _matchesUnit(Product product, String filter) {
    switch (filter) {
      case 'قطعة':
        return product.isPieceUnit;
      case 'علبة':
        return product.isBoxUnit;
      case 'وزن':
        return product.isWeightBased;
      default:
        return true;
    }
  }

  Future<String> saveDraft({
    required String description,
    required DateTime startAt,
    required DateTime endAt,
    required List<PromoProgramLine> items,
  }) async {
    if (description.trim().isEmpty) {
      throw StateError('وصف البرنامج مطلوب');
    }
    if (items.isEmpty) {
      throw StateError('أضف صنفاً واحداً على الأقل');
    }
    if (!endAt.isAfter(startAt)) {
      throw StateError('تاريخ النهاية يجب أن يكون بعد تاريخ البدء');
    }
    for (final line in items) {
      if (line.offerPrice <= 0 || line.offerPrice >= line.retailPrice) {
        throw StateError(
          'سعر العرض غير صالح للصنف ${line.barcode}',
        );
      }
    }

    final userId = _client.auth.currentUser?.id;
    final inserted = await _client
        .from('promo_programs')
        .insert({
          'prom_type': promTypeItem,
          'description': description.trim(),
          'start_at': startAt.toUtc().toIso8601String(),
          'end_at': endAt.toUtc().toIso8601String(),
          'status': 'draft',
          if (userId != null) 'created_by': userId,
        })
        .select('id')
        .single();

    final programId = '${inserted['id']}';
    final payload = [
      for (var i = 0; i < items.length; i++)
        {
          'program_id': programId,
          'line_no': i + 1,
          'barcode': items[i].barcode,
          'item_ean': items[i].itemEan,
          'name': items[i].name,
          'unit_code': items[i].unitCode,
          'department': items[i].department,
          'retail_price': items[i].retailPrice,
          'offer_price': items[i].offerPrice,
          'previous_offer_price': items[i].previousOfferPrice,
          'cost_price': items[i].costPrice,
          'pieces': items[i].pieces,
        },
    ];
    await _client.from('promo_program_items').insert(payload);
    await _client.rpc(
      'enqueue_fujitsu_promo',
      params: {'p_program_id': programId, 'p_action': 'create'},
    );
    return programId;
  }

  Future<void> enqueueApprove(String programId) async {
    await _client.rpc(
      'enqueue_fujitsu_promo',
      params: {'p_program_id': programId, 'p_action': 'approve'},
    );
  }

  Future<Map<String, dynamic>?> getProgram(String id) async {
    return await _client
        .from('promo_programs')
        .select('*, promo_program_items(*)')
        .eq('id', id)
        .maybeSingle();
  }

  Future<List<Map<String, dynamic>>> listPrograms({int limit = 40}) async {
    final rows = await _client
        .from('promo_programs')
        .select(
          'id, description, start_at, end_at, status, fujitsu_prom_id, '
          'created_at, approved_at, last_error',
        )
        .order('created_at', ascending: false)
        .limit(limit);
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Active/approved/draft programs with barcodes for Product Management filter.
  Future<List<PromoProgramFilterOption>> listProgramsForMagazineFilter({
    int limit = 100,
  }) async {
    final rows = await _client
        .from('promo_programs')
        .select(
          'id, description, status, fujitsu_prom_id, '
          'promo_program_items(barcode)',
        )
        .inFilter('status', const ['approved', 'saved_fujitsu', 'draft'])
        .order('created_at', ascending: false)
        .limit(limit);

    final out = <PromoProgramFilterOption>[];
    for (final row in List<Map<String, dynamic>>.from(rows)) {
      final items = row['promo_program_items'];
      final barcodes = <String>{};
      if (items is List) {
        for (final item in items) {
          if (item is! Map) continue;
          final barcode = '${item['barcode'] ?? ''}'.trim();
          if (barcode.isNotEmpty) barcodes.add(barcode);
        }
      }
      out.add(PromoProgramFilterOption(
        id: '${row['id']}',
        description: '${row['description'] ?? ''}'.trim(),
        status: '${row['status'] ?? ''}',
        fujitsuPromId: int.tryParse('${row['fujitsu_prom_id'] ?? ''}'),
        barcodes: barcodes,
      ));
    }
    return out;
  }

  /// Poll until Fujitsu create finishes (or timeout / failed).
  Future<Map<String, dynamic>> waitForFujitsuSave(
    String programId, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final row = await getProgram(programId);
      if (row == null) {
        throw StateError('البرنامج غير موجود');
      }
      final status = '${row['status']}';
      if (status == 'saved_fujitsu' || status == 'approved') {
        return row;
      }
      if (status == 'failed') {
        throw StateError(
          row['last_error']?.toString() ?? 'فشل الحفظ في فوجيتسو',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }
    throw StateError(
      'انتهت مهلة انتظار جسر فوجيتسو — تأكد أن sync_promos_to_fujitsu.py يعمل',
    );
  }

  Future<Map<String, dynamic>> waitForApprove(
    String programId, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final row = await getProgram(programId);
      if (row == null) throw StateError('البرنامج غير موجود');
      final status = '${row['status']}';
      if (status == 'approved') return row;
      if (status == 'failed') {
        throw StateError(
          row['last_error']?.toString() ?? 'فشل الاعتماد في فوجيتسو',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }
    throw StateError(
      'انتهت مهلة انتظار الاعتماد — تأكد أن sync_promos_to_fujitsu.py يعمل',
    );
  }
}

/// Compact program row for the Product Management multi-select filter.
class PromoProgramFilterOption {
  const PromoProgramFilterOption({
    required this.id,
    required this.description,
    required this.status,
    required this.fujitsuPromId,
    required this.barcodes,
  });

  final String id;
  final String description;
  final String status;
  final int? fujitsuPromId;
  final Set<String> barcodes;

  int get itemCount => barcodes.length;

  String get label {
    final no = fujitsuPromId;
    final desc = description.isEmpty ? 'برنامج ترويج' : description;
    if (no != null) return '#$no - $desc';
    return desc;
  }
}

class PromoProgramLine {
  PromoProgramLine({
    required this.barcode,
    required this.name,
    required this.retailPrice,
    required this.offerPrice,
    this.itemEan,
    this.unitCode,
    this.department,
    this.previousOfferPrice,
    this.costPrice,
    this.pieces = 1,
    this.productId,
    this.lastCost,
    this.stock = 0,
    this.unit = 'قطعة',
  });

  final String barcode;
  final String name;
  final String? itemEan;
  final int? unitCode;
  final int? department;
  final double retailPrice;
  double offerPrice;
  final double? previousOfferPrice;
  final double? costPrice;
  final int pieces;
  final String? productId;
  final double? lastCost;
  final int stock;
  final String unit;

  /// Offer the user already confirmed while it is below [lastCost].
  double? acceptedBelowCostOffer;

  bool get isBelowCost =>
      lastCost != null && lastCost! > 0 && offerPrice < lastCost!;

  double get discountPercent =>
      retailPrice <= 0 ? 0 : ((retailPrice - offerPrice) / retailPrice) * 100;

  bool get offerInvalid =>
      offerPrice <= 0 || offerPrice >= retailPrice;
}
