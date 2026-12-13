import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/theme/app_palette.dart';
import '../../data/promo_program_service.dart';

Future<void> showItemPromoProgramDialog(
  BuildContext context, {
  List<Map<String, dynamic>> selectedProducts = const [],
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => ItemPromoProgramDialog(
      selectedProducts: selectedProducts,
    ),
  );
}

class ItemPromoProgramDialog extends StatefulWidget {
  const ItemPromoProgramDialog({
    super.key,
    this.selectedProducts = const [],
  });

  final List<Map<String, dynamic>> selectedProducts;

  @override
  State<ItemPromoProgramDialog> createState() =>
      _ItemPromoProgramDialogState();
}

class _ItemPromoProgramDialogState extends State<ItemPromoProgramDialog>
    with SingleTickerProviderStateMixin {
  final _service = PromoProgramService();
  final _descCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _lines = <PromoProgramLine>[];
  final _offerCtrls = <String, TextEditingController>{};

  late final TabController _tabs;
  DateTime _startDate = DateTime.now();
  TimeOfDay _startTime = const TimeOfDay(hour: 0, minute: 0);
  DateTime _endDate = DateTime.now().add(const Duration(days: 7));
  TimeOfDay _endTime = const TimeOfDay(hour: 23, minute: 59);

  int? _nextPromId;
  String? _savedProgramId;
  int? _confirmedPromId;
  String _statusLabel = 'غير مستخدم (بانتظار الاعتماد)';
  String _unitFilter = 'الكل';
  bool _busy = false;
  String? _banner;
  List<Map<String, dynamic>> _searchHits = [];
  List<Map<String, dynamic>> _savedPrograms = [];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _loadMeta();
    _importSelected(widget.selectedProducts);
  }

  @override
  void dispose() {
    _tabs.dispose();
    _descCtrl.dispose();
    _searchCtrl.dispose();
    for (final c in _offerCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadMeta() async {
    final next = await _service.previewNextPromId();
    if (!mounted) return;
    setState(() => _nextPromId = next);
  }

  Future<void> _loadSaved() async {
    try {
      final rows = await _service.listPrograms();
      if (!mounted) return;
      setState(() => _savedPrograms = rows);
    } catch (e) {
      _toast('تعذر تحميل البرامج: $e');
    }
  }

  void _importSelected(List<Map<String, dynamic>> rows) {
    for (final row in rows) {
      _addProductRow(row);
    }
  }

  void _addProductRow(Map<String, dynamic> row) {
    final barcode = '${row['barcode'] ?? ''}'.trim();
    if (barcode.isEmpty) return;
    if (_lines.any((l) => l.barcode == barcode)) return;
    final retail = double.tryParse('${row['price']}') ?? 0;
    if (retail <= 0) return;
    final prev = double.tryParse('${row['discount_price'] ?? ''}');
    final suggested = (prev != null && prev > 0 && prev < retail)
        ? prev
        : double.parse((retail * 0.9).toStringAsFixed(2));
    final line = PromoProgramLine(
      barcode: barcode,
      name: '${row['name'] ?? barcode}',
      itemEan: row['pos_item_ean']?.toString(),
      retailPrice: retail,
      offerPrice: suggested,
      previousOfferPrice: prev,
      pieces: int.tryParse('${row['pieces'] ?? 1}') ?? 1,
    );
    _offerCtrls[barcode] = TextEditingController(
      text: suggested.toStringAsFixed(2),
    );
    setState(() => _lines.add(line));
  }

  void _removeLine(String barcode) {
    setState(() {
      _lines.removeWhere((l) => l.barcode == barcode);
      _offerCtrls.remove(barcode)?.dispose();
    });
  }

  DateTime _combine(DateTime date, TimeOfDay time) => DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );

  Future<void> _pickDate({required bool start}) async {
    final initial = start ? _startDate : _endDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2024),
      lastDate: DateTime(2035),
    );
    if (picked == null) return;
    setState(() {
      if (start) {
        _startDate = picked;
      } else {
        _endDate = picked;
      }
    });
  }

  Future<void> _pickTime({required bool start}) async {
    final initial = start ? _startTime : _endTime;
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null) return;
    setState(() {
      if (start) {
        _startTime = picked;
      } else {
        _endTime = picked;
      }
    });
  }

  Future<void> _runSearch() async {
    final hits = await _service.searchProducts(
      query: _searchCtrl.text,
      unitFilter: _unitFilter,
    );
    if (!mounted) return;
    setState(() => _searchHits = hits);
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _save() async {
    // Sync offer controllers into lines.
    for (final line in _lines) {
      final raw = _offerCtrls[line.barcode]?.text ?? '';
      line.offerPrice = double.tryParse(raw.replaceAll(',', '')) ?? 0;
    }
    setState(() {
      _busy = true;
      _banner = null;
    });
    try {
      final id = await _service.saveDraft(
        description: _descCtrl.text,
        startAt: _combine(_startDate, _startTime),
        endAt: _combine(_endDate, _endTime),
        items: _lines,
      );
      _toast('جاري الكتابة إلى فوجيتسو عبر الجسر المحلي…');
      final saved = await _service.waitForFujitsuSave(id);
      if (!mounted) return;
      setState(() {
        _savedProgramId = id;
        _confirmedPromId = int.tryParse('${saved['fujitsu_prom_id']}');
        _statusLabel = 'غير مستخدم (بانتظار الاعتماد)';
        _banner =
            'تم حفظ البرنامج رقم #${_confirmedPromId ?? '—'} في فوجيتسو بحالة غير مستخدم';
      });
      _toast('تم الحفظ بنجاح');
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve({String? programId}) async {
    final id = programId ?? _savedProgramId;
    if (id == null) {
      _toast('احفظ البرنامج أولاً');
      return;
    }
    setState(() {
      _busy = true;
      _banner = null;
    });
    try {
      await _service.enqueueApprove(id);
      final approved = await _service.waitForApprove(id);
      final promNo = approved['fujitsu_prom_id'];
      if (!mounted) return;
      setState(() {
        _savedProgramId = id;
        _confirmedPromId = int.tryParse('$promNo');
        _statusLabel = 'معتمد ومنشط';
        _banner =
            'تم اعتماد وتنشيط البرنامج رقم #$promNo وتحديث التطبيق بنجاح — '
            'يرجى عمل (إرسال برامج الترويج لنقاط البيع) من داخل ريتيل فوجيتسو '
            'لتسميعه على الكاشير';
      });
      _toast('تم الاعتماد والتنشيط');
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final df = DateFormat('yyyy/MM/dd');
    final size = MediaQuery.sizeOf(context);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      child: SizedBox(
        width: size.width.clamp(720, 1100),
        height: size.height * 0.92,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 0),
              child: Row(
                children: [
                  const Icon(Icons.local_offer_rounded),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'ترويج صنف',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            TabBar(
              controller: _tabs,
              onTap: (i) {
                if (i == 1) _loadSaved();
              },
              tabs: const [
                Tab(text: 'إنشاء برنامج'),
                Tab(text: 'برامج الترويج المحفوظة'),
              ],
            ),
            if (_banner != null)
              Material(
                color: const Color(0xFFECFDF5),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle, color: Color(0xFF059669)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _banner!,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF065F46),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildCreator(df, palette),
                  _buildSavedList(palette),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCreator(DateFormat df, AppPalette palette) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _metaChip(
                    'رقم البرنامج',
                    _confirmedPromId?.toString() ??
                        (_nextPromId != null
                            ? 'متوقع: $_nextPromId'
                            : 'يُعيَّن عند الحفظ'),
                  ),
                  _metaChip('ت. الحركة', df.format(DateTime.now())),
                  _metaChip('نوع البرنامج', 'ترويج صنف'),
                  _metaChip('موقف التنفيذ', _statusLabel, accent: true),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _descCtrl,
                decoration: const InputDecoration(
                  labelText: 'وصف البرنامج *',
                  hintText: 'مثال: عروض نهاية الأسبوع',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  _dateTimeField(
                    label: 'تاريخ البدء',
                    value: df.format(_startDate),
                    onTap: () => _pickDate(start: true),
                  ),
                  _dateTimeField(
                    label: 'من ساعة',
                    value: _startTime.format(context),
                    onTap: () => _pickTime(start: true),
                  ),
                  _dateTimeField(
                    label: 'تاريخ النهاية',
                    value: df.format(_endDate),
                    onTap: () => _pickDate(start: false),
                  ),
                  _dateTimeField(
                    label: 'إلى ساعة',
                    value: _endTime.format(context),
                    onTap: () => _pickTime(start: false),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                'إضافة أصناف',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onSubmitted: (_) => _runSearch(),
                      decoration: const InputDecoration(
                        hintText: 'بحث بالباركود / كود الصنف / الاسم',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _unitFilter,
                    items: const [
                      DropdownMenuItem(value: 'الكل', child: Text('الكل')),
                      DropdownMenuItem(value: 'قطعة', child: Text('قطعة')),
                      DropdownMenuItem(value: 'علبة', child: Text('علبة')),
                      DropdownMenuItem(
                          value: 'كرتونة', child: Text('كرتونة')),
                    ],
                    onChanged: (v) =>
                        setState(() => _unitFilter = v ?? 'الكل'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _runSearch,
                    child: const Text('بحث'),
                  ),
                ],
              ),
              if (widget.selectedProducts.isNotEmpty) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () {
                          _importSelected(widget.selectedProducts);
                          _toast(
                            'تم استيراد ${widget.selectedProducts.length} صنف من التحديد',
                          );
                        },
                  icon: const Icon(Icons.playlist_add_check_rounded),
                  label: Text(
                    'استيراد الأصناف المحددة من إدارة المنتجات '
                    '(${widget.selectedProducts.length})',
                  ),
                ),
              ],
              if (_searchHits.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  constraints: const BoxConstraints(maxHeight: 160),
                  decoration: BoxDecoration(
                    border: Border.all(color: palette.border),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: ListView.builder(
                    itemCount: _searchHits.length,
                    itemBuilder: (context, i) {
                      final row = _searchHits[i];
                      return ListTile(
                        dense: true,
                        title: Text('${row['name']}'),
                        subtitle: Text(
                          '${row['barcode']} — ${row['price']} ج.م',
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: () {
                            setState(() => _addProductRow(row));
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'أصناف البرنامج (${_lines.length})',
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 8),
              _buildItemsTable(palette),
            ],
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              if (_busy)
                const Padding(
                  padding: EdgeInsetsDirectional.only(end: 12),
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _save,
                icon: const Icon(Icons.save_rounded),
                label: const Text('حفظ'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _busy || _savedProgramId == null
                    ? null
                    : () => _approve(),
                icon: const Icon(Icons.verified_rounded),
                label: const Text('اعتماد وتنشيط الترويج'),
              ),
              const Spacer(),
              TextButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text('إغلاق'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildItemsTable(AppPalette palette) {
    if (_lines.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(24),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          border: Border.all(color: palette.border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          'لا توجد أصناف — ابحث أو استورد من التحديد',
          style: TextStyle(color: palette.muted),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowHeight: 40,
        dataRowMinHeight: 44,
        dataRowMaxHeight: 56,
        columns: const [
          DataColumn(label: Text('م')),
          DataColumn(label: Text('الباركود')),
          DataColumn(label: Text('كود الصنف')),
          DataColumn(label: Text('إسم الصنف')),
          DataColumn(label: Text('سعر البيع')),
          DataColumn(label: Text('سعر العرض')),
          DataColumn(label: Text('%')),
          DataColumn(label: Text('سعر العرض السابق')),
          DataColumn(label: Text('الحالة')),
          DataColumn(label: Text('')),
        ],
        rows: [
          for (var i = 0; i < _lines.length; i++)
            _itemRow(i, _lines[i], palette),
        ],
      ),
    );
  }

  DataRow _itemRow(int index, PromoProgramLine line, AppPalette palette) {
    final ctrl = _offerCtrls[line.barcode]!;
    final raw = double.tryParse(ctrl.text.replaceAll(',', '')) ?? line.offerPrice;
    line.offerPrice = raw;
    final invalid = line.offerInvalid;
    return DataRow(
      color: invalid
          ? WidgetStatePropertyAll(Colors.red.withValues(alpha: 0.06))
          : null,
      cells: [
        DataCell(Text('${index + 1}')),
        DataCell(Text(line.barcode)),
        DataCell(Text(line.itemEan ?? '—')),
        DataCell(
          SizedBox(
            width: 180,
            child: Text(line.name, overflow: TextOverflow.ellipsis),
          ),
        ),
        DataCell(Text(line.retailPrice.toStringAsFixed(2))),
        DataCell(
          SizedBox(
            width: 90,
            child: TextField(
              controller: ctrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              decoration: InputDecoration(
                isDense: true,
                errorText: invalid ? '!' : null,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        DataCell(
          Text(
            invalid ? '—' : '${line.discountPercent.toStringAsFixed(1)}%',
          ),
        ),
        DataCell(
          Text(
            line.previousOfferPrice == null
                ? '—'
                : line.previousOfferPrice!.toStringAsFixed(2),
          ),
        ),
        DataCell(
          Text(
            invalid ? 'تحذير' : 'جاهز',
            style: TextStyle(
              color: invalid ? Colors.red : const Color(0xFF059669),
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        DataCell(
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.red),
            onPressed: () => _removeLine(line.barcode),
          ),
        ),
      ],
    );
  }

  Widget _buildSavedList(AppPalette palette) {
    if (_savedPrograms.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('لا برامج محفوظة بعد', style: TextStyle(color: palette.muted)),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _loadSaved,
              child: const Text('تحديث'),
            ),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: _savedPrograms.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final row = _savedPrograms[i];
        final status = '${row['status']}';
        final promId = row['fujitsu_prom_id'];
        final canApprove =
            status == 'saved_fujitsu' || status == 'pending_fujitsu';
        return ListTile(
          title: Text(
            '${row['description']}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text(
            'رقم فوجيتسو: ${promId ?? '—'} · الحالة: $status\n'
            '${row['start_at']} → ${row['end_at']}',
          ),
          isThreeLine: true,
          trailing: canApprove
              ? FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _approve(programId: '${row['id']}'),
                  child: const Text('اعتماد وتنشيط'),
                )
              : Text(
                  status == 'approved' ? 'معتمد' : status,
                  style: TextStyle(
                    color: status == 'approved'
                        ? const Color(0xFF059669)
                        : palette.muted,
                    fontWeight: FontWeight.w800,
                  ),
                ),
        );
      },
    );
  }

  Widget _metaChip(String label, String value, {bool accent = false}) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: accent
            ? palette.accent.withValues(alpha: 0.08)
            : palette.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: accent ? palette.accent : palette.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: palette.muted)),
          Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w900),
          ),
        ],
      ),
    );
  }

  Widget _dateTimeField({
    required String label,
    required String value,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: 160,
      child: InkWell(
        onTap: onTap,
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          child: Text(value),
        ),
      ),
    );
  }
}
