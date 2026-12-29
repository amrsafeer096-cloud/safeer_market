import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/theme/app_palette.dart';
import '../../../../core/utils/keyboard_layout_converter.dart';
import '../../data/order_action_log_service.dart';

String? _text(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

DateTime? _time(Object? raw) => switch (raw) {
      final DateTime dt => dt.toLocal(),
      final String text => DateTime.tryParse(text)?.toLocal(),
      _ => null,
    };

/// `10:15 ص` — 12-hour clock with an Arabic period.
String orderClockLabel(DateTime local) {
  final clock = DateFormat('hh:mm', 'en').format(local);
  return '$clock ${local.hour < 12 ? 'ص' : 'م'}';
}

// ------------------------------------------------------------ waiting badge

/// `MM:SS` under an hour, `X س Y د` from 60 minutes.
String orderWaitingLabel(Duration waited) {
  final d = waited.isNegative ? Duration.zero : waited;
  if (d.inMinutes >= 60) {
    return '${d.inHours} س ${d.inMinutes.remainder(60)} د';
  }
  final mm = d.inMinutes.toString().padLeft(2, '0');
  final ss = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$mm:$ss';
}

/// Teal < 5 min, amber 5–10 min, red > 10 min.
Color orderWaitingColor(Duration waited) {
  if (waited.inMinutes >= 10) return const Color(0xFFC62828);
  if (waited.inMinutes >= 5) return const Color(0xFFB45309);
  return const Color(0xFF00796B);
}

/// «ينتظر منذ: 04:12 • 10:15 ص» for a «جديد» order. Shows nothing about
/// its items, so it is safe on locked preparer cards.
class OrderWaitingBadge extends StatelessWidget {
  const OrderWaitingBadge({
    super.key,
    required this.createdAt,
    required this.now,
    this.large = false,
  });

  final Object? createdAt;
  final DateTime now;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final created = _time(createdAt);
    if (created == null) return const SizedBox.shrink();
    final waited = now.difference(created);
    final color = orderWaitingColor(waited);
    final fontSize = large ? 14.0 : 11.5;
    return Container(
      key: const Key('order-waiting-badge'),
      padding: EdgeInsets.symmetric(
          horizontal: large ? 10 : 8, vertical: large ? 6 : 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.hourglass_top_rounded, size: large ? 18 : 14, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text.rich(
              TextSpan(children: [
                const TextSpan(text: 'ينتظر منذ: '),
                TextSpan(
                  text: orderWaitingLabel(waited),
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(
                  text: '  •  ${orderClockLabel(created)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: color.withValues(alpha: 0.8),
                  ),
                ),
              ]),
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w900,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact «12 د» since the order landed; [frozen] once delivered/cancelled.
class OrderElapsedMinutesBadge extends StatelessWidget {
  const OrderElapsedMinutesBadge({
    super.key,
    required this.minutes,
    this.frozen = false,
  });

  final int minutes;
  final bool frozen;

  @override
  Widget build(BuildContext context) {
    final color = frozen
        ? context.palette.muted
        : orderWaitingColor(Duration(minutes: minutes));
    return Tooltip(
      message: frozen ? 'مدة تنفيذ الطلب' : 'الوقت المنقضي منذ وصول الطلب',
      child: Container(
        key: const Key('order-elapsed-minutes'),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Text.rich(
          TextSpan(children: [
            TextSpan(
              text: '${minutes < 0 ? 0 : minutes}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const TextSpan(
              text: ' د',
              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800),
            ),
          ]),
          textDirection: TextDirection.rtl,
          style: TextStyle(color: color, height: 1.2),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------- audit badges

bool orderHasAudit(Map<String, dynamic> order) =>
    _text(order['last_preparer_changed_by']) != null ||
    _text(order['last_switched_by']) != null;

/// Detail-header badges: who changed the preparer / switched the order.
class OrderAuditBadges extends StatelessWidget {
  const OrderAuditBadges({super.key, required this.order});

  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context) {
    final changedBy = _text(order['last_preparer_changed_by']);
    final switchedBy = _text(order['last_switched_by']);
    if (changedBy == null && switchedBy == null) return const SizedBox.shrink();

    final changedAt = _time(order['last_preparer_changed_at']);
    final from = _text(order['last_preparer_from']);
    final to = _text(order['preparer_name']);
    final switchedAt = _time(order['last_switched_at']);
    final reason = _text(order['switch_reason']);

    final changeDetail = [
      if (from != null || to != null) 'من ${from ?? '—'} ← إلى ${to ?? '—'}',
      if (changedAt != null) orderClockLabel(changedAt),
    ].join(' • ');
    final switchDetail = [
      if (reason != null) 'السبب: $reason',
      if (switchedAt != null) orderClockLabel(switchedAt),
    ].join(' • ');

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          if (changedBy != null)
            _AuditBadge(
              key: const Key('audit-preparer-changed'),
              icon: Icons.manage_accounts_rounded,
              color: const Color(0xFF6A1B9A),
              title: 'تم تغيير المحضر بواسطة: $changedBy',
              detail: changeDetail.isEmpty ? null : '($changeDetail)',
            ),
          if (switchedBy != null)
            _AuditBadge(
              key: const Key('audit-order-switched'),
              icon: Icons.swap_horiz_rounded,
              color: const Color(0xFFE65100),
              title: 'تم تبديل الأوردر بواسطة: $switchedBy',
              detail: switchDetail.isEmpty ? null : '($switchDetail)',
            ),
        ],
      ),
    );
  }
}

class _AuditBadge extends StatelessWidget {
  const _AuditBadge({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    this.detail,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: title,
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
                if (detail != null)
                  TextSpan(
                    text: '  $detail',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
              ]),
              style: TextStyle(fontSize: 12.5, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Subtle list-card hint that the preparer was changed / order switched.
class OrderAuditCardChip extends StatelessWidget {
  const OrderAuditCardChip({super.key, required this.order});

  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context) {
    final changedBy = _text(order['last_preparer_changed_by']);
    final switchedBy = _text(order['last_switched_by']);
    final label = switch ((changedBy, switchedBy)) {
      (final String c, final String s) => 'تغيير محضر: $c • تبديل: $s',
      (final String c, null) => 'تغيير محضر بواسطة $c',
      (null, final String s) => 'تبديل بواسطة $s',
      _ => null,
    };
    if (label == null) return const SizedBox.shrink();
    final muted = context.palette.muted;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        key: const Key('card-audit-chip'),
        children: [
          Icon(Icons.history_rounded, size: 13, color: muted),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: muted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------ action history

/// Collapsible «سجل إجراءات الطلب», newest first.
class OrderActionHistoryPanel extends ConsumerWidget {
  const OrderActionHistoryPanel({super.key, required this.order});

  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final orderId = '${order['id']}';
    final stamp = [
      order['last_preparer_changed_at'],
      order['last_switched_at'],
      order['is_switched'],
      order['is_on_hold'],
      order['hold_started_at'],
    ].join('|');
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
      key: const Key('order-action-history'),
      color: palette.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          leading: Icon(Icons.history_rounded, color: palette.accent),
          title: const Text(
            'سجل إجراءات الطلب',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
          ),
          children: [
            Consumer(builder: (context, ref, _) {
              final logs = ref.watch(
                orderActionLogsProvider((orderId: orderId, stamp: stamp)),
              );
              return logs.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(12),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (_, __) => Text(
                  'تعذر تحميل السجل',
                  style: TextStyle(color: palette.muted),
                ),
                data: (rows) => rows.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(
                          'لا توجد إجراءات مسجلة على هذا الطلب',
                          style: TextStyle(color: palette.muted),
                        ),
                      )
                    : Column(
                        children: [
                          for (final log in rows) _HistoryRow(log: log),
                        ],
                      ),
              );
            }),
          ],
        ),
      ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.log});

  final OrderActionLog log;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final (icon, color) = switch (log.actionType) {
      OrderActionType.changePreparer => (
          Icons.manage_accounts_rounded,
          const Color(0xFF6A1B9A)
        ),
      OrderActionType.switchOrder => (
          Icons.swap_horiz_rounded,
          const Color(0xFFE65100)
        ),
      OrderActionType.holdOrder => (
          Icons.pause_circle_filled_rounded,
          const Color(0xFFF9A825)
        ),
      _ => (Icons.play_circle_fill_rounded, const Color(0xFF2E7D32)),
    };
    final change = [
      if (log.previousValue != null || log.newValue != null)
        '${log.previousValue ?? '—'} ← ${log.newValue ?? '—'}',
      if (log.reason != null) 'السبب: ${log.reason}',
    ].join(' • ');
    final at = log.createdAt;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${OrderActionType.label(log.actionType)} — ${log.actorName}',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    color: color,
                  ),
                ),
                if (change.isNotEmpty)
                  Text(
                    change,
                    style: TextStyle(fontSize: 12, color: palette.onSurface),
                  ),
              ],
            ),
          ),
          if (at != null)
            Text(
              '${DateFormat('dd/MM', 'en').format(at)} ${orderClockLabel(at)}',
              style: TextStyle(fontSize: 11, color: palette.muted),
            ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------- quick search

const _arabicIndic = '٠١٢٣٤٥٦٧٨٩';
const _easternIndic = '۰۱۲۳۴۵۶۷۸۹';

/// Lowercase, unify Arabic letter forms, Western digits, drop diacritics.
String normalizeOrderSearchText(String input) {
  final out = StringBuffer();
  for (final rune in input.toLowerCase().runes) {
    var ch = String.fromCharCode(rune);
    final ai = _arabicIndic.indexOf(ch);
    final ei = _easternIndic.indexOf(ch);
    if (ai >= 0) {
      ch = '$ai';
    } else if (ei >= 0) {
      ch = '$ei';
    } else if (ch == 'أ' || ch == 'إ' || ch == 'آ' || ch == 'ٱ') {
      ch = 'ا';
    } else if (ch == 'ى') {
      ch = 'ي';
    } else if (ch == 'ة') {
      ch = 'ه';
    } else if ((rune >= 0x064B && rune <= 0x0652) || rune == 0x0640) {
      continue; // tashkeel / tatweel
    }
    out.write(ch);
  }
  return out.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Digits only (spaces, dashes, + and brackets ignored).
String _digits(String input) =>
    normalizeOrderSearchText(input).replaceAll(RegExp(r'\D'), '');

/// Instant local match on phone(s), address/street, customer name, short
/// order code or POS receipt number.
bool orderMatchesQuickSearch(
  Map<String, dynamic> order,
  String query, {
  String? customerName,
  String? customerPhone,
}) =>
    matchesWithLayout(
      query,
      (q) => _orderMatchesQuickSearch(
        order,
        q,
        customerName: customerName,
        customerPhone: customerPhone,
      ),
    );

bool _orderMatchesQuickSearch(
  Map<String, dynamic> order,
  String query, {
  String? customerName,
  String? customerPhone,
}) {
  final needle = normalizeOrderSearchText(query).replaceAll('#', '');
  if (needle.isEmpty) return true;

  final needleDigits = _digits(query);
  final daily = order['daily_order_number'];
  final dailyText = daily == null ? '' : '$daily';
  if (needleDigits.isNotEmpty && dailyText == needleDigits) return true;

  final customerCode = [
    order['fujitsu_customer_no'],
    order['customer_code'],
    if (order['pos_receipt_snapshot'] is Map)
      (order['pos_receipt_snapshot'] as Map)['customer_no'],
    if (order['pos_receipt_snapshot'] is Map)
      (order['pos_receipt_snapshot'] as Map)['fujitsu_customer_no'],
  ];
  if (needleDigits.isNotEmpty) {
    for (final code in customerCode) {
      final text = _digits('$code');
      if (text.isNotEmpty && text.contains(needleDigits)) return true;
    }
  }
  final digitsOnlyQuery = needleDigits.isNotEmpty &&
      RegExp(r'^[\d\s\-+()]+$').hasMatch(normalizeOrderSearchText(query));
  if (needleDigits.length >= 3) {
    final phones = [
      customerPhone,
      order['customer_phone'],
      order['customer_phone2'],
      order['alt_phone'],
      order['phone'],
    ];
    for (final phone in phones) {
      final p = _text(phone);
      if (p != null && _digits(p).contains(needleDigits)) return true;
    }
    final receipt = _text(order['pos_receipt_number']);
    if (receipt != null && _digits(receipt).contains(needleDigits)) {
      return true;
    }
  }
  if (digitsOnlyQuery && needleDigits.length >= 3) {
    final id = '${order['id']}'.toLowerCase();
    return id.startsWith(needleDigits);
  }

  final haystack = [
    customerName,
    order['customer_name'],
    order['address_details'],
    order['street'],
    order['delivery_address'],
    '${order['id']}'.length >= 6 ? '${order['id']}'.substring(0, 6) : null,
    order['pos_receipt_number'],
  ];
  for (final value in haystack) {
    final text = _text(value);
    if (text != null && normalizeOrderSearchText(text).contains(needle)) {
      return true;
    }
  }
  return false;
}
