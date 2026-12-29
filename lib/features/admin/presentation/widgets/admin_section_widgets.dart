import 'package:flutter/material.dart';

import '../../../../core/theme/app_palette.dart';
import '../../data/report_pdf_exporter.dart';
import '../../domain/reports.dart';
import 'invoice_preview_sheet.dart';
import 'order_invoice_actions.dart';

class AdminSubMenuItem {
  const AdminSubMenuItem(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// A tab's sub-menu column (at the start edge, the right in Arabic) with the
/// selected section beside it. On narrow screens the menu becomes a row of
/// chips above the section.
class AdminSubMenuLayout extends StatelessWidget {
  const AdminSubMenuLayout({
    super.key,
    required this.keyPrefix,
    required this.title,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.body,
  });

  /// Items are keyed `<keyPrefix>-<index>`.
  final String keyPrefix;
  final String title;
  final List<AdminSubMenuItem> items;
  final int selected;
  final ValueChanged<int> onSelected;
  final Widget body;

  static const menuWidth = 220.0;
  static const wideMinWidth = 760.0;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth >= wideMinWidth) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              key: Key('$keyPrefix-menu'),
              width: menuWidth,
              child: Material(
                color: palette.card,
                child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        color: palette.muted,
                      ),
                    ),
                  ),
                  for (var i = 0; i < items.length; i++)
                    ListTile(
                      key: Key('$keyPrefix-$i'),
                      dense: true,
                      leading: Icon(items[i].icon,
                          color: i == selected ? palette.accent : palette.muted),
                      title: Text(
                        items[i].label,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: i == selected ? palette.accent : palette.muted,
                        ),
                      ),
                      selected: i == selected,
                      selectedTileColor: palette.accent.withValues(alpha: 0.1),
                      onTap: () => onSelected(i),
                    ),
                ],
                ),
              ),
            ),
            VerticalDivider(width: 1, color: palette.border),
            Expanded(child: body),
          ],
        );
      }
      return Column(
        children: [
          Container(
            key: Key('$keyPrefix-menu'),
            height: 52,
            color: palette.card,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              children: [
                for (var i = 0; i < items.length; i++)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ChoiceChip(
                      key: Key('$keyPrefix-$i'),
                      avatar: Icon(items[i].icon, size: 16),
                      label: Text(items[i].label),
                      selected: i == selected,
                      showCheckmark: false,
                      onSelected: (_) => onSelected(i),
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(child: body),
        ],
      );
    });
  }
}

/// A section's title row, with optional [actions] at the far end.
class AdminSectionHeader extends StatelessWidget {
  const AdminSectionHeader({
    super.key,
    required this.title,
    this.actions = const [],
  });

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Text(title,
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
          if (actions.isNotEmpty)
            Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions),
        ],
      ),
    );
  }
}

/// «لا تملك صلاحية …» in place of a section.
class AdminLockedSection extends StatelessWidget {
  const AdminLockedSection({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      key: const Key('admin-locked-section'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lock_outline_rounded, size: 44, color: palette.muted),
          const SizedBox(height: 10),
          Text(message,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: palette.muted)),
        ],
      ),
    );
  }
}

/// Centered grey message (empty states, hints, errors).
class AdminMessage extends StatelessWidget {
  const AdminMessage(this.text, {super.key, this.icon});

  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 40, color: palette.muted),
              const SizedBox(height: 8),
            ],
            Text(text,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontWeight: FontWeight.bold, color: palette.muted)),
          ],
        ),
      ),
    );
  }
}

/// Shows [message] as a snack bar.
void showAdminSnack(BuildContext context, String message,
    {bool error = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? const Color(0xFFD32F2F) : null,
    ));
}

/// «هل أنت متأكد؟» for destructive actions.
Future<bool> confirmAdminAction(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'حذف',
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w900)),
      content: Text(message),
      actions: [
        TextButton(
          key: const Key('confirm-cancel'),
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('confirm-ok'),
          style: FilledButton.styleFrom(backgroundColor: Colors.red),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

// ----------------------------------------------------------- report table

/// A report: compact summary + PDF actions over a flexible scrollable table.
class ReportResultView extends StatelessWidget {
  const ReportResultView({
    super.key,
    required this.table,
    this.canExportPdf = true,
    this.invoiceOrders = const {},
    this.onInvoiceLinked,
  });

  final ReportTable table;

  /// Order rows by id; each clickable row gets its POS invoice actions.
  final Map<String, Map<String, dynamic>> invoiceOrders;
  final ValueChanged<Map<String, dynamic>>? onInvoiceLinked;

  /// When false, hides PDF export / share / print actions.
  final bool canExportPdf;

  Future<void> _runPdf(
    BuildContext context,
    Future<void> Function(ReportTable) action,
    String okMessage,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action(table);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(okMessage)));
    } catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('تعذّر إنشاء ملف PDF: $error'),
          backgroundColor: const Color(0xFFD32F2F),
        ));
    }
  }

  String? _orderIdAt(int index) {
    final ids = table.rowOrderIds;
    if (ids == null || index < 0 || index >= ids.length) return null;
    final id = ids[index]?.trim();
    if (id == null || id.isEmpty) return null;
    return id;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final width = table.columns.fold<double>(0, (s, c) => s + c.width) + 24;

    return Column(
      key: const Key('report-result'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    table.title,
                    key: const Key('report-title'),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      color: palette.accent,
                    ),
                  ),
                  if (table.periodLabel != null &&
                      table.periodLabel!.trim().isNotEmpty)
                    Text(
                      table.periodLabel!,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: palette.muted,
                      ),
                    ),
                ],
              ),
            ),
            Text(
              'صفوف: ${table.rows.length}',
              key: const Key('report-row-count'),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: palette.muted,
                fontSize: 12.5,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // Compact summary chips + PDF actions on one strip.
        Wrap(
          key: const Key('report-summary'),
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final stat in table.summary)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: palette.accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: palette.accent.withValues(alpha: 0.22),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${stat.label}: ',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: palette.muted,
                      ),
                    ),
                    Text(
                      stat.value,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w900,
                        color: palette.accent,
                      ),
                    ),
                  ],
                ),
              ),
            if (canExportPdf) ...[
              const SizedBox(width: 4),
              FilledButton.tonalIcon(
                key: const Key('report-pdf-export'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 34),
                ),
                onPressed: () => _runPdf(
                  context,
                  ReportPdfExporter.export,
                  'تم تجهيز ملف PDF للتصدير',
                ),
                icon: const Icon(Icons.picture_as_pdf_rounded, size: 16),
                label: const Text('تصدير PDF',
                    style: TextStyle(fontWeight: FontWeight.w800)),
              ),
              OutlinedButton.icon(
                key: const Key('report-pdf-share'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 34),
                ),
                onPressed: () => _runPdf(
                  context,
                  ReportPdfExporter.share,
                  'جاهز للمشاركة',
                ),
                icon: const Icon(Icons.share_rounded, size: 16),
                label: const Text('مشاركة PDF',
                    style: TextStyle(fontWeight: FontWeight.w800)),
              ),
              OutlinedButton.icon(
                key: const Key('report-pdf-print'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 34),
                ),
                onPressed: () => _runPdf(
                  context,
                  ReportPdfExporter.print,
                  'تم فتح نافذة الطباعة',
                ),
                icon: const Icon(Icons.print_rounded, size: 16),
                label: const Text('طباعة',
                    style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: palette.surface,
              border: Border.all(color: palette.border),
              borderRadius: BorderRadius.circular(12),
            ),
            child: table.rows.isEmpty
                ? const AdminMessage('لا توجد بيانات في هذه الفترة',
                    icon: Icons.inbox_outlined)
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final tableWidth =
                          width < constraints.maxWidth ? constraints.maxWidth : width;
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: tableWidth,
                          child: Column(
                            children: [
                              Container(
                                color: palette.accent.withValues(alpha: 0.08),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 12),
                                child: Row(
                                  children: [
                                    for (final column in table.columns)
                                      _Cell(column.label, column.width,
                                          header: true),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: ListView.separated(
                                  key: const Key('report-rows'),
                                  itemCount: table.rows.length,
                                  separatorBuilder: (_, __) => Divider(
                                      height: 1, color: palette.border),
                                  itemBuilder: (context, index) {
                                    final row = table.rows[index];
                                    final key = row.isNotEmpty
                                        ? row.first
                                        : '$index';
                                    final details =
                                        table.detailRowsByKey?[key];
                                    final detailCols = table.detailColumns;
                                    final orderId = _orderIdAt(index);
                                    final clickable = orderId != null;

                                    Widget summaryRow() {
                                      final rowBody = Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12),
                                        child: Row(
                                          children: [
                                            for (var c = 0;
                                                c < table.columns.length;
                                                c++)
                                              _Cell(
                                                c < row.length ? row[c] : '',
                                                table.columns[c].width,
                                              ),
                                          ],
                                        ),
                                      );
                                      if (!clickable) return rowBody;
                                      final tap = Material(
                                        color: Colors.transparent,
                                        child: InkWell(
                                          key: Key('report-row-tap-$orderId'),
                                          mouseCursor:
                                              SystemMouseCursors.click,
                                          onTap: () => showInvoicePreviewSheet(
                                            context,
                                            orderId: orderId,
                                          ),
                                          hoverColor: palette.accent
                                              .withValues(alpha: 0.1),
                                          child: rowBody,
                                        ),
                                      );
                                      final invoiceOrder =
                                          invoiceOrders[orderId];
                                      if (invoiceOrder == null) return tap;
                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          tap,
                                          Align(
                                            alignment: AlignmentDirectional
                                                .centerStart,
                                            child: SizedBox(
                                            width: constraints.maxWidth,
                                            child: Padding(
                                              padding: const EdgeInsets
                                                  .fromLTRB(12, 0, 12, 8),
                                              child: OrderInvoiceActions(
                                                key: ValueKey(
                                                    'report-invoice-$orderId'),
                                                order: invoiceOrder,
                                                report: true,
                                                dense: true,
                                                onLinked: onInvoiceLinked,
                                              ),
                                            ),
                                          ),
                                          ),
                                        ],
                                      );
                                    }

                                    if (details == null ||
                                        detailCols == null ||
                                        details.isEmpty) {
                                      return summaryRow();
                                    }
                                    return Theme(
                                      data: Theme.of(context).copyWith(
                                        dividerColor: Colors.transparent,
                                      ),
                                      child: ExpansionTile(
                                        key: Key('report-expand-$key'),
                                        tilePadding: EdgeInsets.zero,
                                        childrenPadding: const EdgeInsets.only(
                                            bottom: 8, left: 8, right: 8),
                                        title: summaryRow(),
                                        children: [
                                          Container(
                                            width: double.infinity,
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: palette.background,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                  color: palette.border),
                                            ),
                                            child: SingleChildScrollView(
                                              scrollDirection: Axis.horizontal,
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Row(
                                                    children: [
                                                      for (final col
                                                          in detailCols)
                                                        _Cell(
                                                            col.label, col.width,
                                                            header: true),
                                                    ],
                                                  ),
                                                  for (final detail in details)
                                                    Row(
                                                      children: [
                                                        for (var c = 0;
                                                            c <
                                                                detailCols
                                                                    .length;
                                                            c++)
                                                          _Cell(
                                                            c < detail.length
                                                                ? detail[c]
                                                                : '',
                                                            detailCols[c]
                                                                .width,
                                                          ),
                                                      ],
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell(this.text, this.width, {this.header = false});

  final String text;
  final double width;
  final bool header;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: header ? 12.5 : 13,
            fontWeight: header ? FontWeight.w900 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
