import '../../../home/domain/entities/product.dart';
import '../../data/promo_program_service.dart';

/// One «ترويج صنف» program feeding «إنشاء مجلة عروض».
class MagazineProgramSource {
  const MagazineProgramSource({
    required this.id,
    required this.description,
    required this.lines,
    this.fujitsuPromId,
    this.pageCount = 1,
    this.pageNotes = const {},
    this.pageNames = const {},
    this.startAt,
    this.endAt,
  });

  factory MagazineProgramSource.fromSnapshot(PromoProgramSnapshot s) =>
      MagazineProgramSource(
        id: s.id,
        description: s.description,
        lines: s.lines,
        fujitsuPromId: s.fujitsuPromId,
        pageCount: s.pageCount,
        pageNotes: s.pageNotes,
        pageNames: s.pageNames,
        startAt: s.startAt,
        endAt: s.endAt,
      );

  final String id;
  final String description;
  final List<PromoProgramLine> lines;
  final int? fujitsuPromId;
  final int pageCount;
  final Map<int, String> pageNotes;
  final Map<int, String> pageNames;
  final DateTime? startAt;
  final DateTime? endAt;

  /// «#1716 — عروض اللحوم» (drafts without a Fujitsu number: «مسودة — …»).
  String get label {
    final desc = description.trim().isEmpty ? 'برنامج ترويج' : description.trim();
    final no = fujitsuPromId;
    return no == null ? 'مسودة — $desc' : '#$no — $desc';
  }

  /// Short form for page badges: «#1716» or the description.
  String get shortLabel {
    final no = fujitsuPromId;
    if (no != null) return '#$no';
    final desc = description.trim();
    return desc.isEmpty ? 'مسودة' : desc;
  }

  /// Pages this program spans (empty trailing pages with names/notes count).
  int get pageSpan {
    var last = pageCount < 1 ? 1 : pageCount;
    for (final line in lines) {
      if (line.pageNumber > last) last = line.pageNumber;
    }
    for (final page in [...pageNotes.keys, ...pageNames.keys]) {
      if (page > last) last = page;
    }
    return last;
  }
}

/// Valid program lines as magazine products in page order, plus each
/// product's program page (1:1 onto magazine pages). Program lines carry no
/// photo, so [imageUrls] (barcode → `products.image_url`) supplies it.
({List<Product> products, Map<String, int> pageOf}) magazineProductsFromLines(
  List<PromoProgramLine> lines, {
  Map<String, String> imageUrls = const {},
}) {
  final products = <Product>[];
  final pageOf = <String, int>{};
  for (final line in PromoProgramPages.inPageOrder(lines)) {
    if (line.offerInvalid) continue;
    final id = line.productId ?? line.barcode;
    if (pageOf.containsKey(id)) continue;
    pageOf[id] = line.pageNumber;
    products.add(Product(
      id: id,
      name: line.name,
      price: line.retailPrice,
      barcode: line.barcode,
      imageUrl: imageUrls[line.barcode.trim()],
      discountPrice: line.offerPrice,
      stockQuantity: line.stock,
      unit: line.unit,
      posItemEan: line.itemEan,
      lastCost: line.lastCost,
      pieces: line.pieces,
    ));
  }
  return (products: products, pageOf: pageOf);
}

/// Several programs laid out one after another as magazine pages.
class MagazineProgramBundle {
  const MagazineProgramBundle({
    required this.products,
    required this.pageOf,
    required this.pageNotes,
    required this.pageNames,
    required this.pageOrigins,
    required this.skippedDuplicates,
    this.startAt,
    this.endAt,
  });

  final List<Product> products;

  /// Product id → magazine page (programs numbered consecutively).
  final Map<String, int> pageOf;
  final Map<int, String> pageNotes;
  final Map<int, String> pageNames;

  /// Magazine page → «برنامج #1716 • ص 2» (only when 2+ programs).
  final Map<int, String> pageOrigins;

  /// Items already placed by an earlier program (a product appears once).
  final int skippedDuplicates;
  final DateTime? startAt;
  final DateTime? endAt;
}

/// Lays [programs] out strictly in the given order: program 1's pages, then
/// program 2's, … each keeping its own page order, names and notes.
MagazineProgramBundle combineMagazinePrograms(
  List<MagazineProgramSource> programs, {
  Map<String, String> imageUrls = const {},
}) {
  final products = <Product>[];
  final pageOf = <String, int>{};
  final notes = <int, String>{};
  final names = <int, String>{};
  final origins = <int, String>{};
  var skipped = 0;
  var offset = 0;
  DateTime? start;
  DateTime? end;
  for (final program in programs) {
    final input =
        magazineProductsFromLines(program.lines, imageUrls: imageUrls);
    for (final product in input.products) {
      if (pageOf.containsKey(product.id)) {
        skipped++;
        continue;
      }
      pageOf[product.id] = offset + input.pageOf[product.id]!;
      products.add(product);
    }
    final span = program.pageSpan;
    for (var page = 1; page <= span; page++) {
      final global = offset + page;
      if (program.pageNotes[page] case final note?) notes[global] = note;
      if (program.pageNames[page] case final name?) names[global] = name;
      if (programs.length > 1) {
        origins[global] = 'برنامج ${program.shortLabel} • ص $page';
      }
    }
    offset += span;
    final s = program.startAt;
    final e = program.endAt;
    if (s != null && (start == null || s.isBefore(start))) start = s;
    if (e != null && (end == null || e.isAfter(end))) end = e;
  }
  return MagazineProgramBundle(
    products: products,
    pageOf: pageOf,
    pageNotes: notes,
    pageNames: names,
    pageOrigins: origins,
    skippedDuplicates: skipped,
    startAt: start,
    endAt: end,
  );
}
