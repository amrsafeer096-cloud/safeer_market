import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_palette.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_image_lightbox.dart';
import '../../domain/product_search_filter.dart';
import '../providers/phone_order_providers.dart';
import 'staff_product_search_tile.dart';

/// «استعلام عن منتج» is on in «تلقي الطلبات»: the workspace shows the product
/// search on its own, without a customer or a cart.
final phoneOrderInquiryProvider = StateProvider<bool>((ref) => false);

/// Packaging chips (multi-select OR); none selected = «الكل».
enum _Pack { piece, box, weight }

/// Read-only product lookup for the phone-order taker: «ابحث بالاسم أو
/// الباركود...», the same stock / offer / packaging chips as the order
/// search, and rows with the full image, Arabic name, barcode, price,
/// unit / pieces and stock. Needs no customer; there is no `+` / `-`.
/// Tapping a picture opens the zoom view (copy / save / drag).
class ProductInquiryView extends ConsumerStatefulWidget {
  const ProductInquiryView({super.key, required this.onExit});

  /// «رجوع للعملاء».
  final VoidCallback onExit;

  static const searchDebounce = Duration(milliseconds: 200);

  @override
  ConsumerState<ProductInquiryView> createState() => _ProductInquiryViewState();
}

class _ProductInquiryViewState extends ConsumerState<ProductInquiryView> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  var _query = '';

  // Default to in-stock items; «كل الأصناف» / «الغير متوفر» stay one tap away.
  var _scope = ProductSearchFilterMode.inStock;
  var _offersOnly = false;
  final _packs = <_Pack>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      setState(() => _query = '');
      return;
    }
    _debounce = Timer(ProductInquiryView.searchDebounce, () {
      if (mounted) setState(() => _query = trimmed);
    });
    setState(() {});
  }

  void _clear() {
    _debounce?.cancel();
    _search.clear();
    setState(() => _query = '');
    _focus.requestFocus();
  }

  bool _matchesPack(Product product) {
    if (_packs.isEmpty) return true;
    return (_packs.contains(_Pack.piece) && product.isPieceUnit) ||
        (_packs.contains(_Pack.box) && product.isBoxUnit) ||
        (_packs.contains(_Pack.weight) && product.isWeightBased);
  }

  void _openImage(Product product) {
    showProductImageLightbox(
      context,
      productName: product.name,
      imageUrl: product.hasValidImageUrl ? product.imageUrl : null,
      barcode: product.barcode,
    );
  }

  Widget _chip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Color? selectedColor,
  }) {
    return FilterChip(
      key: key,
      label: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          color: selected ? Colors.white : null,
        ),
      ),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      labelPadding: const EdgeInsets.symmetric(horizontal: 2),
      selectedColor: selectedColor ?? context.palette.accent,
      onSelected: (_) => onTap(),
    );
  }

  void _togglePack(_Pack? pack) {
    setState(() {
      if (pack == null) {
        _packs.clear();
      } else if (!_packs.remove(pack)) {
        _packs.add(pack);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final showZeroInRed = _scope == ProductSearchFilterMode.allItems ||
        _scope == ProductSearchFilterMode.outOfStock;

    final results = _query.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'اكتب اسم الصنف أو الباركود للاستعلام عن السعر والمخزون',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: palette.muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          )
        : ref
            .watch(phoneOrderProductsProvider((
              text: _query,
              category: null,
              filter: _scope,
              offersOnly: _offersOnly,
              exactPrice: null,
            )))
            .when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) =>
                  Center(child: Text('$error', textAlign: TextAlign.center)),
              data: (products) {
                final filtered = [
                  for (final p in products)
                    if (_matchesPack(p)) p,
                ];
                if (filtered.isEmpty) {
                  return Center(
                    child: Text(
                      l10n.phoneOrderNoProducts,
                      style: TextStyle(color: palette.muted),
                    ),
                  );
                }
                return ListView.separated(
                  key: const Key('phone-order-inquiry-results'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final product = filtered[index];
                    return StaffProductSearchTile(
                      product: product,
                      quantityLabel: '0',
                      readOnly: true,
                      imageSize: 84,
                      keyPrefix: 'inquiry',
                      showZeroStockInRed: showZeroInRed,
                      onAdd: () {},
                      onRemove: () {},
                      onOpen: () => _openImage(product),
                    );
                  },
                );
              },
            );

    return Material(
      key: const Key('phone-order-inquiry'),
      color: palette.card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: Row(
              children: [
                Icon(Icons.manage_search_rounded,
                    color: palette.accent, size: 20),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'استعلام عن منتج — عرض فقط',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                      color: palette.accent,
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const Key('phone-order-inquiry-back'),
                  onPressed: widget.onExit,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text(
                    'رجوع للعملاء',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
            child: TextField(
              key: const Key('phone-order-inquiry-search'),
              controller: _search,
              focusNode: _focus,
              autofocus: true,
              onChanged: _onChanged,
              onSubmitted: (text) {
                _debounce?.cancel();
                setState(() => _query = text.trim());
              },
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'ابحث بالاسم أو الباركود...',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        key: const Key('phone-order-inquiry-clear'),
                        tooltip: 'مسح',
                        onPressed: _clear,
                        icon: const Icon(Icons.close_rounded),
                      ),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
            child: Wrap(
              key: const Key('phone-order-inquiry-filter-bar'),
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _chip(
                  key: const Key('phone-order-inquiry-filter-in-stock'),
                  label: 'المخزون الفعلي',
                  selected: _scope == ProductSearchFilterMode.inStock,
                  onTap: () =>
                      setState(() => _scope = ProductSearchFilterMode.inStock),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-filter-all-items'),
                  label: 'كل الأصناف',
                  selected: _scope == ProductSearchFilterMode.allItems,
                  onTap: () =>
                      setState(() => _scope = ProductSearchFilterMode.allItems),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-filter-out-of-stock'),
                  label: 'الغير متوفر',
                  selected: _scope == ProductSearchFilterMode.outOfStock,
                  selectedColor: Colors.red.shade600,
                  onTap: () => setState(
                      () => _scope = ProductSearchFilterMode.outOfStock),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-filter-offers'),
                  label: 'العروض',
                  selected: _offersOnly,
                  selectedColor: Colors.red.shade700,
                  onTap: () => setState(() => _offersOnly = !_offersOnly),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-unit-all'),
                  label: 'الكل',
                  selected: _packs.isEmpty,
                  onTap: () => _togglePack(null),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-unit-piece'),
                  label: 'قطعة',
                  selected: _packs.contains(_Pack.piece),
                  onTap: () => _togglePack(_Pack.piece),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-unit-box'),
                  label: 'علبة',
                  selected: _packs.contains(_Pack.box),
                  onTap: () => _togglePack(_Pack.box),
                ),
                _chip(
                  key: const Key('phone-order-inquiry-unit-weight'),
                  label: 'وزن',
                  selected: _packs.contains(_Pack.weight),
                  onTap: () => _togglePack(_Pack.weight),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(child: results),
        ],
      ),
    );
  }
}
