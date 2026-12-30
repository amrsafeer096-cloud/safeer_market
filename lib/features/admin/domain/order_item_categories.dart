import '../../catalog/domain/main_categories.dart';
import 'entities/admin_order.dart';

/// Fallback group for lines whose product has no usable category.
const uncategorizedItemGroup = 'أصناف أخرى';

String? _clean(String? raw) {
  final text = raw?.trim();
  return text == null || text.isEmpty ? null : text;
}

/// Department a line belongs to. Empty / null / whitespace → «أصناف أخرى».
String orderItemCategory(AdminOrderItem item) {
  final raw = _clean(item.category);
  if (raw == null) return uncategorizedItemGroup;
  return MainCategories.spellingAliases[raw] ?? raw;
}

String? orderItemSubcategory(AdminOrderItem item) {
  final raw = _clean(item.subcategory);
  if (raw == null) return null;
  return MainCategories.spellingAliases[raw] ?? raw;
}

/// Aisle walk order of every raw `products.category`, from [MainCategories].
final Map<String, int> _aisleOrder = {
  for (final (index, name) in [
    for (final main in MainCategories.all) ...main.subCategories,
  ].indexed)
    name: index,
};

int _categoryRank(String category) {
  if (category == uncategorizedItemGroup) return 1 << 20;
  return _aisleOrder[category] ?? (1 << 19);
}

int compareOrderItemsInCategory(AdminOrderItem a, AdminOrderItem b) {
  final as = orderItemSubcategory(a) ?? '';
  final bs = orderItemSubcategory(b) ?? '';
  final bySub = as.compareTo(bs);
  if (bySub != 0) return bySub;
  final byName = a.productName.compareTo(b.productName);
  if (byName != 0) return byName;
  return a.id.compareTo(b.id);
}

/// One department section of «المنتجات المطلوبة للتجهيز».
class OrderItemCategoryGroup {
  const OrderItemCategoryGroup(this.category, this.items);

  final String category;
  final List<AdminOrderItem> items;

  int get totalCount => items.length;

  int checkedCount(Set<String> checkedIds) => items
      .where((item) => item.isPrepared || checkedIds.contains(item.id))
      .length;

  bool isComplete(Set<String> checkedIds) =>
      totalCount > 0 && checkedCount(checkedIds) == totalCount;
}

/// Groups [items] by resolved category. Every item appears in exactly one
/// group; checking a line never changes its place.
List<OrderItemCategoryGroup> groupOrderItemsByCategory(
  Iterable<AdminOrderItem> items,
) {
  final buckets = <String, List<AdminOrderItem>>{};
  for (final item in items) {
    buckets.putIfAbsent(orderItemCategory(item), () => []).add(item);
  }
  final names = buckets.keys.toList()
    ..sort((a, b) {
      final byRank = _categoryRank(a).compareTo(_categoryRank(b));
      if (byRank != 0) return byRank;
      return a.compareTo(b);
    });
  return [
    for (final name in names)
      OrderItemCategoryGroup(
        name,
        buckets[name]!..sort(compareOrderItemsInCategory),
      ),
  ];
}
