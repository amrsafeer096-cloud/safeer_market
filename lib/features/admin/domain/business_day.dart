/// Store business day for «حالة الطلب»: resets every day at 06:00 local
/// Egypt time (staff devices / store clocks).
///
/// - If now ≥ 06:00 today → start = today 06:00
/// - If now < 06:00 → start = yesterday 06:00
abstract final class BusinessDay {
  static const resetHour = 6;

  /// Inclusive start of the current business day in local time.
  static DateTime start([DateTime? now]) {
    final n = now ?? DateTime.now();
    final todaySix = DateTime(n.year, n.month, n.day, resetHour);
    if (n.isBefore(todaySix)) {
      return todaySix.subtract(const Duration(days: 1));
    }
    return todaySix;
  }

  /// Instant of the next 06:00 boundary after [now] (local).
  static DateTime nextReset([DateTime? now]) {
    final n = now ?? DateTime.now();
    final todaySix = DateTime(n.year, n.month, n.day, resetHour);
    if (n.isBefore(todaySix)) return todaySix;
    return todaySix.add(const Duration(days: 1));
  }

  /// UTC ISO string for Supabase `created_at >= …` filters.
  static String startUtcIso([DateTime? now]) =>
      start(now).toUtc().toIso8601String();
}
