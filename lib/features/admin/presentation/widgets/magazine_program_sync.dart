import '../../data/promo_program_service.dart';
import 'magazine_program_sources.dart';

/// «تحديث برامج العروض»: what changed in the promo programs since the
/// magazine was built. Pure — the studio decides what to apply.
enum MagazineSyncKind { page, item, price, note, removed }

String _normalizedBarcode(String raw) {
  final trimmed = raw.trim();
  final stripped = trimmed.replaceFirst(RegExp(r'^0+'), '');
  return stripped.isEmpty ? trimmed : stripped;
}

/// Keys an item is matched by: product id and normalised barcode, so a card
/// whose id differs from the program line still counts as present.
Set<String> magazineItemKeys({String? id, String? barcode}) => {
      if (id != null && id.trim().isNotEmpty) 'id:${id.trim()}',
      if (barcode != null && barcode.trim().isNotEmpty)
        'bc:${_normalizedBarcode(barcode)}',
    };

Set<String> magazineLineKeys(PromoProgramLine line) =>
    magazineItemKeys(id: magazineLineId(line), barcode: line.barcode);

class MagazineSyncChange {
  const MagazineSyncChange({
    required this.kind,
    required this.programId,
    required this.programLabel,
    required this.page,
    this.lines = const [],
    this.productId,
    this.title,
    this.oldPrice,
    this.oldOffer,
    this.oldNote,
    this.newNote,
    this.oldName,
    this.newName,
  });

  final MagazineSyncKind kind;
  final String programId;
  final String programLabel;

  /// Page inside its program (1-based).
  final int page;

  /// New page: its new items; new item / price: the one live line.
  final List<PromoProgramLine> lines;
  final String? productId;
  final String? title;
  final double? oldPrice;
  final double? oldOffer;
  final String? oldNote;
  final String? newNote;
  final String? oldName;
  final String? newName;

  PromoProgramLine? get line => lines.isEmpty ? null : lines.first;

  String get key => switch (kind) {
        MagazineSyncKind.page => 'page:$programId:$page',
        MagazineSyncKind.note => 'note:$programId:$page',
        _ => '${kind.name}:$programId:$productId',
      };
}

class MagazineProgramSyncPlan {
  const MagazineProgramSyncPlan({
    required this.latest,
    this.pages = const [],
    this.items = const [],
    this.prices = const [],
    this.notes = const [],
    this.removed = const [],
  });

  /// Programs that loaded (programs that failed to load are left alone).
  final List<MagazineProgramSource> latest;
  final List<MagazineSyncChange> pages;
  final List<MagazineSyncChange> items;
  final List<MagazineSyncChange> prices;
  final List<MagazineSyncChange> notes;
  final List<MagazineSyncChange> removed;

  List<MagazineSyncChange> get all =>
      [...pages, ...items, ...prices, ...notes, ...removed];

  bool get isEmpty => all.isEmpty;

  /// Everything except removals (those must be ticked explicitly).
  Set<String> get defaultSelection => {
        for (final c in [...pages, ...items, ...prices, ...notes]) c.key,
      };
}

bool _samePrice(double a, double? b) => b != null && (a - b).abs() < 0.005;

String _clean(String? s) => s?.trim() ?? '';

/// Diffs [current] (what the magazine was built from) against [latest].
///
/// [inMagazine]: keys of every item anywhere in the magazine — cards, merged
/// members, removed cards, transferred price stamps, brand zones, extra
/// pages — so none of them comes back as «new».
/// [shown]: product ids still on the pages (candidates for «محذوف»).
/// [prices]: product id → the card's current list / offer price.
MagazineProgramSyncPlan diffMagazinePrograms({
  required List<MagazineProgramSource> current,
  required List<MagazineProgramSource> latest,
  required Set<String> inMagazine,
  required Set<String> shown,
  required Map<String, ({double price, double? offer})> prices,
}) {
  final liveById = {for (final p in latest) p.id: p};
  final existing = {...inMagazine};
  for (final program in current) {
    for (final line in program.lines) {
      if (!line.offerInvalid) existing.addAll(magazineLineKeys(line));
    }
  }
  final liveKeys = <String>{
    for (final program in latest)
      for (final line in program.lines)
        if (!line.offerInvalid) ...magazineLineKeys(line),
  };
  final pages = <MagazineSyncChange>[];
  final items = <MagazineSyncChange>[];
  final priced = <MagazineSyncChange>[];
  final notes = <MagazineSyncChange>[];
  final removed = <MagazineSyncChange>[];
  final loaded = <MagazineSyncChange>[];
  bool claim(PromoProgramLine line) {
    final keys = magazineLineKeys(line);
    if (keys.any(existing.contains)) return false;
    existing.addAll(keys);
    return true;
  }

  for (final cur in current) {
    final live = liveById[cur.id];
    if (live == null) continue;
    final span = cur.pageSpan;
    final ordered = PromoProgramPages.inPageOrder(live.lines);
    for (var page = span + 1; page <= live.pageSpan; page++) {
      final fresh = [
        for (final line in ordered)
          if (line.pageNumber == page && !line.offerInvalid && claim(line))
            line,
      ];
      pages.add(MagazineSyncChange(
        kind: MagazineSyncKind.page,
        programId: cur.id,
        programLabel: cur.shortLabel,
        page: page,
        lines: fresh,
        newName: live.pageNames[page],
        newNote: live.pageNotes[page],
      ));
    }
    for (final line in ordered) {
      if (line.offerInvalid || line.pageNumber > span) continue;
      final id = magazineLineId(line);
      if (claim(line)) {
        items.add(MagazineSyncChange(
          kind: MagazineSyncKind.item,
          programId: cur.id,
          programLabel: cur.shortLabel,
          page: line.pageNumber,
          lines: [line],
          productId: id,
          title: line.name,
        ));
        continue;
      }
      final now = prices[id];
      if (now == null || line.retailPrice <= 0) continue;
      if (_samePrice(line.retailPrice, now.price) &&
          (now.offer == null
              ? line.offerPrice <= 0
              : _samePrice(line.offerPrice, now.offer))) {
        continue;
      }
      if (loaded.any((c) => c.productId == id)) continue;
      final change = MagazineSyncChange(
        kind: MagazineSyncKind.price,
        programId: cur.id,
        programLabel: cur.shortLabel,
        page: line.pageNumber,
        lines: [line],
        productId: id,
        title: line.name,
        oldPrice: now.price,
        oldOffer: now.offer,
      );
      loaded.add(change);
      priced.add(change);
    }
    for (var page = 1; page <= span; page++) {
      final oldNote = _clean(cur.pageNotes[page]);
      final newNote = _clean(live.pageNotes[page]);
      final oldName = _clean(cur.pageNames[page]);
      final newName = _clean(live.pageNames[page]);
      if (oldNote == newNote && oldName == newName) continue;
      notes.add(MagazineSyncChange(
        kind: MagazineSyncKind.note,
        programId: cur.id,
        programLabel: cur.shortLabel,
        page: page,
        oldNote: oldNote,
        newNote: newNote,
        oldName: oldName,
        newName: newName,
      ));
    }
    final gone = <String>{};
    for (final line in cur.lines) {
      if (line.offerInvalid) continue;
      final id = magazineLineId(line);
      if (!shown.contains(id) || !gone.add(id)) continue;
      if (magazineLineKeys(line).any(liveKeys.contains)) continue;
      removed.add(MagazineSyncChange(
        kind: MagazineSyncKind.removed,
        programId: cur.id,
        programLabel: cur.shortLabel,
        page: line.pageNumber,
        lines: [line],
        productId: id,
        title: line.name,
      ));
    }
  }
  return MagazineProgramSyncPlan(
    latest: latest,
    pages: pages,
    items: items,
    prices: priced,
    notes: notes,
    removed: removed,
  );
}

/// The program list after applying the [selected] changes of [plan]: only
/// applied lines enter (so an unticked item never shows up on resume).
List<MagazineProgramSource> applyMagazineSync(
  List<MagazineProgramSource> current,
  MagazineProgramSyncPlan plan,
  Set<String> selected,
) {
  final liveById = {for (final p in plan.latest) p.id: p};
  final chosen = [
    for (final c in plan.all)
      if (selected.contains(c.key)) c,
  ];
  return [
    for (final cur in current)
      _applyToProgram(
        cur,
        liveById[cur.id],
        [
          for (final c in chosen)
            if (c.programId == cur.id) c
        ],
      ),
  ];
}

MagazineProgramSource _applyToProgram(
  MagazineProgramSource cur,
  MagazineProgramSource? live,
  List<MagazineSyncChange> changes,
) {
  if (live == null || changes.isEmpty) return cur;
  final dropped = {
    for (final c in changes)
      if (c.kind == MagazineSyncKind.removed) c.productId,
  };
  final priced = {
    for (final c in changes)
      if (c.kind == MagazineSyncKind.price) c.productId: c.line!,
  };
  final lines = <PromoProgramLine>[
    for (final line in cur.lines)
      if (!dropped.contains(magazineLineId(line)))
        if (priced[magazineLineId(line)] case final fresh?)
          fresh..pageNumber = line.pageNumber
        else
          line,
  ];
  final notes = {...cur.pageNotes};
  final names = {...cur.pageNames};
  void put(Map<int, String> map, int page, String? value) {
    final v = _clean(value);
    if (v.isEmpty) {
      map.remove(page);
    } else {
      map[page] = v;
    }
  }

  var pageCount = cur.pageCount;
  for (final c in changes) {
    switch (c.kind) {
      case MagazineSyncKind.page:
        lines.addAll(c.lines);
        put(notes, c.page, c.newNote);
        put(names, c.page, c.newName);
        if (c.page > pageCount) pageCount = c.page;
      case MagazineSyncKind.item:
        lines.addAll(c.lines);
      case MagazineSyncKind.note:
        put(notes, c.page, c.newNote);
        put(names, c.page, c.newName);
      case MagazineSyncKind.price:
      case MagazineSyncKind.removed:
        break;
    }
  }
  return MagazineProgramSource(
    id: cur.id,
    description: live.description,
    lines: lines,
    fujitsuPromId: live.fujitsuPromId ?? cur.fujitsuPromId,
    pageCount: pageCount,
    pageNotes: notes,
    pageNames: names,
    startAt: live.startAt ?? cur.startAt,
    endAt: live.endAt ?? cur.endAt,
  );
}
