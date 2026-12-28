import 'package:shared_preferences/shared_preferences.dart';

/// Per-order preparer ticks, keyed by `order_items.id`.
/// Survives Realtime refreshes that replace the in-memory checklist.
class OrderPrepChecklistStore {
  static String _key(String orderId) => 'prep_checks_$orderId';

  static Future<Set<String>> load(String orderId) async {
    if (orderId.trim().isEmpty) return {};
    final prefs = await SharedPreferences.getInstance();
    return {...?prefs.getStringList(_key(orderId))};
  }

  static Future<void> save(String orderId, Set<String> itemIds) async {
    if (orderId.trim().isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key(orderId), itemIds.toList()..sort());
  }
}
