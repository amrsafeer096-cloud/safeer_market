import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/theme/app_palette.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/screens/unified_dashboard_screen.dart';
import 'package:safeer_market/features/profile/domain/entities/user_role.dart';
import 'package:safeer_market/features/profile/presentation/providers/profile_providers.dart';
import 'package:safeer_market/features/search/presentation/providers/barcode_scanner_provider.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

final _rows = <Map<String, dynamic>>[
  for (var i = 0; i < 30; i++)
    {
      'id': 'p$i',
      'barcode': '62210000000${i.toString().padLeft(2, '0')}',
      'pos_item_ean': '99$i',
      'name': i == 0
          ? 'جبنة بيضاء طازجة كاملة الدسم عبوة عائلية كبيرة'
          : 'منتج رقم $i',
      'price': 22,
      'discount_price': i == 0 ? 20 : null,
      'last_cost': i == 1 ? null : (i == 2 ? 0 : 18.5),
      'stock_quantity': i == 1 ? 0 : 15,
      'is_active': true,
      'category': 'جبن تترباك و مثلثات و كوب',
      'unit': 'قطعة',
      'pieces': 1,
      'is_weight_based': false,
    },
];

final _boundary = GlobalKey();

Future<ProviderContainer> _pump(
  WidgetTester tester,
  Size size, {
  required List<String> scans,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final name in const [
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
    'xyz.luan/audioplayers.global/events',
  ]) {
    final channel = MethodChannel(name);
    messenger.setMockMethodCallHandler(channel, (_) async => 1);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  final container = ProviderContainer(overrides: [
    overrideStaffSession(),
    userRoleProvider.overrideWith((ref) async => UserRole.admin),
    liveOrdersProvider
        .overrideWith(() => FixedLiveOrdersNotifier(const <Map<String, dynamic>>[])),
    adminPromoProgramsFilterProvider.overrideWith((ref) async => const [
          PromoProgramFilterOption(
            id: 'promo',
            description: 'عروض الأسبوع',
            status: 'approved',
            fujitsuPromId: 1,
            barcodes: {'6221000000000'},
          ),
        ]),
    adminBarcodeLookupProvider.overrideWithValue((code) async => [
          for (final r in _rows)
            if (r['barcode'] == code || r['pos_item_ean'] == code) r,
        ]),
    adminProductsProvider.overrideWith((ref) async {
      final scanned = ref.watch(adminScannedBarcodeProvider);
      if (scanned != null) {
        return ref.watch(adminBarcodeLookupProvider)(scanned);
      }
      final q = ref.watch(adminProductSearchProvider).trim();
      return [
        for (final r in _rows)
          if (q.isEmpty ||
              '${r['name']}'.contains(q) ||
              '${r['barcode']}'.contains(q))
            r,
      ];
    }),
    barcodeScannerProvider.overrideWithValue((_) async => scans.removeAt(0)),
  ]);
  addTearDown(container.dispose);
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const UnifiedDashboardScreen()),
  ]);
  addTearDown(router.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: RepaintBoundary(
      key: _boundary,
      child: MaterialApp.router(
        routerConfig: router,
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          fontFamily: 'Tahoma',
          extensions: const [AppPalette.light],
          inputDecorationTheme: const InputDecorationTheme(
            filled: true,
            fillColor: Colors.white,
          ),
        ),
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
      ),
    ),
  ));
  await tester.pumpAndSettle();
  container.read(adminMenuProvider.notifier).state = AdminMenu.products;
  await tester.pumpAndSettle();
  return container;
}

Future<void> _shot(WidgetTester tester, String name) async {
  final dir = Platform.environment['ADMIN_PRODUCTS_SHOTS'];
  if (dir == null || dir.isEmpty) return;
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()
        as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    await File('$dir/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    final font = File(r'C:\Windows\Fonts\tahoma.ttf');
    if (font.existsSync()) {
      final bytes = await font.readAsBytes();
      for (final family in ['Roboto', 'Cairo', 'Tahoma']) {
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.view(bytes.buffer)));
        await loader.load();
      }
    }
    final icons = File(
        r'C:\flutter\flutter\bin\cache\artifacts\material_fonts\materialicons-regular.otf');
    if (icons.existsSync()) {
      final bytes = await icons.readAsBytes();
      await (FontLoader('MaterialIcons')
            ..addFont(Future.value(ByteData.view(bytes.buffer))))
          .load();
    }
  });

  test('scanned barcodes normalize Arabic digits and whitespace', () {
    expect(normalizeAdminBarcode(' ٦٢٢ 100\n۱۲۳ '), '622100123');
  });

  for (final size in const [Size(390, 844), Size(360, 800)]) {
    testWidgets('mobile products ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
      final scans = ['٦٢٢١٠٠٠٠٠٠٠٠١', '000000'];
      final container = await _pump(tester, size, scans: scans);
      expect(tester.takeException(), isNull);

      final search = find.byKey(const Key('admin-products-search'));
      final toggle = find.byKey(const Key('admin-products-tools-toggle'));
      final panel = find.byKey(const Key('admin-products-tools-panel'));
      final list = find.byKey(const Key('admin-products-list'));
      expect(search, findsOneWidget);
      expect(find.byKey(const Key('admin-products-scan')), findsOneWidget);
      expect(panel, findsNothing);
      expect(find.byKey(const Key('admin-create-offers-magazine')), findsNothing);
      expect(list, findsOneWidget);

      final appBar = tester.getRect(find.byType(AppBar));
      expect(tester.getRect(search).top - appBar.bottom, lessThan(20));
      expect(tester.getSize(list).height, greaterThan((size.height - appBar.bottom) * 0.75));

      final pill = tester.getRect(find.byKey(const Key('hub-status-pill')));
      final more = tester.getRect(find.byKey(const Key('admin-appbar-more')));
      final alarm = tester.getRect(find.byKey(const Key('admin-alarm-mute')));
      expect(pill.overlaps(more), isFalse);
      expect(pill.overlaps(alarm), isFalse);
      expect(pill.left, greaterThanOrEqualTo(0));
      expect(pill.right, lessThanOrEqualTo(size.width));

      for (final id in ['p0', 'p1']) {
        final card = tester.getRect(find.byKey(Key('admin-product-card-$id')));
        for (final control in ['copy-barcode', 'camera', 'select', 'active', 'promo']) {
          final finder = find.byKey(Key('admin-product-$control-$id'));
          expect(finder, findsOneWidget);
          final rect = tester.getRect(finder);
          expect(card.inflate(1).contains(rect.topLeft), isTrue,
              reason: '$control outside card');
          expect(card.inflate(1).contains(rect.bottomRight), isTrue,
              reason: '$control outside card');
        }
      }
      expect(find.text('التكلفة: —'), findsWidgets);
      expect(find.text('المخزون: 15'), findsWidgets);
      expect(find.text('المخزون: 0'), findsWidgets);
      expect(find.textContaining('18.50'), findsWidgets);
      await _shot(tester, 'mobile-${size.width.toInt()}');

      await tester.drag(list, const Offset(0, -500));
      await tester.pumpAndSettle();
      final scrollable = tester.state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first);
      expect(scrollable.position.pixels, greaterThan(0));
      await tester.drag(list, const Offset(0, 1000));
      await tester.pumpAndSettle();

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(find.byKey(const Key('admin-create-offers-magazine')), findsOneWidget);
      expect(tester.getSize(panel).height, lessThanOrEqualTo(size.height * 0.48));
      await _shot(tester, 'mobile-${size.width.toInt()}-expanded');

      container.read(adminProductOffersOnlyProvider.notifier).state = true;
      container.read(adminProductCategoryIdProvider.notifier).state = 'dairy';
      await tester.pumpAndSettle();
      expect(find.textContaining('(2)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('admin-products-scan')));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(tester.widget<TextField>(search).controller!.text, '6221000000001');
      expect(find.byKey(const Key('admin-product-card-p1')), findsOneWidget);
      expect(find.byKey(const Key('admin-product-card-p0')), findsNothing);
      expect(container.read(adminProductCategoryIdProvider), isNull);

      await tester.tap(find.byKey(const Key('admin-products-scan')));
      await tester.pumpAndSettle();
      expect(find.text('لم يتم العثور على منتج بالباركود: 000000'), findsWidgets);
      expect(find.byKey(const Key('admin-products-scan-again')), findsOneWidget);

      await tester.tap(find.byKey(const Key('admin-products-search-clear')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);

      await tester.tap(search);
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(search).bottom, lessThan(size.height - 320));
      expect(tester.getSize(list).height, greaterThan(100));
      await _shot(tester, 'mobile-${size.width.toInt()}-keyboard');

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
    });
  }

  for (final size in const [Size(1366, 768), Size(1920, 1080)]) {
    testWidgets('desktop products ${size.width.toInt()}', (tester) async {
      await _pump(tester, size, scans: ['990']);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('admin-products-grid')), findsOneWidget);
      expect(find.byKey(const Key('admin-create-offers-magazine')), findsOneWidget);
      expect(find.byKey(const Key('admin-products-category-filter')), findsOneWidget);
      expect(find.byKey(const Key('admin-products-scan')), findsOneWidget);
      expect(find.text('التكلفة: —'), findsWidgets);
      expect(find.textContaining('18.50'), findsWidgets);
      await _shot(tester, 'desktop-${size.width.toInt()}');

      await tester.tap(find.byKey(const Key('admin-products-scan')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('admin-product-card-p0')), findsOneWidget);
      expect(find.byKey(const Key('admin-product-card-p1')), findsNothing);

      await tester.tap(find.byKey(const Key('admin-products-tools-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('admin-products-category-filter')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('admin-product-promo-p0')));
      await tester.pumpAndSettle();
      final details = find.byKey(const Key('admin-product-details-metrics'));
      expect(details, findsOneWidget);
      expect(
          find.descendant(of: details, matching: find.textContaining('18.50')),
          findsOneWidget);
      expect(find.descendant(of: details, matching: find.text('المخزون: 15')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
