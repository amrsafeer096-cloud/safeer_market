import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../../core/web/web_file_download.dart';
import '../../../../core/web/web_image_paste.dart';
import '../../data/magazine_project_store.dart';
import '../../data/promo_magazine_studio_models.dart';
import '../../data/promo_program_service.dart';
import '../../domain/product_search_filter.dart';
import '../widgets/magazine_program_sources.dart';
import '../widgets/magazine_shelf_mapper.dart';
import '../widgets/promotional_magazine_generator.dart';
import '../widgets/shelf_label_layout.dart';
import '../widgets/shelf_label_tag.dart';

/// Test seam: list / load programs and photos without Supabase.
class ShelfLabelsDeps {
  const ShelfLabelsDeps({
    this.listPrograms,
    this.loadProgram,
    this.fetchImages,
    this.listProjects,
    this.loadProject,
  });

  final Future<List<PromoProgramFilterOption>> Function()? listPrograms;
  final Future<MagazineProgramSource?> Function(String id)? loadProgram;
  final Future<Map<String, String>> Function(
    Iterable<String> barcodes,
    Map<String, String> itemEans,
  )? fetchImages;
  final Future<List<MagazineProjectSummary>> Function()? listProjects;
  final Future<MagazineProject?> Function(String id)? loadProject;
}

Future<void> openShelfLabels(
  BuildContext context, {
  Map<String, dynamic>? magazineState,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ShelfLabelsScreen(magazineState: magazineState),
    ),
  );
}

class ShelfLabelsScreen extends StatefulWidget {
  const ShelfLabelsScreen({
    super.key,
    this.deps = const ShelfLabelsDeps(),
    this.magazineState,
  });

  final ShelfLabelsDeps deps;

  /// Live or saved magazine `state_json`. Loaded with the shared card mapper.
  final Map<String, dynamic>? magazineState;

  @override
  State<ShelfLabelsScreen> createState() => _ShelfLabelsScreenState();
}

class _ShelfItem {
  _ShelfItem({
    required this.id,
    required this.programId,
    required this.programLabel,
    required this.pageNumber,
    required this.pageName,
    required this.barcode,
    required this.title,
    required this.retail,
    required this.offer,
    required this.weighted,
    required this.endAt,
    this.imageUrl,
  });

  final String id;
  final String programId;
  final String programLabel;
  final int pageNumber;
  final String pageName;
  final String barcode;
  String title;
  double retail;
  double offer;
  final bool weighted;
  final DateTime? endAt;
  String? imageUrl;
  Uint8List? imageBytes;
  List<String> imageUrls = const [];
  List<Uint8List> imageBytesList = const [];
  bool selected = true;
  int copies = 1;
  bool showImage = true;
  PromoWeightUnit? weightUnit;
  String? customWeight;
  bool hideWeight = false;
  PromoPriceRounding rounding = PromoPriceRounding.none;

  String get deptKey => '$programId:$pageNumber';

  String get deptLabel {
    final name = pageName.trim();
    final base = name.isEmpty ? 'صفحة $pageNumber' : name;
    if (programId == 'magazine') return 'ص $pageNumber • $base';
    return base;
  }

  String? get weightLabel {
    if (hideWeight) return null;
    final custom = customWeight?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return weightUnit?.label;
  }

  double get shelfOffer {
    final unit = weightUnit;
    if (unit == null) return offer;
    return promoWeightPrice(offer, unit, rounding);
  }

  double? get shelfOld {
    final unit = weightUnit;
    if (retail <= offer) return null;
    if (unit == null) return retail;
    return promoWeightPrice(retail, unit, rounding);
  }
}

enum _ShelfSort { pages, alpha, price }

class _ShelfLabelsScreenState extends State<ShelfLabelsScreen> {
  static const _pageW = 794.0;
  static const _pageH = 1123.0;
  static const _captureRatio = 2.5;

  final _search = TextEditingController();
  final _customW = TextEditingController(text: '8');
  final _customH = TextEditingController(text: '5');
  final _dateText = TextEditingController();

  final _programs = <MagazineProgramSource>[];
  final _items = <_ShelfItem>[];
  final _hiddenPages = <String>{};

  var _loading = false;
  String? _error;
  var _preset = ShelfSizePreset.eight;
  var _template = ShelfTagTemplate.classic;
  var _accent = const Color(0xFFE31E24);
  var _showPhoto = true;
  var _showOld = true;
  var _savings = ShelfSavingsMode.amount;
  var _showLogo = true;
  var _showBarcode = true;
  var _showDate = false;
  var _cutLines = true;
  var _sheetHeader = true;
  var _deptSheets = false;
  var _keepMerged = true;
  Map<String, dynamic>? _magazineState;
  var _sort = _ShelfSort.pages;
  var _sheetIndex = 0;
  var _zoom = 0; // 0 fit, 1 100%, 2 125%
  String? _editingId;
  String? _progress;
  var _exporting = false;
  VoidCallback? _stopPaste;
  List<MagazineProjectSummary> _projects = const [];
  String? _linkedProjectId;

  @override
  void initState() {
    super.initState();
    _stopPaste = WebImagePaste.listen(_onPaste);
    unawaited(_loadProjects());
    final magazine = widget.magazineState;
    if (magazine != null) {
      _magazineState = magazine;
      _applyMagazineLabels();
    }
  }

  @override
  void dispose() {
    _stopPaste?.call();
    _search.dispose();
    _customW.dispose();
    _customH.dispose();
    _dateText.dispose();
    super.dispose();
  }

  Future<void> _loadProjects() async {
    try {
      final list = widget.deps.listProjects ?? MagazineProjectRepository.active.list;
      final projects = await list();
      if (mounted) setState(() => _projects = projects);
    } catch (_) {}
  }

  List<_ShelfItem> get _visibleItems {
    final q = _search.text.trim();
    final list = [
      for (final item in _items)
        if (!_hiddenPages.contains(item.deptKey) &&
            (q.isEmpty ||
                arabicSearchContains(item.title, q) ||
                arabicSearchContains(item.barcode, q)))
          item,
    ];
    _sortItems(list);
    return list;
  }

  /// Selected tags for print. Search only filters the side list, so a lookup
  /// never drops the other checked items from the sheets.
  List<_ShelfItem> get _printItems {
    final list = [
      for (final item in _items)
        if (!_hiddenPages.contains(item.deptKey) && item.selected) item,
    ];
    _sortItems(list);
    if (!_deptSheets || _sort == _ShelfSort.pages) return list;
    final groups = <String, List<_ShelfItem>>{};
    for (final item in list) {
      groups.putIfAbsent(item.deptKey, () => []).add(item);
    }
    return [for (final group in groups.values) ...group];
  }

  void _sortItems(List<_ShelfItem> list) {
    switch (_sort) {
      case _ShelfSort.pages:
        break;
      case _ShelfSort.alpha:
        list.sort((a, b) => a.title.compareTo(b.title));
      case _ShelfSort.price:
        list.sort((a, b) => a.shelfOffer.compareTo(b.shelfOffer));
    }
  }

  List<_ShelfItem> get _printTags {
    final out = <_ShelfItem>[];
    for (final item in _printItems) {
      for (var i = 0; i < item.copies; i++) {
        out.add(item);
      }
    }
    return out;
  }

  ShelfSheetGrid get _grid => shelfSheetGrid(
        preset: _preset,
        customWidthCm: double.tryParse(_latin(_customW.text)) ?? 8,
        customHeightCm: double.tryParse(_latin(_customH.text)) ?? 5,
        header: _sheetHeader,
      );

  List<List<_ShelfItem?>> get _sheets => shelfPaginate(
        _printTags,
        _grid.perSheet,
        newSheetPerDept: _deptSheets,
        deptOf: (item) => item.deptKey,
      );

  static String _latin(String raw) {
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    final buf = StringBuffer();
    for (final ch in raw.trim().split('')) {
      final i = arabic.indexOf(ch);
      buf.write(i >= 0 ? '$i' : (ch == ',' || ch == '٫' ? '.' : ch));
    }
    return buf.toString();
  }

  Future<void> _pickPrograms() async {
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => _ShelfProgramPicker(
        selectedIds: [for (final p in _programs) p.id],
        listPrograms: widget.deps.listPrograms,
      ),
    );
    if (picked == null || !mounted) return;
    await _loadPrograms(picked);
  }

  Future<void> _loadPrograms(List<String> ids) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loaded = <MagazineProgramSource>[];
      for (final id in ids) {
        final loader = widget.deps.loadProgram;
        final source = loader != null
            ? await loader(id)
            : await _loadLive(id);
        if (source != null) loaded.add(source);
      }
      final eans = <String, String>{};
      for (final program in loaded) {
        for (final line in program.lines) {
          final barcode = line.barcode.trim();
          if (barcode.isEmpty) continue;
          eans[barcode] = line.itemEan?.trim() ?? '';
        }
      }
      Map<String, String> images = const {};
      try {
        final fetch = widget.deps.fetchImages;
        images = fetch != null
            ? await fetch(eans.keys, eans)
            : await PromoProgramService()
                .fetchImageUrls(eans.keys, itemEans: eans)
                .timeout(const Duration(seconds: 12));
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _programs
          ..clear()
          ..addAll(loaded);
        _items
          ..clear()
          ..addAll(_itemsFrom(loaded, images));
        _hiddenPages.clear();
        _magazineState = null;
        _sheetIndex = 0;
        _applyDefaultDate();
      });
      if (_linkedProjectId != null) {
        await _importMagazine(_linkedProjectId!);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذّر تحميل البرامج: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<MagazineProgramSource?> _loadLive(String id) async {
    final snapshot = await PromoProgramService().loadSnapshot(id);
    return snapshot == null ? null : MagazineProgramSource.fromSnapshot(snapshot);
  }

  List<_ShelfItem> _itemsFrom(
    List<MagazineProgramSource> programs,
    Map<String, String> images,
  ) {
    final out = <_ShelfItem>[];
    final seen = <String>{};
    for (final program in programs) {
      for (final line in PromoProgramPages.inPageOrder(program.lines)) {
        if (line.offerInvalid) continue;
        final id = '${program.id}:${magazineLineId(line)}';
        if (!seen.add(id)) continue;
        final unit = line.unit;
        final weighted = unit.contains('وزن') ||
            unit.contains('كيلو') ||
            unit.contains('كجم') ||
            line.name.contains('وزن');
        final pageName = program.pageNames[line.pageNumber] ?? '';
        out.add(_ShelfItem(
          id: id,
          programId: program.id,
          programLabel: program.shortLabel,
          pageNumber: line.pageNumber,
          pageName: pageName,
          barcode: line.barcode,
          title: line.name,
          retail: line.retailPrice,
          offer: line.offerPrice,
          weighted: weighted,
          endAt: program.endAt,
          imageUrl: images[line.barcode.trim()],
        )..weightUnit = weighted ? PromoWeightUnit.kg1 : null);
      }
    }
    return out;
  }

  void _applyDefaultDate() {
    DateTime? end;
    for (final p in _programs) {
      final e = p.endAt;
      if (e == null) continue;
      if (end == null || e.isBefore(end)) end = e;
    }
    if (end != null && _dateText.text.trim().isEmpty) {
      _dateText.text = 'حتى ${end.day}/${end.month}';
      _showDate = true;
    }
  }

  Future<void> _importMagazine(String projectId) async {
    setState(() => _loading = true);
    try {
      final loader = widget.deps.loadProject;
      final project = loader != null
          ? await loader(projectId)
          : await MagazineProjectRepository.active.load(projectId);
      if (project == null) throw StateError('المشروع غير موجود');
      var state = project.state;
      if (widget.deps.loadProject == null) {
        state = await MagazineAssetCodec(MagazineProjectRepository.active)
            .hydrate(state);
      }
      if (state['studio'] is! Map) return;
      if (!mounted) return;
      setState(() {
        _linkedProjectId = projectId;
        _magazineState = state;
        _keepMerged = true;
        _applyMagazineLabels();
        _sheetIndex = 0;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذّر استيراد المجلة: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _applyMagazineLabels() {
    final state = _magazineState;
    if (state == null) return;
    final labels = magazineShelfLabels(
      magazineShelfSourceFromState(state),
      keepMerged: _keepMerged,
    );
    _programs.clear();
    _hiddenPages.clear();
    _items
      ..clear()
      ..addAll([
        for (final label in labels)
          _ShelfItem(
            id: label.id,
            programId: 'magazine',
            programLabel: 'المجلة',
            pageNumber: label.pageNumber,
            pageName: label.pageName,
            barcode: label.barcode,
            title: label.title,
            retail: label.oldPrice ?? label.offer,
            offer: label.baseOffer,
            weighted: label.weighted,
            endAt: null,
            imageUrl: label.imageUrls.isEmpty ? null : label.imageUrls.first,
          )
            ..offer = label.weightUnit == null ? label.offer : label.baseOffer
            ..retail = label.oldPrice == null
                ? (label.weightUnit == null ? label.offer : label.baseOffer)
                : (label.weightUnit == null
                    ? label.oldPrice!
                    : (label.baseOld ?? label.oldPrice!))
            ..weightUnit = label.weightUnit
            ..customWeight = label.weightLabel
            ..hideWeight = label.weightLabel == null
            ..rounding = label.rounding
            ..imageUrls = label.imageUrls
            ..imageBytesList = label.imageBytes
            ..imageBytes =
                label.imageBytes.isEmpty ? null : label.imageBytes.first
            ..imageUrl =
                label.imageUrls.isEmpty ? null : label.imageUrls.first,
      ]);
  }

  void _onPaste(Uint8List bytes) {
    final id = _editingId;
    if (id == null || !mounted) return;
    final item = _itemById(id);
    if (item == null) return;
    setState(() {
      item.imageBytes = bytes;
      item.imageBytesList = [bytes];
      item.imageUrls = const [];
      item.showImage = true;
    });
  }

  _ShelfItem? _itemById(String id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  Future<void> _editItem(_ShelfItem item) async {
    _editingId = item.id;
    final title = TextEditingController(text: item.title);
    final offer = TextEditingController(text: item.offer.toStringAsFixed(2));
    final old = TextEditingController(text: item.retail.toStringAsFixed(2));
    var weight = item.weightUnit;
    var showImage = item.showImage;
    final originalBytes = item.imageBytes;
    Uint8List? pickedBytes = originalBytes;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            key: const Key('shelf-tag-editor'),
            title: const Text('تعديل الملصق'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    key: const Key('shelf-edit-title'),
                    controller: title,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'الوصف',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: offer,
                          decoration: const InputDecoration(
                            labelText: 'سعر العرض',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: old,
                          decoration: const InputDecoration(
                            labelText: 'السعر قبل',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final unit in PromoWeightUnit.values)
                        ChoiceChip(
                          key: Key('shelf-weight-${unit.name}'),
                          label: Text(unit.label),
                          selected: weight == unit,
                          onSelected: (_) => setLocal(() => weight = unit),
                        ),
                      ChoiceChip(
                        label: const Text('قطعة'),
                        selected: weight == null,
                        onSelected: (_) => setLocal(() => weight = null),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('إظهار صورة المنتج'),
                    value: showImage,
                    onChanged: (v) => setLocal(() => showImage = v),
                  ),
                  const Text(
                    'الصق صورة بـ Ctrl+V أو اختر ملفاً — التعديل لهذا الملصق فقط',
                    style: TextStyle(fontSize: 12),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final file = await FilePicker.pickFile(
                        type: FileType.custom,
                        allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
                      );
                      if (file == null) return;
                      final bytes = await file.readAsBytes();
                      if (bytes.isEmpty) return;
                      pickedBytes = bytes;
                      setLocal(() => showImage = true);
                    },
                    icon: const Icon(Icons.folder_open_rounded, size: 16),
                    label: const Text('اختيار صورة'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('shelf-edit-save'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حفظ'),
              ),
            ],
          ),
        ),
      ),
    );
    _editingId = null;
    if (saved != true || !mounted) {
      item.imageBytes = originalBytes;
      title.dispose();
      offer.dispose();
      old.dispose();
      return;
    }
    setState(() {
      item.title = title.text.trim().isEmpty ? item.title : title.text.trim();
      item.offer = parseSellingPrice(offer.text) ?? item.offer;
      item.retail = parseSellingPrice(old.text) ?? item.retail;
      item.weightUnit = weight;
      if (weight != null) item.customWeight = null;
      item.showImage = showImage;
      // Ctrl+V writes the item directly; a picked file wins only when chosen.
      if (!identical(pickedBytes, originalBytes)) {
        item.imageBytes = pickedBytes;
        final picked = pickedBytes;
        item.imageBytesList = picked == null ? const [] : [picked];
        item.imageUrls = const [];
      }
    });
    title.dispose();
    offer.dispose();
    old.dispose();
  }

  ShelfTagData _tagData(_ShelfItem item) {
    final date = _showDate ? _dateText.text.trim() : '';
    return ShelfTagData(
      id: item.id,
      title: item.title,
      offer: item.shelfOffer,
      oldPrice: _showOld ? item.shelfOld : null,
      barcode: item.barcode,
      imageUrl: item.imageUrl,
      imageBytes: item.imageBytes,
      imageUrls: item.imageUrls,
      imageBytesList: item.imageBytesList,
      weightLabel: item.weightLabel,
      validUntil: date.isEmpty ? null : date,
      showImage: _showPhoto && item.showImage,
    );
  }

  Widget _sheet(List<_ShelfItem?> slots, int sheetNo, int sheetCount) {
    final grid = _grid;
    final mm = _pageW / shelfA4WidthMm;
    final dept = slots.whereType<_ShelfItem>().map((e) => e.deptLabel).toSet();
    final header = dept.length == 1
        ? 'سفير ماركت — ${dept.first} | ورقة ${sheetNo + 1} من $sheetCount'
        : 'سفير ماركت — ملصقات الرفوف | ورقة ${sheetNo + 1} من $sheetCount';
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SizedBox(
        width: _pageW,
        height: _pageH,
        child: ColoredBox(
          color: Colors.white,
          child: Stack(
            children: [
              if (_sheetHeader)
                Positioned(
                  top: 8,
                  left: 16,
                  right: 16,
                  child: Text(
                    header,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF475569),
                    ),
                  ),
                ),
              for (var i = 0; i < slots.length; i++)
                if (slots[i] != null)
                  Positioned(
                    left: (grid.originXmm +
                            (i % grid.cols) * (grid.tagWmm + grid.gapMm)) *
                        mm,
                    top: (grid.originYmm +
                            (i ~/ grid.cols) * (grid.tagHmm + grid.gapMm)) *
                        mm,
                    width: grid.tagWmm * mm,
                    height: grid.tagHmm * mm,
                    child: GestureDetector(
                      onTap: _exporting
                          ? null
                          : () => unawaited(_editItem(slots[i]!)),
                      child: ShelfLabelTag(
                        data: _tagData(slots[i]!),
                        style: ShelfTagStyle(
                          template: _template,
                          accent: _accent,
                          showOldPrice: _showOld,
                          savings: _savings,
                          showLogo: _showLogo,
                          showBarcode: _showBarcode,
                          showDate: _showDate,
                          compact: grid.cols >= 3,
                        ),
                      ),
                    ),
                  ),
              if (_cutLines)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter:
                          _CutPainter(grid: grid, mm: mm, slots: slots.length),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<Uint8List?> _captureSheet(int index) async {
    final sheets = _sheets;
    if (index < 0 || index >= sheets.length) return null;
    final overlay = Overlay.of(context);
    final key = GlobalKey();
    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -4000,
        top: 0,
        child: Material(
          color: Colors.white,
          child: RepaintBoundary(
            key: key,
            child: _sheet(sheets[index], index, sheets.length),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    // Photos decode asynchronously; wait until the sheet has painted them.
    for (var i = 0; i < 6; i++) {
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    try {
      final boundary =
          key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final image = await boundary.toImage(pixelRatio: _captureRatio);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return bytes?.buffer.asUint8List();
    } finally {
      entry.remove();
    }
  }

  Future<void> _exportPdf() async {
    final sheets = _sheets;
    if (sheets.isEmpty || _exporting) return;
    setState(() {
      _exporting = true;
      _progress = 'جاري تجهيز ورقة 1 من ${sheets.length}...';
    });
    try {
      final doc = pw.Document();
      for (var i = 0; i < sheets.length; i++) {
        if (!mounted) return;
        setState(() => _progress = 'جاري تجهيز ورقة ${i + 1} من ${sheets.length}...');
        await Future<void>.delayed(const Duration(milliseconds: 16));
        final png = await _captureSheet(i);
        if (png == null) continue;
        final image = pw.MemoryImage(png);
        doc.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: pw.EdgeInsets.zero,
            build: (_) => pw.SizedBox(
              width: PdfPageFormat.a4.width,
              height: PdfPageFormat.a4.height,
              child: pw.Image(image, fit: pw.BoxFit.fill),
            ),
          ),
        );
      }
      setState(() => _progress = 'جاري حفظ PDF...');
      final bytes = await doc.save();
      await downloadBytesToDevice(
        Uint8List.fromList(bytes),
        filename: 'safeer-shelf-labels.pdf',
        mimeType: 'application/pdf',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذّر تصدير PDF: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _exportPng() async {
    if (_sheets.isEmpty || _exporting) return;
    setState(() {
      _exporting = true;
      _progress = 'جاري تجهيز الورقة...';
    });
    try {
      final png = await _captureSheet(_sheetIndex.clamp(0, _sheets.length - 1));
      if (png == null) return;
      await downloadBytesToDevice(
        png,
        filename: 'safeer-shelf-sheet-${_sheetIndex + 1}.png',
        mimeType: 'image/png',
      );
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final sheets = _sheets;
    final safeSheet = sheets.isEmpty ? 0 : _sheetIndex.clamp(0, sheets.length - 1);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        key: const Key('shelf-labels-screen'),
        backgroundColor: const Color(0xFFF4F6F8),
        appBar: AppBar(
          title: const Text('ملصقات الرفوف'),
          actions: [
            TextButton.icon(
              key: const Key('shelf-export-png'),
              onPressed: sheets.isEmpty || _exporting ? null : _exportPng,
              icon: const Icon(Icons.image_outlined),
              label: const Text('تصدير هذه الورقة PNG'),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              key: const Key('shelf-export-pdf'),
              onPressed: sheets.isEmpty || _exporting ? null : _exportPdf,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('تصدير PDF للطباعة A4'),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 300, child: _controls()),
                const VerticalDivider(width: 1),
                Expanded(child: _preview(sheets, safeSheet)),
                const VerticalDivider(width: 1),
                SizedBox(width: 320, child: _itemsPane()),
              ],
            ),
            if (_loading || _progress != null)
              ColoredBox(
                color: const Color(0x66000000),
                child: Center(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 10),
                          Text(_progress ?? 'جاري التحميل…'),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        FilledButton.icon(
          key: const Key('shelf-pick-programs'),
          onPressed: _loading ? null : _pickPrograms,
          icon: const Icon(Icons.playlist_add_check_rounded),
          label: Text(_programs.isEmpty
              ? '+ اختيار برامج العروض'
              : 'البرامج: ${_programs.length}'),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: const TextStyle(color: Color(0xFFDC2626))),
          ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          key: ValueKey('shelf-magazine-${_linkedProjectId ?? ''}'),
          initialValue: _linkedProjectId ?? '',
          decoration: const InputDecoration(
            labelText: 'استيراد من مجلة محفوظة',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          items: [
            const DropdownMenuItem(value: '', child: Text('بدون مجلة')),
            for (final p in _projects)
              DropdownMenuItem(value: p.id, child: Text(p.title)),
          ],
          onChanged: (id) {
            if (id == null || id.isEmpty) {
              setState(() => _linkedProjectId = null);
              return;
            }
            unawaited(_importMagazine(id));
          },
        ),
        if (_magazineState != null)
          SwitchListTile(
            key: const Key('shelf-keep-merged'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('إبقاء الأصناف المدمجة كما هي في المجلة'),
            subtitle: Text(_keepMerged
                ? 'ملصق واحد لكل كارت في المجلة'
                : 'فك الأصناف المدمجة لملصق منفصل لكل صنف'),
            value: _keepMerged,
            onChanged: (v) => setState(() {
              _keepMerged = v;
              _applyMagazineLabels();
              _sheetIndex = 0;
            }),
          ),
        const SizedBox(height: 12),
        const Text('مقاس الملصق', style: TextStyle(fontWeight: FontWeight.w900)),
        RadioGroup<ShelfSizePreset>(
          groupValue: _preset,
          onChanged: (v) => setState(() {
            _preset = v ?? _preset;
            _sheetIndex = 0;
          }),
          child: Column(
            children: [
              for (final preset in ShelfSizePreset.values)
                RadioListTile<ShelfSizePreset>(
                  key: Key('shelf-size-${preset.name}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(preset.label, style: const TextStyle(fontSize: 13)),
                  value: preset,
                ),
            ],
          ),
        ),
        if (_preset == ShelfSizePreset.custom)
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('shelf-custom-w'),
                  controller: _customW,
                  decoration: const InputDecoration(
                    labelText: 'العرض سم',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() => _sheetIndex = 0),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('shelf-custom-h'),
                  controller: _customH,
                  decoration: const InputDecoration(
                    labelText: 'الارتفاع سم',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() => _sheetIndex = 0),
                ),
              ),
            ],
          ),
        const SizedBox(height: 8),
        const Text('القالب', style: TextStyle(fontWeight: FontWeight.w900)),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final t in ShelfTagTemplate.values)
              ChoiceChip(
                key: Key('shelf-template-${t.name}'),
                label: Text(t.label),
                selected: _template == t,
                onSelected: (_) => setState(() => _template = t),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          children: [
            for (final c in const [
              Color(0xFFE31E24),
              Color(0xFF0F2744),
              Color(0xFF0F6A43),
              Color(0xFFD4A017),
              Color(0xFF111827),
            ])
              InkWell(
                onTap: () => setState(() => _accent = c),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: c,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _accent == c ? Colors.black : Colors.white,
                      width: 2,
                    ),
                  ),
                ),
              ),
            TextButton(
              onPressed: () async {
                final picked = await showAdminHsvColorPicker(
                  context,
                  initial: _accent,
                );
                if (picked != null && mounted) setState(() => _accent = picked);
              },
              child: const Text('لون مخصص'),
            ),
          ],
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('إظهار صورة المنتج'),
          value: _showPhoto,
          onChanged: (v) => setState(() => _showPhoto = v),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('إظهار السعر قبل العرض'),
          value: _showOld,
          onChanged: (v) => setState(() => _showOld = v),
        ),
        const Text('شارة التوفير'),
        Wrap(
          spacing: 6,
          children: [
            ChoiceChip(
              label: const Text('قيمة ج.م'),
              selected: _savings == ShelfSavingsMode.amount,
              onSelected: (_) => setState(() => _savings = ShelfSavingsMode.amount),
            ),
            ChoiceChip(
              label: const Text('نسبة %'),
              selected: _savings == ShelfSavingsMode.percent,
              onSelected: (_) => setState(() => _savings = ShelfSavingsMode.percent),
            ),
            ChoiceChip(
              label: const Text('إخفاء'),
              selected: _savings == ShelfSavingsMode.hidden,
              onSelected: (_) => setState(() => _savings = ShelfSavingsMode.hidden),
            ),
          ],
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('إظهار شعار سفير'),
          value: _showLogo,
          onChanged: (v) => setState(() => _showLogo = v),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('إظهار الباركود الصغير للرف'),
          value: _showBarcode,
          onChanged: (v) => setState(() => _showBarcode = v),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('إظهار تاريخ انتهاء العرض'),
          value: _showDate,
          onChanged: (v) => setState(() => _showDate = v),
        ),
        TextField(
          controller: _dateText,
          decoration: const InputDecoration(
            labelText: 'نص التاريخ',
            hintText: 'العرض ساري حتى 5/1/2027',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          onChanged: (_) => setState(() {}),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('خطوط القص'),
          value: _cutLines,
          onChanged: (v) => setState(() => _cutLines = v),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('عنوان القسم أعلى ورقة A4'),
          value: _sheetHeader,
          onChanged: (v) => setState(() => _sheetHeader = v),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('بدء كل صفحة/قسم في ورقة A4 جديدة'),
          value: _deptSheets,
          onChanged: (v) => setState(() {
            _deptSheets = v;
            _sheetIndex = 0;
          }),
        ),
        const SizedBox(height: 6),
        const Text('ترتيب الكروت'),
        Wrap(
          spacing: 6,
          children: [
            ChoiceChip(
              label: const Text('حسب صفحات البرنامج'),
              selected: _sort == _ShelfSort.pages,
              onSelected: (_) => setState(() => _sort = _ShelfSort.pages),
            ),
            ChoiceChip(
              label: const Text('أبجدي'),
              selected: _sort == _ShelfSort.alpha,
              onSelected: (_) => setState(() => _sort = _ShelfSort.alpha),
            ),
            ChoiceChip(
              label: const Text('حسب السعر'),
              selected: _sort == _ShelfSort.price,
              onSelected: (_) => setState(() => _sort = _ShelfSort.price),
            ),
          ],
        ),
      ],
    );
  }

  Widget _preview(List<List<_ShelfItem?>> sheets, int safeSheet) {
    final count = _printTags.length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: safeSheet <= 0
                    ? null
                    : () => setState(() => _sheetIndex = safeSheet - 1),
                child: const Text('السابق'),
              ),
              Text(
                sheets.isEmpty
                    ? 'اختر برامج العروض لعرض الملصقات'
                    : 'ورقة ${safeSheet + 1} من ${sheets.length} ($count ملصق)',
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              TextButton(
                onPressed: safeSheet >= sheets.length - 1
                    ? null
                    : () => setState(() => _sheetIndex = safeSheet + 1),
                child: const Text('التالي'),
              ),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('ملاءمة')),
                  ButtonSegment(value: 1, label: Text('100%')),
                  ButtonSegment(value: 2, label: Text('125%')),
                ],
                selected: {_zoom},
                onSelectionChanged: (v) => setState(() => _zoom = v.first),
              ),
            ],
          ),
        ),
        Expanded(
          child: sheets.isEmpty
              ? const Center(child: Text('لا توجد ملصقات للعرض'))
              : LayoutBuilder(
                  builder: (context, box) {
                    final fit = (box.maxWidth / _pageW)
                        .clamp(0.2, box.maxHeight / _pageH);
                    final scale = switch (_zoom) {
                      1 => 1.0,
                      2 => 1.25,
                      _ => fit,
                    };
                    return InteractiveViewer(
                      minScale: 0.4,
                      maxScale: 2,
                      child: Center(
                        child: Transform.scale(
                          scale: scale,
                          child: _sheet(
                            sheets[safeSheet],
                            safeSheet,
                            sheets.length,
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _itemsPane() {
    final pages = <String, String>{
      for (final item in _items)
        item.deptKey: item.programId == 'magazine'
            ? item.deptLabel
            : '${item.programLabel} • ${item.deptLabel}',
    };
    final visible = _visibleItems;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            key: const Key('shelf-item-search'),
            controller: _search,
            decoration: const InputDecoration(
              hintText: 'بحث بالاسم أو الباركود',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() => _sheetIndex = 0),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              FilterChip(
                label: const Text('كل الصفحات'),
                selected: _hiddenPages.isEmpty,
                onSelected: (_) => setState(() => _hiddenPages.clear()),
              ),
              for (final e in pages.entries)
                FilterChip(
                  label: Text(
                    '${e.value} (${_items.where((item) => item.deptKey == e.key).length} ملصقات)',
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: !_hiddenPages.contains(e.key),
                  onSelected: (on) => setState(() {
                    if (on) {
                      _hiddenPages.remove(e.key);
                    } else {
                      _hiddenPages.add(e.key);
                    }
                    _sheetIndex = 0;
                  }),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: () => setState(() {
                  for (final item in visible) {
                    item.selected = true;
                  }
                }),
                child: const Text('تحديد الكل'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  for (final item in visible) {
                    item.selected = false;
                  }
                }),
                child: const Text('إلغاء الكل'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: visible.length,
            itemBuilder: (context, i) {
              final item = visible[i];
              return ListTile(
                dense: true,
                onTap: () => unawaited(_editItem(item)),
                leading: Checkbox(
                  value: item.selected,
                  onChanged: (v) => setState(() => item.selected = v ?? false),
                ),
                title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${item.shelfOffer.toStringAsFixed(2)} • ${item.deptLabel}',
                  maxLines: 1,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: item.copies <= 1
                          ? null
                          : () => setState(() => item.copies--),
                      icon: const Icon(Icons.remove, size: 16),
                    ),
                    Text('${item.copies}'),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() => item.copies++),
                      icon: const Icon(Icons.add, size: 16),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CutPainter extends CustomPainter {
  _CutPainter({required this.grid, required this.mm, required this.slots});

  final ShelfSheetGrid grid;
  final double mm;
  final int slots;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF94A3B8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    for (var i = 0; i < slots; i++) {
      final rect = Rect.fromLTWH(
        (grid.originXmm + (i % grid.cols) * (grid.tagWmm + grid.gapMm)) * mm,
        (grid.originYmm + (i ~/ grid.cols) * (grid.tagHmm + grid.gapMm)) * mm,
        grid.tagWmm * mm,
        grid.tagHmm * mm,
      );
      _dashRect(canvas, rect, paint);
      const mark = 5.0;
      canvas.drawLine(rect.topLeft, rect.topLeft + const Offset(mark, 0), paint);
      canvas.drawLine(rect.topLeft, rect.topLeft + const Offset(0, mark), paint);
      canvas.drawLine(rect.topRight, rect.topRight + const Offset(-mark, 0), paint);
      canvas.drawLine(rect.topRight, rect.topRight + const Offset(0, mark), paint);
      canvas.drawLine(rect.bottomLeft, rect.bottomLeft + const Offset(mark, 0), paint);
      canvas.drawLine(rect.bottomLeft, rect.bottomLeft + const Offset(0, -mark), paint);
      canvas.drawLine(rect.bottomRight, rect.bottomRight + const Offset(-mark, 0), paint);
      canvas.drawLine(rect.bottomRight, rect.bottomRight + const Offset(0, -mark), paint);
    }
  }

  void _dashRect(Canvas canvas, Rect rect, Paint paint) {
    const dash = 4.0;
    const gap = 3.0;
    void line(Offset a, Offset b) {
      final d = b - a;
      final len = d.distance;
      if (len == 0) return;
      final dir = d / len;
      var t = 0.0;
      while (t < len) {
        final end = (t + dash).clamp(0, len).toDouble();
        canvas.drawLine(a + dir * t, a + dir * end, paint);
        t += dash + gap;
      }
    }

    line(rect.topLeft, rect.topRight);
    line(rect.topRight, rect.bottomRight);
    line(rect.bottomRight, rect.bottomLeft);
    line(rect.bottomLeft, rect.topLeft);
  }

  @override
  bool shouldRepaint(covariant _CutPainter oldDelegate) => true;
}

class _ShelfProgramPicker extends StatefulWidget {
  const _ShelfProgramPicker({required this.selectedIds, this.listPrograms});

  final List<String> selectedIds;
  final Future<List<PromoProgramFilterOption>> Function()? listPrograms;

  @override
  State<_ShelfProgramPicker> createState() => _ShelfProgramPickerState();
}

class _ShelfProgramPickerState extends State<_ShelfProgramPicker> {
  final _query = TextEditingController();
  late final Future<List<PromoProgramFilterOption>> _future = widget.listPrograms
          ?.call() ??
      PromoProgramService().listProgramsForMagazineFilter(limit: 200);
  late final List<String> _picked = [...widget.selectedIds];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim();
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('اختيار برامج العروض'),
        content: SizedBox(
          width: 480,
          height: 460,
          child: Column(
            children: [
              TextField(
                controller: _query,
                decoration: const InputDecoration(
                  hintText: 'بحث برقم البرنامج أو الوصف',
                  prefixIcon: Icon(Icons.search, size: 18),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: FutureBuilder<List<PromoProgramFilterOption>>(
                  future: _future,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snap.hasError) {
                      return Text('تعذر تحميل البرامج: ${snap.error}');
                    }
                    final list = [
                      for (final p in snap.data ?? const <PromoProgramFilterOption>[])
                        if (q.isEmpty ||
                            arabicSearchContains(p.description, q) ||
                            '${p.fujitsuPromId ?? ''}'.contains(q))
                          p,
                    ];
                    return ListView(
                      children: [
                        for (final p in list)
                          CheckboxListTile(
                            key: Key('shelf-program-${p.id}'),
                            dense: true,
                            value: _picked.contains(p.id),
                            title: Text(p.label),
                            subtitle: Text('${p.itemCount} صنف'),
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                if (!_picked.contains(p.id)) _picked.add(p.id);
                              } else {
                                _picked.remove(p.id);
                              }
                            }),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('shelf-program-confirm'),
            onPressed: () => Navigator.pop(context, List.of(_picked)),
            child: const Text('تحميل'),
          ),
        ],
      ),
    );
  }
}
