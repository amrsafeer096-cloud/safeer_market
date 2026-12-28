/// Daily sequential order numbers (`1, 2, 3…`) that reset at 00:00 Cairo.
///
/// `orders.id` stays the primary key. Stored `daily_order_number` wins;
/// missing values are filled from that Cairo day's `created_at ASC, id ASC`.
library;

const _arabicIndic = '٠١٢٣٤٥٦٧٨٩';
const _easternIndic = '۰۱۲۳۴۵۶۷۸۹';

/// Western digits, `#` stripped. Empty when the query is not a number.
String normalizeDailyOrderQuery(String query) {
  final out = StringBuffer();
  for (final rune in query.trim().runes) {
    var ch = String.fromCharCode(rune);
    final ai = _arabicIndic.indexOf(ch);
    final ei = _easternIndic.indexOf(ch);
    if (ai >= 0) {
      ch = '$ai';
    } else if (ei >= 0) {
      ch = '$ei';
    }
    if (ch == '#' || ch == ' ' || ch == 'ط' || ch == 'ل' || ch == 'ب') {
      continue;
    }
    out.write(ch);
  }
  return out.toString();
}

int? parseDailyOrderQuery(String query) {
  final raw = normalizeDailyOrderQuery(query);
  if (raw.isEmpty || !RegExp(r'^\d{1,4}$').hasMatch(raw)) return null;
  return int.tryParse(raw);
}

/// Africa/Cairo wall time. DST is the last Friday of April through the
/// last Thursday of October (Egypt, from 2023).
DateTime cairoWallTime(DateTime instant) {
  final utc = instant.toUtc();
  return utc.add(Duration(hours: _cairoOffsetHours(utc)));
}

String cairoDayKey(Object? createdAt) {
  final parsed = DateTime.tryParse('$createdAt');
  if (parsed == null) return '';
  final local = cairoWallTime(parsed);
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  return '${local.year}-$m-$d';
}

int _cairoOffsetHours(DateTime utc) {
  final year = utc.year;
  final start = _lastWeekdayUtc(year, 4, DateTime.friday);
  final end = _lastWeekdayUtc(year, 10, DateTime.thursday);
  // Transitions are announced for local midnight; compare in UTC+2.
  final startUtc = DateTime.utc(start.year, start.month, start.day).subtract(
    const Duration(hours: 2),
  );
  final endUtc = DateTime.utc(end.year, end.month, end.day).subtract(
    const Duration(hours: 3),
  );
  if (!utc.isBefore(startUtc) && utc.isBefore(endUtc)) return 3;
  return 2;
}

DateTime _lastWeekdayUtc(int year, int month, int weekday) {
  final last = DateTime.utc(year, month + 1, 0);
  final delta = (last.weekday - weekday) % 7;
  return last.subtract(Duration(days: delta));
}

int? storedDailyOrderNumber(Map<String, dynamic> order) {
  final raw = order['daily_order_number'];
  final n = switch (raw) {
    final num v => v.toInt(),
    final String t => int.tryParse(t.trim()),
    _ => null,
  };
  if (n == null || n < 1) return null;
  return n;
}

/// Fills missing daily numbers in [orders] without touching stored values.
/// Safe on a partial list only when every order of those Cairo days is present;
/// callers that show one day should pass that day's full set.
void fillMissingDailyOrderNumbers(List<Map<String, dynamic>> orders) {
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final order in orders) {
    final key = cairoDayKey(order['created_at']);
    if (key.isEmpty) continue;
    groups.putIfAbsent(key, () => []).add(order);
  }
  for (final group in groups.values) {
    group.sort((a, b) {
      final byTime = '${a['created_at']}'.compareTo('${b['created_at']}');
      if (byTime != 0) return byTime;
      return '${a['id']}'.compareTo('${b['id']}');
    });
    final used = <int>{
      for (final order in group)
        if (storedDailyOrderNumber(order) case final n?) n,
    };
    var next = 1;
    for (final order in group) {
      if (storedDailyOrderNumber(order) != null) continue;
      while (used.contains(next)) {
        next++;
      }
      order['daily_order_number'] = next;
      used.add(next);
      next++;
    }
  }
}

String dailyOrderBadge(Map<String, dynamic> order) {
  final n = storedDailyOrderNumber(order);
  if (n != null) return 'طلب #$n';
  final id = '${order['id'] ?? ''}';
  final short = id.length > 6 ? id.substring(0, 6) : id;
  return '#$short';
}

String dailyOrderLabel(Map<String, dynamic> order) {
  final n = storedDailyOrderNumber(order);
  if (n == null) {
    final id = '${order['fujitsu_order_id'] ?? order['id'] ?? ''}';
    final short = id.length > 6 ? id.substring(0, 6) : id;
    return '#$short';
  }
  return '#$n';
}
