import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/promo_program_service.dart';
import '../../domain/promo_price_audit.dart';

enum PromoAuditAction { saveOnly, backToEdit, goToItem, approve }

class PromoAuditOutcome {
  const PromoAuditOutcome({
    required this.action,
    required this.edits,
    this.barcode,
    this.page,
    this.belowCostRemaining = 0,
    this.extremeRemaining = 0,
  });

  final PromoAuditAction action;

  /// Offer prices changed inside the dialog (barcode → new offer).
  final Map<String, double> edits;

  /// «الذهاب للصفحة» target.
  final String? barcode;
  final int? page;

  /// Still flagged when the admin chose «اعتماد وتنشيط على أي حال».
  final int belowCostRemaining;
  final int extremeRemaining;
}

/// «تنبيه مراجعة أسعار العرض قبل الاعتماد». [lines] must already carry the
/// refreshed retail / last cost. Returns null when dismissed.
Future<PromoAuditOutcome?> showPromoPriceAuditDialog(
  BuildContext context, {
  required List<PromoProgramLine> lines,
  required String description,
  String? preparedBy,
  String? refreshNote,
}) {
  return showDialog<PromoAuditOutcome>(
    context: context,
    barrierDismissible: false,
    builder: (_) => Directionality(
      textDirection: TextDirection.rtl,
      child: _PromoPriceAuditDialog(
        lines: lines,
        description: description,
        preparedBy: preparedBy,
        refreshNote: refreshNote,
      ),
    ),
  );
}

class _Entry {
  _Entry(this.line)
      : ctrl = TextEditingController(text: line.offerPrice.toStringAsFixed(2));

  final PromoProgramLine line;
  final TextEditingController ctrl;

  double get offer => parseSellingPrice(ctrl.text) ?? 0;

  bool get edited =>
      promoRound2(offer) != promoRound2(line.offerPrice) ||
      ctrl.text.trim().isEmpty;

  PromoAuditCheck get check => auditPromoPrice(
        retail: line.retailPrice,
        offer: offer,
        lastCost: line.lastCost,
      );
}

const _red = Color(0xFFB91C1C);
const _amber = Color(0xFFB45309);
const _green = Color(0xFF15803D);

class _PromoPriceAuditDialog extends StatefulWidget {
  const _PromoPriceAuditDialog({
    required this.lines,
    required this.description,
    this.preparedBy,
    this.refreshNote,
  });

  final List<PromoProgramLine> lines;
  final String description;
  final String? preparedBy;
  final String? refreshNote;

  @override
  State<_PromoPriceAuditDialog> createState() => _PromoPriceAuditDialogState();
}

class _PromoPriceAuditDialogState extends State<_PromoPriceAuditDialog> {
  late final List<_Entry> _entries;

  @override
  void initState() {
    super.initState();
    final flagged = [
      for (final line in widget.lines)
        if (auditPromoPrice(
          retail: line.retailPrice,
          offer: line.offerPrice,
          lastCost: line.lastCost,
        ).flagged)
          _Entry(line),
    ]..sort((a, b) => comparePromoAudit(a.check, b.check));
    _entries = flagged;
  }

  @override
  void dispose() {
    for (final e in _entries) {
      e.ctrl.dispose();
    }
    super.dispose();
  }

  Map<String, double> get _edits => {
        for (final e in _entries)
          if (e.edited) e.line.barcode: promoRound2(e.offer),
      };

  int _count(bool Function(PromoAuditCheck c) test) =>
      _entries.where((e) => test(e.check)).length;

  void _close(PromoAuditAction action, {String? barcode, int? page}) {
    Navigator.of(context).pop(PromoAuditOutcome(
      action: action,
      edits: _edits,
      barcode: barcode,
      page: page,
      belowCostRemaining: _count((c) => c.isBelowCost),
      extremeRemaining: _count((c) => c.isExtreme),
    ));
  }

  Future<void> _approve(int remaining) async {
    if (remaining > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('تأكيد الاعتماد رغم المخالفات'),
            content: Text(
              'هل أنت متأكد من اعتماد $remaining صنف بسعر أقل من التكلفة أو '
              'بخصم حاد وإرساله للكاشير؟',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: _red),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('نعم، اعتماد وإرسال'),
              ),
            ],
          ),
        ),
      );
      if (ok != true || !mounted) return;
    }
    _close(PromoAuditAction.approve);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final invalid = _count((c) => c.isInvalid);
    final below = _count((c) => c.isBelowCost);
    final extreme = _count((c) => c.isExtreme);
    final remaining = _count((c) => c.flagged);
    final loss = _entries.fold<double>(0, (sum, e) {
      final diff = e.check.diffFromCost;
      return e.check.isBelowCost && diff != null ? sum + diff : sum;
    });
    final desc = widget.description.trim();

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: size.width * 0.94 > 1180 ? 1180 : size.width * 0.94,
          maxHeight: size.height * 0.9,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.fact_check_outlined, color: _red, size: 28),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'تنبيه مراجعة أسعار العرض قبل الاعتماد',
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              if (desc.isNotEmpty || widget.preparedBy != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 6),
                  child: Text(
                    [
                      if (desc.isNotEmpty) 'البرنامج: $desc',
                      if (widget.preparedBy != null)
                        'آخر تعديل بواسطة: ${widget.preparedBy}',
                    ].join('  •  '),
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _pill(
                    'إجمالي أصناف البرنامج: ${widget.lines.length}',
                    Colors.blueGrey.shade700,
                  ),
                  if (invalid > 0)
                    _pill('سعر غير صالح (يجب تصحيحه): $invalid', _red,
                        strong: true),
                  _pill(
                    'أقل من التكلفة: $below'
                    '${below > 0 ? ' • خسارة/وحدة ${(-loss).toStringAsFixed(2)} ج.م' : ''}',
                    below > 0 ? _red : _green,
                    strong: below > 0,
                  ),
                  _pill(
                    'اشتباه خطأ إدخال (خصم ≥ 50%): $extreme',
                    extreme > 0 ? _amber : _green,
                    strong: extreme > 0,
                  ),
                ],
              ),
              if (widget.refreshNote != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    widget.refreshNote!,
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ),
              const SizedBox(height: 10),
              _head(),
              Flexible(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade300),
                    borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(8),
                    ),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _entries.length,
                    itemBuilder: (_, i) => _row(_entries[i]),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const Key('promo-audit-save-only'),
                    onPressed: () => _close(PromoAuditAction.saveOnly),
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('حفظ التعديلات فقط (بدون اعتماد)'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('promo-audit-back'),
                    onPressed: () => _close(PromoAuditAction.backToEdit),
                    icon: const Icon(Icons.edit_note_rounded),
                    label: const Text('العودة لتعديل البرنامج'),
                  ),
                  _approveButton(invalid, remaining),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _approveButton(int invalid, int remaining) {
    if (invalid > 0) {
      return Tooltip(
        message: 'صحح الأصناف ذات سعر العرض غير الصالح أولاً',
        child: FilledButton.icon(
          key: const Key('promo-audit-approve'),
          onPressed: null,
          icon: const Icon(Icons.block_rounded),
          label: Text('لا يمكن الاعتماد ($invalid سعر غير صالح)'),
        ),
      );
    }
    final clean = remaining == 0;
    return FilledButton.icon(
      key: const Key('promo-audit-approve'),
      style: FilledButton.styleFrom(
        backgroundColor: clean ? _green : const Color(0xFFD97706),
      ),
      onPressed: () => _approve(remaining),
      icon: Icon(clean ? Icons.verified_rounded : Icons.warning_amber_rounded),
      label: Text(
        clean
            ? 'اعتماد وتنشيط العرض'
            : 'اعتماد وتنشيط على أي حال ($remaining مخالفة)',
      ),
    );
  }

  Widget _pill(String text, Color color, {bool strong = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: strong ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w900,
          fontSize: 12.5,
        ),
      ),
    );
  }

  static const _flex = [2, 6, 3, 3, 4, 4, 3];

  Widget _cells(List<Widget> cells) => Row(
        children: [
          for (var i = 0; i < cells.length; i++)
            Expanded(
              flex: _flex[i],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: cells[i],
              ),
            ),
        ],
      );

  Widget _head() {
    const style = TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: _cells(const [
        Text('الصفحة', style: style),
        Text('الصنف', style: style),
        Text('سعر البيع الأساسي', style: style),
        Text('آخر سعر تكلفة', style: style),
        Text('سعر العرض', style: style),
        Text('الفرق عن التكلفة / الخصم', style: style),
        Text('', style: style),
      ]),
    );
  }

  Widget _row(_Entry e) {
    final check = e.check;
    final corrected = !check.flagged;
    final Color tint;
    final String status;
    final Color statusColor;
    if (corrected) {
      tint = _green.withValues(alpha: 0.07);
      status = 'تم التصحيح';
      statusColor = _green;
    } else if (check.isInvalid) {
      tint = _red.withValues(alpha: 0.09);
      status = 'سعر غير صالح';
      statusColor = _red;
    } else if (check.isBelowCost) {
      tint = _red.withValues(alpha: 0.05);
      status = 'أقل من التكلفة';
      statusColor = _red;
    } else {
      tint = _amber.withValues(alpha: 0.07);
      status = 'خصم غير منطقي — اشتباه خطأ إدخال';
      statusColor = _amber;
    }
    final diff = check.diffFromCost;
    final line = e.line;
    return Container(
      key: ValueKey('promo-audit-row-${line.barcode}'),
      color: tint,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: _cells([
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: ActionChip(
            visualDensity: VisualDensity.compact,
            label: Text('صفحة ${line.pageNumber}',
                style: const TextStyle(fontSize: 12)),
            onPressed: () => _close(
              PromoAuditAction.goToItem,
              barcode: line.barcode,
              page: line.pageNumber,
            ),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              line.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: line.barcode));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(content: Text('تم نسخ الباركود: ${line.barcode}')),
                );
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    line.barcode,
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.copy_rounded,
                      size: 12, color: Colors.grey.shade600),
                ],
              ),
            ),
            Text(
              status,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                color: statusColor,
              ),
            ),
          ],
        ),
        Text('${line.retailPrice.toStringAsFixed(2)} ج.م'),
        check.hasCost
            ? Text('${line.lastCost!.toStringAsFixed(2)} ج.م')
            : Text('غير مسجل', style: TextStyle(color: Colors.grey.shade500)),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SizedBox(
            width: 130,
            child: TextField(
              key: ValueKey('promo-audit-offer-${line.barcode}'),
              controller: e.ctrl,
              textAlign: TextAlign.center,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9٠-٩۰-۹.,٫]')),
              ],
              onChanged: (_) => setState(() {}),
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
              decoration: InputDecoration(
                isDense: true,
                suffixText: 'ج.م',
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                border: const OutlineInputBorder(),
                enabledBorder: OutlineInputBorder(
                  borderSide: BorderSide(color: statusColor, width: 1.2),
                ),
              ),
            ),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              diff == null
                  ? '—'
                  : '${diff > 0 ? '+' : ''}${diff.toStringAsFixed(2)} ج.م',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: diff == null
                    ? Colors.grey.shade500
                    : diff < 0
                        ? _red
                        : _green,
              ),
            ),
            Text(
              check.isInvalid
                  ? 'خصم —'
                  : 'خصم ${check.discountPercent.toStringAsFixed(1)}%',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: check.isExtreme ? _amber : Colors.grey.shade700,
              ),
            ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => _close(
              PromoAuditAction.goToItem,
              barcode: line.barcode,
              page: line.pageNumber,
            ),
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text('الذهاب للصفحة'),
          ),
        ),
      ]),
    );
  }
}
