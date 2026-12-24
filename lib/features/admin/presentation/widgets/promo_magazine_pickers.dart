part of 'promotional_magazine_generator.dart';

enum _ZonePickerScope { magazine, catalog }

bool _magazineProductMatchesQuery(Product product, String rawQuery) {
  final trimmed = rawQuery.trim();
  if (trimmed.isEmpty) return true;
  final barcodeOnly = RegExp(r'^\d{4,}$').hasMatch(trimmed);
  final words = trimmed
      .split(RegExp(r'\s+'))
      .map((w) => w.trim())
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return true;
  final name = product.name;
  final barcode = product.barcode ?? '';
  if (barcodeOnly) {
    return barcode.startsWith(trimmed) ||
        arabicSearchContains(name, trimmed) ||
        arabicSearchContains(barcode, trimmed);
  }
  return words.every(
    (word) =>
        arabicSearchContains(name, word) || arabicSearchContains(barcode, word),
  );
}

bool _isDarkCardBg(Color color) => color.computeLuminance() < 0.42;

/// Searchable multi-select picker for brand-zone products.
class _ZoneProductPickerDialog extends StatefulWidget {
  const _ZoneProductPickerDialog({
    required this.magazineItems,
    required this.catalogItems,
    required this.initialSelected,
    required this.priceOf,
    required this.categoryOf,
  });

  final List<Product> magazineItems;
  final List<Product> catalogItems;
  final Set<String> initialSelected;
  final double Function(Product) priceOf;
  final String Function(Product) categoryOf;

  @override
  State<_ZoneProductPickerDialog> createState() =>
      _ZoneProductPickerDialogState();
}

class _ZoneProductPickerDialogState extends State<_ZoneProductPickerDialog> {
  late final Set<String> _selected;
  late final TextEditingController _search;
  late final FocusNode _searchFocus;
  var _scope = _ZonePickerScope.magazine;
  String? _categoryId;

  @override
  void initState() {
    super.initState();
    _selected = Set<String>.from(widget.initialSelected);
    _search = TextEditingController();
    _searchFocus = FocusNode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<Product> get _pool {
    final base = _scope == _ZonePickerScope.magazine
        ? widget.magazineItems
        : widget.catalogItems;
    final query = _search.text;
    final category = _categoryId;
    return [
      for (final product in base)
        if (_magazineProductMatchesQuery(product, query))
          if (category == null ||
              MainCategories.byProductCategory(product.category)?.id ==
                  category ||
              (category == '_other' &&
                  MainCategories.byProductCategory(product.category) == null))
            product,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final pool = _pool;
    return AlertDialog(
      title: const Text('إضافة أصناف للمنطقة'),
      content: SizedBox(
        width: 520,
        height: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _search,
              focusNode: _searchFocus,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'ابحث باسم المنتج أو الباركود...',
                prefixIcon: Icon(Icons.search_rounded),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('أصناف المجلة الحالية'),
                  selected: _scope == _ZonePickerScope.magazine,
                  onSelected: (_) => setState(() {
                    _scope = _ZonePickerScope.magazine;
                  }),
                ),
                ChoiceChip(
                  label: const Text('كل أصناف العروض والكتالوج'),
                  selected: _scope == _ZonePickerScope.catalog,
                  onSelected: (_) => setState(() {
                    _scope = _ZonePickerScope.catalog;
                  }),
                ),
              ],
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              value: _categoryId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'القسم',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('كل الأقسام'),
                ),
                for (final cat in MainCategories.all)
                  DropdownMenuItem<String?>(
                    value: cat.id,
                    child: Text(cat.name),
                  ),
                const DropdownMenuItem<String?>(
                  value: '_other',
                  child: Text('أخرى'),
                ),
              ],
              onChanged: (value) => setState(() => _categoryId = value),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(
                  onPressed: () => setState(() {
                    for (final product in pool) {
                      _selected.add(product.id);
                    }
                  }),
                  child: const Text('تحديد الكل'),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    for (final product in pool) {
                      _selected.remove(product.id);
                    }
                  }),
                  child: const Text('إلغاء التحديد'),
                ),
                const Spacer(),
                Text(
                  '${_selected.length} محدد · ${pool.length} ظاهر',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: pool.isEmpty
                  ? const Center(child: Text('لا توجد نتائج'))
                  : ListView.builder(
                      itemCount: pool.length,
                      itemBuilder: (context, index) {
                        final product = pool[index];
                        final checked = _selected.contains(product.id);
                        return CheckboxListTile(
                          dense: true,
                          value: checked,
                          title: Text(
                            product.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${widget.categoryOf(product)} · '
                            '${widget.priceOf(product).toStringAsFixed(2)} ج.م'
                            '${product.barcode == null || product.barcode!.isEmpty ? '' : ' · ${product.barcode}'}',
                          ),
                          onChanged: (value) {
                            setState(() {
                              if (value == true) {
                                _selected.add(product.id);
                              } else {
                                _selected.remove(product.id);
                              }
                            });
                          },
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
          onPressed: () => Navigator.pop(context, _selected.toList()),
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
