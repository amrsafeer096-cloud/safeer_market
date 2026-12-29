import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../data/invoice_lookup_service.dart';
import '../../domain/daily_order_number.dart';
import '../../domain/entities/order_status.dart';
import 'invoice_preview_sheet.dart';
import 'order_invoice_actions.dart';

/// Search bar + results for invoice preview inside «التقارير واليومية».
///
/// When [compact] is true, renders a dense field meant for the top filter strip
/// (results appear in a dropdown panel under the field).
class ReportInvoiceSearch extends StatefulWidget {
  const ReportInvoiceSearch({
    super.key,
    this.compact = false,
    this.widthFactor = 0.4,
    this.from,
    this.to,
  });

  final bool compact;

  /// Preferred width fraction of the parent when [compact] (0.35–0.45).
  final double widthFactor;
  final DateTime? from;
  final DateTime? to;

  @override
  State<ReportInvoiceSearch> createState() => _ReportInvoiceSearchState();
}

class _ReportInvoiceSearchState extends State<ReportInvoiceSearch> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  var _loading = false;
  Object? _error;
  List<Map<String, dynamic>> _hits = const [];
  var _allDates = false;
  var _generation = 0;

  @override
  void didUpdateWidget(ReportInvoiceSearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_allDates &&
        (oldWidget.from != widget.from || oldWidget.to != widget.to)) {
      final query = _controller.text.trim();
      if (_searchable(query)) {
        _debounce?.cancel();
        _loading = true;
        _debounce = Timer(const Duration(milliseconds: 350), () => _run(query));
      }
    }
  }

  bool _searchable(String q) =>
      q.length >= 2 || parseDailyOrderQuery(q) != null;

  void _toggleAllDates(bool value) {
    setState(() => _allDates = value);
    _onChanged(_controller.text);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    _generation++;
    final trimmed = text.trim();
    if (trimmed.length < 2 && parseDailyOrderQuery(trimmed) == null) {
      setState(() {
        _hits = const [];
        _error = null;
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    _debounce = Timer(const Duration(milliseconds: 350), () => _run(trimmed));
  }

  Future<void> _run(String query) async {
    final generation = ++_generation;
    try {
      final hits = await searchReportInvoices(
        Supabase.instance.client,
        query,
        from: _allDates ? null : widget.from,
        to: _allDates ? null : widget.to,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _hits = hits;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = error;
        _loading = false;
        _hits = const [];
      });
    }
  }

  String _statusLabel(Object? raw) {
    final status = OrderStatus.normalize('${raw ?? ''}');
    return switch (status) {
      'pending' => 'جديد',
      'preparing' => 'تحضير',
      'ready_for_delivery' => 'للطيار',
      'out_for_delivery' => 'توصيل',
      'delivered' => 'مكتمل',
      'cancelled' => 'ملغي',
      _ => status,
    };
  }

  Widget _field({required bool dense}) {
    final query = _controller.text.trim();
    return TextField(
      key: const Key('report-invoice-search-field'),
      controller: _controller,
      focusNode: _focus,
      onChanged: _onChanged,
      textInputAction: TextInputAction.search,
      onSubmitted: (value) {
        _debounce?.cancel();
        final submitted = value.trim();
        if (submitted.length >= 2 || parseDailyOrderQuery(submitted) != null) {
          _run(submitted);
        }
      },
      style: TextStyle(fontSize: dense ? 13 : 14, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        hintText: 'الاسم، كود العميل، الهاتف، رقم الطلب، ID، أو رقم فاتورة السيستم',
        isDense: true,
        contentPadding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: dense ? 10 : 12,
        ),
        prefixIcon: const Icon(Icons.receipt_long_rounded, size: 20),
        suffixIcon: query.isEmpty
            ? (_loading
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : null)
            : IconButton(
                tooltip: 'مسح',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  _debounce?.cancel();
                  _generation++;
                  _controller.clear();
                  setState(() {
                    _hits = const [];
                    _error = null;
                    _loading = false;
                  });
                },
                icon: const Icon(Icons.clear_rounded, size: 18),
              ),
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _resultsList(AppPalette palette, {required double maxHeight}) {
    final query = _controller.text.trim();
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          'تعذّر البحث: $_error',
          style: TextStyle(color: Colors.red.shade700, fontSize: 12),
        ),
      );
    }
    if (!_loading &&
        (query.length >= 2 || parseDailyOrderQuery(query) != null) &&
        _hits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              _allDates ? 'لا توجد نتائج' : 'لا توجد نتائج في الفترة المحددة',
              style: TextStyle(color: palette.muted, fontSize: 12.5),
            ),
            if (!_allDates)
              TextButton(
                key: const Key('report-search-all-dates-empty'),
                onPressed: () => _toggleAllDates(true),
                child: const Text('ابحث في كل التواريخ'),
              ),
          ],
        ),
      );
    }
    if (_hits.isEmpty) return const SizedBox.shrink();

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Material(
        color: palette.surface,
        elevation: widget.compact ? 3 : 0,
        borderRadius: BorderRadius.circular(10),
        child: ListView.separated(
          key: const Key('report-invoice-results'),
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: _hits.length,
          separatorBuilder: (_, __) =>
              Divider(height: 1, color: palette.border),
          itemBuilder: (context, index) {
            final order = _hits[index];
            final name =
                (order['customer_name']?.toString().trim().isNotEmpty ?? false)
                    ? order['customer_name'].toString()
                    : 'عميل';
            final phone = (order['customer_phone'] ?? '').toString().trim();
            final when = DateTime.tryParse('${order['created_at']}');
            final whenLabel = when == null
                ? ''
                : DateFormat('dd/MM/yyyy HH:mm').format(when.toLocal());
            final total = switch (order['total_amount']) {
              final num n => n.toDouble(),
              final String t => double.tryParse(t) ?? 0,
              _ => 0.0,
            };

            final code = '${order['fujitsu_customer_no'] ?? ''}'.trim();
            final tile = ListTile(
              key: Key('report-invoice-hit-${order['id']}'),
              dense: true,
              visualDensity: VisualDensity.compact,
              title: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
              ),
              subtitle: Text(
                [
                  dailyOrderBadge(order),
                  if (code.isNotEmpty) 'كود $code',
                  if (phone.isNotEmpty) phone,
                  _statusLabel(order['status']),
                  if (whenLabel.isNotEmpty) whenLabel,
                ].join(' • '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: palette.muted),
              ),
              trailing: Text(
                AppCurrency.of(total),
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: palette.accent,
                  fontSize: 13,
                ),
              ),
              onTap: () {
                showInvoicePreviewSheet(
                  context,
                  orderId: '${order['id']}',
                );
              },
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                tile,
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: OrderInvoiceActions(
                    key: ValueKey('hit-invoice-${order['id']}'),
                    order: order,
                    report: true,
                    dense: true,
                    onLinked: (linked) => setState(() {
                      _hits = [
                        for (final h in _hits)
                          '${h['id']}' == '${order['id']}'
                              ? {...h, ...linked}
                              : h,
                      ];
                    }),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _scopeChip() => Align(
        alignment: AlignmentDirectional.centerStart,
        child: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: FilterChip(
            key: const Key('report-search-all-dates'),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            avatar: _allDates
                ? null
                : const Icon(Icons.history_rounded, size: 16),
            label: const Text(
              'بحث في كل التواريخ',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
            ),
            selected: _allDates,
            onSelected: _toggleAllDates,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    if (widget.compact) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = (constraints.maxWidth * widget.widthFactor)
              .clamp(220.0, 520.0);
          return SizedBox(
            key: const Key('report-invoice-search'),
            width: width,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _field(dense: true),
                _scopeChip(),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                if (_hits.isNotEmpty ||
                    _error != null ||
                    (!_loading && _searchable(_controller.text.trim())))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: _resultsList(palette, maxHeight: 260),
                  ),
              ],
            ),
          );
        },
      );
    }

    return Container(
      key: const Key('report-invoice-search'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'بحث عن فاتورة',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              color: palette.accent,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'ابحث باسم العميل أو رقم التليفون أو رقم الطلب / الفاتورة',
            style: TextStyle(fontSize: 12, color: palette.muted),
          ),
          const SizedBox(height: 8),
          _field(dense: false),
          _scopeChip(),
          if (_loading) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(minHeight: 2),
          ],
          _resultsList(palette, maxHeight: 320),
        ],
      ),
    );
  }
}
