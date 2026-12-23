import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../../../core/utils/keyboard_layout_converter.dart';
import '../../home/data/models/product_model.dart';
import '../../home/domain/entities/product.dart';
import '../domain/product_search_filter.dart';

/// «بحث بسعر البيع»: retail prices within a cent count as equal.
const promoPriceTolerance = 0.01;

bool matchesExactPrice(double price, double? target) =>
    target == null || (price - target).abs() < promoPriceTolerance;

/// Arabic-Indic / Persian digits → ASCII («٦٢٢٣» → «6223»).
String latinDigits(String raw) {
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (final ch in raw.split('')) {
    final a = arabic.indexOf(ch);
    final p = persian.indexOf(ch);
    buffer.write(a >= 0 ? '$a' : (p >= 0 ? '$p' : ch));
  }
  return buffer.toString();
}

/// A barcode / item-code search («6223» or «٦٢٢٣», 3+ digits); null for names.
String? productCodeQuery(String raw) {
  final text = latinDigits(raw).trim();
  return RegExp(r'^\d{3,}$').hasMatch(text) ? text : null;
}

/// «١٥٫٥» / «15,5» / « 15.50 » → 15.5; null when not a positive number.
double? parseSellingPrice(String raw) {
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (final ch in raw.trim().split('')) {
    final a = arabic.indexOf(ch);
    final p = persian.indexOf(ch);
    if (a >= 0) {
      buffer.write(a);
    } else if (p >= 0) {
      buffer.write(p);
    } else if (ch == '٫' || ch == ',') {
      buffer.write('.');
    } else {
      buffer.write(ch);
    }
  }
  final value = double.tryParse(buffer.toString());
  return value == null || value <= 0 ? null : value;
}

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
    double? exactPrice,
    int? supplierNo,
    int limit = 500,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty &&
        categories.isEmpty &&
        !allowEmptyQuery &&
        exactPrice == null &&
        supplierNo == null) {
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
    if (exactPrice != null) {
      filter = filter
          .gt('price', exactPrice - promoPriceTolerance)
          .lt('price', exactPrice + promoPriceTolerance);
    }
    if (supplierNo != null) {
      filter = filter.contains('supplier_nos', [supplierNo]);
    }
    if (words.isNotEmpty) {
      if (RegExp(r'^\d{4,}$').hasMatch(trimmed)) {
        final code = trimmed.replaceAll(',', '');
        filter = filter.or(
          'barcode.ilike.$code*,name.ilike.*$code*,pos_item_ean.ilike.*$code*',
        );
      } else {
        String clean(String v) =>
            v.replaceAll(RegExp(r'[,()]'), ' ').replaceAll('%', '');
        for (final word in words) {
          final escaped = clean(word);
          final alt = keyboardLayoutAlternate(word);
          final altEscaped = alt == null ? '' : clean(alt).trim();
          filter = filter.or(
            'name.ilike.*$escaped*,barcode.ilike.*$escaped*,'
            'pos_item_ean.ilike.*$escaped*'
            '${altEscaped.isEmpty ? '' : ',name.ilike.*$altEscaped*'}',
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
            matchesExactPrice(product.price, exactPrice) &&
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

  /// «المورد» picker: every Fujitsu supplier with its item count (Local Hub
  /// first in hub mode, else the `promo_supplier_options` RPC). [refresh]
  /// makes the hub re-pull `app_suppliers` from the cloud first.
  Future<List<PromoSupplierOption>> listSuppliers({bool refresh = false}) async {
    final hub = HubApi.instance;
    if (hub.usable) {
      try {
        final rows = await hub.list(
          '/api/suppliers',
          query: refresh ? {'refresh': '1'} : null,
        );
        if (rows.isNotEmpty || hub.cloudKnownOffline) {
          return [for (final row in rows) PromoSupplierOption.fromJson(row)];
        }
      } catch (_) {
        if (hub.cloudKnownOffline) rethrow;
      }
    }
    final rows = await _client.rpc('promo_supplier_options');
    return [
      for (final row in (rows as List? ?? const []))
        if (row is Map)
          PromoSupplierOption.fromJson(Map<String, dynamic>.from(row)),
    ];
  }

  /// Every barcode linked to [supplierNo] (used to filter the local
  /// catalog snapshot). Local Hub first in hub mode, else Supabase.
  Future<Set<String>> fetchSupplierBarcodes(int supplierNo) async {
    final hub = HubApi.instance;
    if (hub.usable) {
      try {
        final rows = await hub.get(
          '/api/products/by-supplier',
          query: {'supplier': '$supplierNo'},
        );
        final out = {
          for (final b in (rows as List? ?? const [])) '$b'.trim(),
        }..remove('');
        if (out.isNotEmpty || hub.cloudKnownOffline) return out;
      } catch (_) {
        if (hub.cloudKnownOffline) rethrow;
      }
    }
    final out = <String>{};
    const page = 1000;
    for (var from = 0; from < 50000; from += page) {
      final rows = List<Map<String, dynamic>>.from(
        await _client
            .from('products')
            .select('barcode')
            .contains('supplier_nos', [supplierNo])
            .order('barcode')
            .range(from, from + page - 1),
      );
      for (final row in rows) {
        final barcode = '${row['barcode'] ?? ''}'.trim();
        if (barcode.isNotEmpty) out.add(barcode);
      }
      if (rows.length < page) break;
    }
    return out;
  }

  /// Statuses whose editor state may still be overwritten by «حفظ».
  static const editableStatuses = {'draft', 'failed'};

  /// «حفظ» — stores the whole editor as a مسودة (0+ items, any pages) in
  /// `draft_payload`. Never queues anything for Fujitsu. Updates [programId]
  /// in place when given, so repeated saves keep one row.
  Future<String> saveDraft({
    String? programId,
    required String description,
    required DateTime startAt,
    required DateTime endAt,
    required List<PromoProgramLine> items,
    required int pageCount,
    required Map<int, String> pageNotes,
    Map<int, String> pageNames = const {},
    String? editedBy,
  }) async {
    if (!endAt.isAfter(startAt)) {
      throw StateError('تاريخ النهاية يجب أن يكون بعد تاريخ البدء');
    }
    final notes = PromoProgramPages.notesToJson(pageNotes);
    final names = PromoProgramPages.notesToJson(pageNames);
    final header = <String, dynamic>{
      'prom_type': promTypeItem,
      'description': description.trim(),
      'start_at': startAt.toUtc().toIso8601String(),
      'end_at': endAt.toUtc().toIso8601String(),
      'status': 'draft',
      'page_count': pageCount < 1 ? 1 : pageCount,
      'page_notes': notes,
      'page_names': names,
      'draft_payload': {
        'v': 1,
        'page_count': pageCount < 1 ? 1 : pageCount,
        'page_notes': notes,
        'page_names': names,
        'items': [for (final line in items) line.toDraftJson()],
      },
      'updated_at': DateTime.now().toUtc().toIso8601String(),
      if (editedBy != null && editedBy.trim().isNotEmpty)
        'last_edited_by': editedBy.trim(),
    };

    if (programId != null) {
      final current = await _client
          .from('promo_programs')
          .select('status')
          .eq('id', programId)
          .maybeSingle();
      final status = '${current?['status'] ?? ''}';
      if (current != null && editableStatuses.contains(status)) {
        await _withAuditFallback(header, (patch) async {
          await _client
              .from('promo_programs')
              .update(patch)
              .eq('id', programId);
        });
        return programId;
      }
      if (current != null) {
        throw StateError(
          'هذا البرنامج أُرسل للاعتماد بالفعل — افتحه كنسخة جديدة لتعديله',
        );
      }
    }

    final userId = _client.auth.currentUser?.id;
    final inserted = await _withAuditFallback(
      {...header, if (userId != null) 'created_by': userId},
      (patch) async => await _client
          .from('promo_programs')
          .insert(patch)
          .select('id')
          .single(),
    );
    return '${inserted['id']}';
  }

  /// Optional columns: a save retries without them until their migration
  /// is applied (`page_names` still travels inside `draft_payload`).
  static const _auditColumns = {
    'page_names',
    'last_edited_by',
    'approved_by',
    'below_cost_override_count',
    'extreme_discount_override_count',
  };

  /// Writes [patch]; if the audit-trail columns are not deployed yet the
  /// write is retried without them instead of failing the save.
  Future<T> _withAuditFallback<T>(
    Map<String, dynamic> patch,
    Future<T> Function(Map<String, dynamic> patch) write,
  ) async {
    try {
      return await write(patch);
    } on PostgrestException catch (error) {
      final missing = _auditColumns.any((c) => error.message.contains(c));
      if (!missing) rethrow;
      return write({
        for (final e in patch.entries)
          if (!_auditColumns.contains(e.key)) e.key: e.value,
      });
    }
  }

  /// Latest retail `price`, `last_cost` and stock per barcode (audit gate,
  /// and the «المخزون» column of a reopened program). Local Hub (SQLite
  /// mirror) first in hub mode, otherwise / on failure Supabase. Read-only.
  Future<Map<String, ({double price, double? lastCost, int? stock})>>
      fetchLivePrices(Iterable<String> barcodes) => _fetchLivePrices(barcodes);

  /// Product photo (`products.image_url`) per barcode for program lines,
  /// which carry no image of their own. Local Hub first, then Supabase; a
  /// barcode without a photo falls back to another barcode of the same
  /// Fujitsu item ([itemEans]: barcode → ItemEan). Only valid http(s) links.
  Future<Map<String, String>> fetchImageUrls(
    Iterable<String> barcodes, {
    Map<String, String> itemEans = const {},
  }) async {
    final wanted = {
      for (final b in barcodes)
        if (b.trim().isNotEmpty) b.trim(),
    }.toList();
    final out = <String, String>{};
    if (wanted.isEmpty) return out;

    bool valid(String url) =>
        RegExp(r'^\s*https?://[^\s/]', caseSensitive: false).hasMatch(url);
    void put(Map row) {
      final barcode = '${row['barcode'] ?? ''}'.trim();
      final url = '${row['image_url'] ?? ''}'.trim();
      if (barcode.isNotEmpty && valid(url)) out[barcode] = url;
    }

    final hub = HubApi.instance;
    var cloudOk = true;
    if (hub.usable) {
      try {
        final rows =
            await hub.post('/api/products/prices', {'barcodes': wanted});
        for (final row in (rows as List? ?? const [])) {
          if (row is Map) put(row);
        }
      } catch (_) {}
      cloudOk = !hub.cloudKnownOffline;
    }
    if (!cloudOk) return out;

    const chunk = 150;
    final missing = [for (final b in wanted) if (!out.containsKey(b)) b];
    for (var i = 0; i < missing.length; i += chunk) {
      final part = missing.sublist(
        i,
        i + chunk > missing.length ? missing.length : i + chunk,
      );
      final rows = await _client
          .from('products')
          .select('barcode, image_url')
          .inFilter('barcode', part);
      for (final row in List<Map<String, dynamic>>.from(rows)) {
        put(row);
      }
    }

    final eanOf = <String, List<String>>{};
    for (final b in wanted) {
      if (out.containsKey(b)) continue;
      final ean = itemEans[b]?.trim() ?? '';
      if (ean.isNotEmpty) (eanOf[ean] ??= []).add(b);
    }
    final eans = eanOf.keys.toList();
    for (var i = 0; i < eans.length; i += chunk) {
      final part =
          eans.sublist(i, i + chunk > eans.length ? eans.length : i + chunk);
      final rows = await _client
          .from('products')
          .select('pos_item_ean, image_url')
          .inFilter('pos_item_ean', part)
          .not('image_url', 'is', null);
      for (final row in List<Map<String, dynamic>>.from(rows)) {
        final url = '${row['image_url'] ?? ''}'.trim();
        if (!valid(url)) continue;
        for (final b in eanOf['${row['pos_item_ean']}'.trim()] ?? const []) {
          out.putIfAbsent(b, () => url);
        }
      }
    }
    return out;
  }

  Future<Map<String, ({double price, double? lastCost, int? stock})>>
      _fetchLivePrices(Iterable<String> barcodes) async {
    final wanted = {
      for (final b in barcodes)
        if (b.trim().isNotEmpty) b.trim(),
    }.toList();
    final out = <String, ({double price, double? lastCost, int? stock})>{};
    if (wanted.isEmpty) return out;

    void put(Map row) {
      final barcode = '${row['barcode'] ?? ''}'.trim();
      final price = double.tryParse('${row['price'] ?? ''}');
      if (barcode.isEmpty || price == null) return;
      out[barcode] = (
        price: price,
        lastCost: double.tryParse('${row['last_cost'] ?? ''}'),
        stock: double.tryParse('${row['stock_quantity'] ?? ''}')?.toInt(),
      );
    }

    final hub = HubApi.instance;
    if (hub.usable) {
      try {
        final rows = await hub.post('/api/products/prices', {
          'barcodes': wanted,
        });
        for (final row in (rows as List? ?? const [])) {
          if (row is Map) put(row);
        }
        if (out.length == wanted.length || hub.cloudKnownOffline) return out;
      } catch (_) {
        if (hub.cloudKnownOffline) rethrow;
      }
    }

    const chunk = 150;
    for (var i = 0; i < wanted.length; i += chunk) {
      final part = wanted.sublist(
        i,
        i + chunk > wanted.length ? wanted.length : i + chunk,
      );
      final rows = await _client
          .from('products')
          .select('barcode, price, last_cost, stock_quantity')
          .inFilter('barcode', part);
      for (final row in List<Map<String, dynamic>>.from(rows)) {
        put(row);
      }
    }
    return out;
  }

  /// «اعتماد وتنشيط الترويج»: validates, writes the item rows (with their
  /// `page_number`) and queues the single Fujitsu write. The server refuses
  /// the queue without `can_approve_promotions`.
  Future<void> approve({
    required String programId,
    required String description,
    required DateTime startAt,
    required DateTime endAt,
    required List<PromoProgramLine> items,
    String? approvedBy,
    int belowCostOverrides = 0,
    int extremeDiscountOverrides = 0,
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
      if (line.offerInvalid) {
        throw StateError('سعر العرض غير صالح للصنف ${line.barcode}');
      }
    }
    final ordered = PromoProgramPages.inPageOrder(items);
    await _client.from('promo_program_items').upsert(
      [
        for (var i = 0; i < ordered.length; i++)
          {
            'program_id': programId,
            'line_no': i + 1,
            'page_number': ordered[i].pageNumber,
            'barcode': ordered[i].barcode,
            'item_ean': ordered[i].itemEan,
            'name': ordered[i].name,
            'unit_code': ordered[i].unitCode,
            'department': ordered[i].department,
            'retail_price': ordered[i].retailPrice,
            'offer_price': ordered[i].offerPrice,
            'previous_offer_price': ordered[i].previousOfferPrice,
            'cost_price': ordered[i].costPrice,
            'pieces': ordered[i].pieces,
          },
      ],
      onConflict: 'program_id,barcode',
    );
    await _withAuditFallback(
      {
        'approved_by': approvedBy?.trim(),
        'below_cost_override_count': belowCostOverrides,
        'extreme_discount_override_count': extremeDiscountOverrides,
      },
      (patch) async {
        if (patch.isEmpty) return;
        await _client.from('promo_programs').update(patch).eq('id', programId);
      },
    );
    await _client.rpc(
      'enqueue_fujitsu_promo',
      params: {'p_program_id': programId, 'p_action': 'approve'},
    );
  }

  /// Editor state of a saved program: the draft snapshot when present,
  /// otherwise rebuilt from its item rows (approved programs).
  Future<PromoProgramSnapshot?> loadSnapshot(String id) async {
    final row = await getProgram(id);
    if (row == null) return null;
    return PromoProgramSnapshot.fromRow(row);
  }

  Future<Map<String, dynamic>?> getProgram(String id) async {
    return await _client
        .from('promo_programs')
        .select('*, promo_program_items(*)')
        .eq('id', id)
        .maybeSingle();
  }

  Future<List<Map<String, dynamic>>> listPrograms({int limit = 40}) async {
    const base = 'id, description, start_at, end_at, status, fujitsu_prom_id, '
        'created_at, updated_at, approved_at, last_error, page_count, '
        'page_notes, draft_payload, promo_program_items(count)';
    Future<List<Map<String, dynamic>>> load(String columns) async =>
        List<Map<String, dynamic>>.from(
          await _client
              .from('promo_programs')
              .select(columns)
              .order('updated_at', ascending: false)
              .limit(limit),
        );
    try {
      return await load(
        '$base, approved_by, last_edited_by, below_cost_override_count, '
        'extreme_discount_override_count',
      );
    } on PostgrestException {
      return load(base);
    }
  }

  /// Active/approved/draft programs with barcodes for Product Management filter.
  Future<List<PromoProgramFilterOption>> listProgramsForMagazineFilter({
    int limit = 100,
  }) async {
    final rows = await _client
        .from('promo_programs')
        .select(
          'id, description, status, fujitsu_prom_id, page_count, '
          'draft_payload, promo_program_items(barcode, page_number)',
        )
        .inFilter('status', const ['approved', 'saved_fujitsu', 'draft'])
        .order('created_at', ascending: false)
        .limit(limit);

    final out = <PromoProgramFilterOption>[];
    for (final row in List<Map<String, dynamic>>.from(rows)) {
      final items = row['promo_program_items'];
      final barcodes = <String>{};
      var pages = int.tryParse('${row['page_count'] ?? ''}') ?? 1;
      void scan(Object? list) {
        if (list is! List) return;
        for (final item in list) {
          if (item is! Map) continue;
          final barcode = '${item['barcode'] ?? ''}'.trim();
          if (barcode.isNotEmpty) barcodes.add(barcode);
          final page = int.tryParse('${item['page_number'] ?? ''}');
          if (page != null && page > pages) pages = page;
        }
      }

      scan(items);
      final draft = row['draft_payload'];
      if (draft is Map) scan(draft['items']);
      out.add(PromoProgramFilterOption(
        id: '${row['id']}',
        description: '${row['description'] ?? ''}'.trim(),
        status: '${row['status'] ?? ''}',
        fujitsuPromId: int.tryParse('${row['fujitsu_prom_id'] ?? ''}'),
        barcodes: barcodes,
        pageCount: pages < 1 ? 1 : pages,
      ));
    }
    return out;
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

/// One «المورد» option (Fujitsu supplier number = `app_suppliers.id`).
class PromoSupplierOption {
  const PromoSupplierOption({
    required this.supplierNo,
    required this.name,
    this.productCount = 0,
  });

  factory PromoSupplierOption.fromJson(Map<String, dynamic> json) =>
      PromoSupplierOption(
        supplierNo: int.tryParse('${json['supplier_no'] ?? ''}') ?? 0,
        name: '${json['name'] ?? ''}'.trim(),
        productCount: int.tryParse('${json['product_count'] ?? ''}') ?? 0,
      );

  final int supplierNo;
  final String name;
  final int productCount;
}

/// «المورد» search results in display order.
///
/// A number («52», «٥٢», «052») lists the exact supplier first, then numbers
/// starting with it (520, 521 …), then numbers containing it, each ascending
/// numerically; suppliers whose name contains the digits come last. Text
/// matches the name (either keyboard layout), name-prefix matches first.
List<PromoSupplierOption> rankSupplierOptions(
  Iterable<PromoSupplierOption> all,
  String query,
) {
  final q = latinDigits(query).trim();
  int byNo(PromoSupplierOption a, PromoSupplierOption b) =>
      a.supplierNo.compareTo(b.supplierNo);
  if (q.isEmpty) return [...all]..sort(byNo);

  final ranked = <(int, PromoSupplierOption)>[];
  if (RegExp(r'^\d+$').hasMatch(q)) {
    final digits = q.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    final exact = int.parse(digits);
    for (final s in all) {
      final no = '${s.supplierNo}';
      final tier = s.supplierNo == exact
          ? 0
          : no.startsWith(digits)
              ? 1
              : no.contains(digits)
                  ? 2
                  : arabicSearchContains(s.name, q)
                      ? 3
                      : -1;
      if (tier >= 0) ranked.add((tier, s));
    }
  } else {
    final words =
        q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    for (final s in all) {
      if (!words.every((w) => arabicSearchContains(s.name, w))) continue;
      final starts = matchesWithLayout(
        q,
        (v) => normalizeArabicSearch(s.name)
            .startsWith(normalizeArabicSearch(v)),
      );
      ranked.add((starts ? 0 : 1, s));
    }
  }
  ranked.sort((a, b) {
    final t = a.$1.compareTo(b.$1);
    return t != 0 ? t : byNo(a.$2, b.$2);
  });
  return [for (final r in ranked) r.$2];
}

/// True when [query] is a number naming exactly [option] («52» / «٠٥٢»).
bool isExactSupplierNumber(PromoSupplierOption option, String query) {
  final q = latinDigits(query).trim();
  return RegExp(r'^\d+$').hasMatch(q) && int.parse(q) == option.supplierNo;
}

/// Compact program row for the Product Management multi-select filter.
class PromoProgramFilterOption {
  const PromoProgramFilterOption({
    required this.id,
    required this.description,
    required this.status,
    required this.fujitsuPromId,
    required this.barcodes,
    this.pageCount = 1,
  });

  final String id;
  final String description;
  final String status;
  final int? fujitsuPromId;
  final Set<String> barcodes;
  final int pageCount;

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
    this.pageNumber = 1,
  });

  /// Rebuilds a line saved by [toDraftJson] (or an item row).
  factory PromoProgramLine.fromJson(Map<String, dynamic> json) {
    double? num_(Object? v) =>
        v == null ? null : double.tryParse('$v'.replaceAll(',', ''));
    int? int_(Object? v) => v == null ? null : int.tryParse('$v');
    final line = PromoProgramLine(
      barcode: '${json['barcode'] ?? ''}'.trim(),
      name: '${json['name'] ?? json['barcode'] ?? ''}',
      retailPrice: num_(json['retail_price']) ?? 0,
      offerPrice: num_(json['offer_price']) ?? 0,
      itemEan: json['item_ean']?.toString(),
      unitCode: int_(json['unit_code']),
      department: int_(json['department']),
      previousOfferPrice: num_(json['previous_offer_price']),
      costPrice: num_(json['cost_price']),
      pieces: int_(json['pieces']) ?? 1,
      productId: json['product_id']?.toString(),
      lastCost: num_(json['last_cost']) ?? num_(json['cost_price']),
      stock: int_(json['stock']) ?? 0,
      unit: '${json['unit'] ?? 'قطعة'}',
      pageNumber: (int_(json['page_number']) ?? 1).clamp(1, 999),
    );
    line.acceptedBelowCostOffer = num_(json['below_cost_ack']);
    return line;
  }

  Map<String, dynamic> toDraftJson() => {
        'product_id': productId,
        'barcode': barcode,
        'name': name,
        'item_ean': itemEan,
        'unit_code': unitCode,
        'department': department,
        'retail_price': retailPrice,
        'offer_price': offerPrice,
        'previous_offer_price': previousOfferPrice,
        'cost_price': costPrice,
        'last_cost': lastCost,
        'pieces': pieces,
        'stock': stock,
        'unit': unit,
        'page_number': pageNumber,
        'below_cost_ack': acceptedBelowCostOffer,
      };

  /// «صفحة N» of the program (1-based); maps 1:1 onto magazine pages.
  int pageNumber;

  final String barcode;
  final String name;
  final String? itemEan;
  final int? unitCode;
  final int? department;

  /// Refreshed from the live catalog by the pre-approval audit.
  double retailPrice;
  double offerPrice;
  final double? previousOfferPrice;
  double? costPrice;
  final int pieces;
  final String? productId;
  double? lastCost;

  /// Refreshed from the live catalog when a saved program is opened.
  int stock;
  final String unit;

  /// Offer the user already confirmed while it is below [lastCost].
  double? acceptedBelowCostOffer;

  bool get isBelowCost =>
      lastCost != null && lastCost! > 0 && offerPrice < lastCost!;

  double get discountPercent =>
      retailPrice <= 0 ? 0 : ((retailPrice - offerPrice) / retailPrice) * 100;

  bool get offerInvalid => offerPrice <= 0 || offerPrice >= retailPrice;
}

/// Page helpers shared by «ترويج صنف» and the magazine importer.
abstract final class PromoProgramPages {
  /// Lines sorted by page, keeping the add order inside each page.
  static List<PromoProgramLine> inPageOrder(List<PromoProgramLine> lines) {
    final indexed = [for (var i = 0; i < lines.length; i++) (i, lines[i])];
    indexed.sort((a, b) {
      final byPage = a.$2.pageNumber.compareTo(b.$2.pageNumber);
      return byPage != 0 ? byPage : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  static Map<String, String> notesToJson(Map<int, String> notes) => {
        for (final entry in notes.entries)
          if (entry.value.trim().isNotEmpty) '${entry.key}': entry.value.trim(),
      };

  static Map<int, String> notesFromJson(Object? raw) {
    if (raw is! Map) return {};
    final out = <int, String>{};
    for (final entry in raw.entries) {
      final page = int.tryParse('${entry.key}');
      final text = '${entry.value ?? ''}'.trim();
      if (page != null && page >= 1 && text.isNotEmpty) out[page] = text;
    }
    return out;
  }
}

/// A saved program as the editor / magazine needs it.
class PromoProgramSnapshot {
  const PromoProgramSnapshot({
    required this.id,
    required this.description,
    required this.status,
    required this.startAt,
    required this.endAt,
    required this.pageCount,
    required this.pageNotes,
    this.pageNames = const {},
    required this.lines,
    this.fujitsuPromId,
    this.lastEditedBy,
  });

  factory PromoProgramSnapshot.fromRow(Map<String, dynamic> row) {
    final draft = row['draft_payload'];
    final status = '${row['status'] ?? ''}';
    final lines = <PromoProgramLine>[];
    final itemRows = row['promo_program_items'];
    var paged = false;
    // Approved / queued programs: the item rows are what Fujitsu got.
    final useRows = !PromoProgramService.editableStatuses.contains(status) &&
        itemRows is List &&
        itemRows.isNotEmpty;
    if (!useRows && draft is Map && draft['items'] is List) {
      for (final raw in draft['items'] as List) {
        if (raw is Map) {
          paged = paged || raw['page_number'] != null;
          lines.add(PromoProgramLine.fromJson(Map<String, dynamic>.from(raw)));
        }
      }
    } else if (itemRows is List) {
      final sorted = [
        for (final raw in itemRows)
          if (raw is Map) Map<String, dynamic>.from(raw),
      ]..sort((a, b) => (int.tryParse('${a['line_no']}') ?? 0)
          .compareTo(int.tryParse('${b['line_no']}') ?? 0));
      paged = sorted.any((r) => r['page_number'] != null);
      lines.addAll(sorted.map(PromoProgramLine.fromJson));
    }
    // Legacy programs saved before pages existed: keep the add order and
    // fill pages of [legacyPageSize] (never regrouped by category).
    if (!paged && lines.length > legacyPageSize) {
      for (var i = 0; i < lines.length; i++) {
        lines[i].pageNumber = i ~/ legacyPageSize + 1;
      }
    }
    final notes = PromoProgramPages.notesFromJson(
      row['page_notes'] ?? (draft is Map ? draft['page_notes'] : null),
    );
    var names = PromoProgramPages.notesFromJson(row['page_names']);
    if (names.isEmpty && draft is Map) {
      names = PromoProgramPages.notesFromJson(draft['page_names']);
    }
    var pageCount = int.tryParse('${row['page_count'] ?? ''}') ??
        (draft is Map ? int.tryParse('${draft['page_count'] ?? ''}') : null) ??
        1;
    for (final line in lines) {
      if (line.pageNumber > pageCount) pageCount = line.pageNumber;
    }
    for (final page in [...notes.keys, ...names.keys]) {
      if (page > pageCount) pageCount = page;
    }
    DateTime parse(Object? v, DateTime fallback) =>
        DateTime.tryParse('${v ?? ''}')?.toLocal() ?? fallback;
    final now = DateTime.now();
    return PromoProgramSnapshot(
      id: '${row['id']}',
      description: '${row['description'] ?? ''}',
      status: status,
      startAt: parse(row['start_at'], now),
      endAt: parse(row['end_at'], now.add(const Duration(days: 7))),
      pageCount: pageCount < 1 ? 1 : pageCount,
      pageNotes: notes,
      pageNames: names,
      lines: lines,
      fujitsuPromId: int.tryParse('${row['fujitsu_prom_id'] ?? ''}'),
      lastEditedBy: _text(row['last_edited_by']),
    );
  }

  static String? _text(Object? v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  static const legacyPageSize = 12;

  /// Display name from the last «حفظ» (audit trail column), if deployed.
  final String? lastEditedBy;

  final String id;
  final String description;
  final String status;
  final DateTime startAt;
  final DateTime endAt;
  final int pageCount;
  final Map<int, String> pageNotes;

  /// «صفحة 1 • حلواني»: optional name per page (separate from notes).
  final Map<int, String> pageNames;
  final List<PromoProgramLine> lines;
  final int? fujitsuPromId;

  bool get isEditable => PromoProgramService.editableStatuses.contains(status);
}
