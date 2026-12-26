part of 'promotional_magazine_generator.dart';

/// Immutable studio snapshot for multi-step undo / redo (bytes shared by ref).
class _MagazineHistorySnapshot {
  const _MagazineHistorySnapshot({
    required this.orderedProductIds,
    required this.excludedIds,
    required this.mergeGroups,
    required this.itemOverrides,
    required this.pageOverrides,
    required this.brandPages,
    required this.extraPages,
    required this.theme,
    required this.style,
    required this.themeCustom,
    required this.pageIndex,
    required this.selectedProductId,
    required this.selectedZoneId,
    required this.page1Layout,
    required this.itemsPerPage,
    required this.flatOrder,
    required this.coverTitle,
    required this.start,
    required this.end,
    required this.untilStock,
    required this.preferDesignedCover,
    required this.showDatesOnCover,
    required this.separateCategoriesByPage,
    required this.swapMode,
    required this.savedPageKeys,
    required this.branding,
    this.pageLayers = const {},
    this.hiddenPages = const {},
    this.progPageOf = const {},
    this.progSub = const {},
    this.programs = const [],
    this.products = const [],
    this.manualProducts = const [],
    this.manualBind = const {},
  });

  /// Cards as they were (prices included), shared by reference.
  final List<Product> products;

  /// Program mode: the program list (sync / add / remove undo as one step).
  final List<MagazineProgramSource> programs;
  final Map<int, List<PromoFreeLayer>> pageLayers;
  final Set<int> hiddenPages;
  final Map<String, int> progPageOf;
  final Map<String, int> progSub;
  final List<Product> manualProducts;
  final Map<String, _ManualBind> manualBind;

  final List<String> orderedProductIds;
  final Set<String> excludedIds;
  final List<List<String>> mergeGroups;
  final Map<String, PromoItemOverride> itemOverrides;
  final Map<int, PageCustomOverride> pageOverrides;
  final Map<int, PromoBrandPageConfig> brandPages;
  final List<_FlyerPageModel> extraPages;
  final PromoMagazineTheme theme;
  final PromoStudioStyleSettings style;
  final PromoThemeCustomization themeCustom;
  final int pageIndex;
  final String? selectedProductId;
  final PromoBrandZoneId? selectedZoneId;
  final PromoMagazinePage1Layout page1Layout;
  final int itemsPerPage;
  final bool flatOrder;
  final String coverTitle;
  final DateTime? start;
  final DateTime? end;
  final bool untilStock;
  final bool preferDesignedCover;
  final bool showDatesOnCover;
  final bool separateCategoriesByPage;
  final bool swapMode;
  final Set<String> savedPageKeys;
  final PromoMagazineBranding branding;
}
