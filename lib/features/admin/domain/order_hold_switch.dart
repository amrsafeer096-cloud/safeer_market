/// Preparer order-switch + Admin/Reception official hold helpers.
library;

/// True when the preparer temporarily left this order for another.
bool orderIsSwitched(Map<String, dynamic> order) =>
    order['is_switched'] == true;

/// True when Admin/Reception placed an official hold.
bool orderIsOnHold(Map<String, dynamic> order) =>
    order['is_on_hold'] == true;

String? orderSwitchReason(Map<String, dynamic> order) {
  final text = order['switch_reason']?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

String? orderHoldReason(Map<String, dynamic> order) {
  final text = order['hold_reason']?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

int _asInt(Object? value) => switch (value) {
      final int n => n,
      final num n => n.round(),
      final String t => int.tryParse(t.trim()) ?? 0,
      _ => 0,
    };

DateTime? _time(Object? value) {
  if (value is DateTime) return value.toUtc();
  final text = value?.toString().trim();
  if (text == null || text.isEmpty) return null;
  return DateTime.tryParse(text)?.toUtc();
}

/// Stored cumulative hold seconds (closed windows only).
int orderStoredHoldSeconds(Map<String, dynamic> order) =>
    _asInt(order['total_hold_seconds']).clamp(0, 1 << 30);

/// Open hold window seconds if [order] is currently held.
int orderOngoingHoldSeconds(Map<String, dynamic> order, DateTime now) {
  if (!orderIsOnHold(order)) return 0;
  final started = _time(order['hold_started_at']);
  if (started == null) return 0;
  final secs = now.toUtc().difference(started).inSeconds;
  return secs < 0 ? 0 : secs;
}

/// Total hold seconds to exclude from punctuality / frozen countdown.
int orderHoldSeconds(Map<String, dynamic> order, [DateTime? now]) =>
    orderStoredHoldSeconds(order) +
    orderOngoingHoldSeconds(order, now ?? DateTime.now());

/// Net prep duration: wall clock minus official hold time.
Duration? orderNetPrepDuration(
  Map<String, dynamic> order, {
  DateTime? now,
  DateTime? completedAt,
}) {
  final started = _time(order['prep_started_at']) ?? _time(order['created_at']);
  if (started == null) return null;
  final done = completedAt ??
      _time(order['prep_completed_at']) ??
      (now ?? DateTime.now()).toUtc();
  final raw = done.difference(started);
  if (raw.isNegative) return Duration.zero;
  final hold = orderHoldSeconds(order, done);
  final net = raw.inSeconds - hold;
  return Duration(seconds: net < 0 ? 0 : net);
}

/// Quick reason chips for preparer switch.
const switchReasonChips = <String>[
  '\u0628\u0627\u0646\u062a\u0638\u0627\u0631 \u0635\u0646\u0641 \u0645\u0646 \u0627\u0644\u0645\u062e\u0632\u0646',
  '\u0646\u0642\u0635 \u0635\u0646\u0641 / \u0627\u0633\u062a\u0628\u062f\u0627\u0644',
  '\u0623\u062e\u0631\u0649',
];

/// Quick reason chips for admin/reception hold.
const holdReasonChips = <String>[
  '\u0628\u0627\u0646\u062a\u0638\u0627\u0631 \u0635\u0646\u0641 \u0645\u0646 \u0627\u0644\u0645\u062e\u0632\u0646',
  '\u0646\u0642\u0635 \u0635\u0646\u0641 / \u0627\u0633\u062a\u0628\u062f\u0627\u0644',
  '\u0645\u0634\u0643\u0644\u0629 \u0639\u0645\u064a\u0644 / \u062a\u0623\u0643\u064a\u062f',
  '\u0623\u062e\u0631\u0649',
];

String formatHoldDurationLabel(int totalSeconds) {
  final mins = (totalSeconds / 60).floor();
  if (mins <= 0) {
    return '\u0623\u0642\u0644 \u0645\u0646 \u062f\u0642\u064a\u0642\u0629';
  }
  if (mins == 1) {
    return '\u062f\u0642\u064a\u0642\u0629';
  }
  return '$mins \u062f\u0642\u064a\u0642\u0629';
}
