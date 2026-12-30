import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/data/order_activity_log_service.dart';
import 'package:safeer_market/features/admin/presentation/providers/admin_providers.dart';
import 'package:safeer_market/features/admin/presentation/providers/order_alternatives_providers.dart';
import 'package:safeer_market/features/admin/presentation/screens/unified_dashboard_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_status_widgets.dart';
import 'package:safeer_market/features/profile/domain/entities/user_role.dart';
import 'package:safeer_market/features/profile/presentation/providers/profile_providers.dart';
import 'package:safeer_market/l10n/app_localizations.dart';
import 'package:safeer_market/features/admin/data/preparer_queue_service.dart';
import 'package:safeer_market/features/admin/domain/preparer_queue_rules.dart';
import 'package:safeer_market/features/admin/domain/staff_session.dart';
import 'package:safeer_market/services/preparer_switch_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers.dart';

final _now = DateTime(2026, 12, 29, 9, 10);

const _preparer = StaffSession(
  id: 'p1',
  name: 'علاء',
  role: 'preparer',
  username: 'alaa',
);

const _other = StaffSession(
  id: 'p2',
  name: 'سيد',
  role: 'preparer',
  username: 'sayed',
);

Map<String, dynamic> _order(
  int n, {
  int minute = 5,
  String status = 'pending',
  String? preparer,
  Map<String, dynamic> extra = const {},
}) =>
    {
      'id': 'o$n',
      'daily_order_number': n,
      'created_at': DateTime(2026, 12, 29, 9, minute).toIso8601String(),
      'status': status,
      'preparer_name': preparer,
      'is_switched': false,
      'is_on_hold': false,
      // 5 lines → 20 allowed minutes.
      'order_items': [
        {'count': 5},
      ],
      ...extra,
    };

Map<String, dynamic> _mine(int n, {Map<String, dynamic> extra = const {}}) =>
    _order(n, status: 'preparing', preparer: _preparer.name, extra: extra);

class _FakeBackend implements PreparerQueueBackend {
  _FakeBackend(this.orders);

  final List<Map<String, dynamic>> orders;

  Map<String, dynamic> byId(String id) =>
      orders.firstWhere((o) => o['id'] == id);

  @override
  Future<List<Map<String, dynamic>>> fetchOpenOrders(DateTime now) async =>
      [for (final o in orders) Map<String, dynamic>.of(o)];

  @override
  Future<void> apply({
    required PreparerAction action,
    required String orderId,
    required StaffSession staff,
    required Map<String, dynamic> patch,
    required DateTime now,
  }) async {
    final row = byId(orderId);
    if (action == PreparerAction.claim && !isWaitingForPreparer(row, now)) {
      throw const PreparerQueueRejected(PreparerBlock(
        PreparerBlockReason.alreadyClaimed,
        preparerAlreadyClaimedMessage,
      ));
    }
    row.addAll(patch);
  }
}

Matcher _rejected(PreparerBlockReason reason, [String? message]) => throwsA(
      isA<PreparerQueueRejected>()
          .having((e) => e.block.reason, 'reason', reason)
          .having((e) => e.message, 'message', message ?? isNotEmpty),
    );

Future<ProviderContainer> _dashboard(
  WidgetTester tester,
  StaffSession staff,
  List<Map<String, dynamic>> orders,
) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(1800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      overrideStaffSession(staff),
      userRoleProvider.overrideWith((ref) async => UserRole.admin),
      liveOrdersProvider.overrideWith(() => FixedLiveOrdersNotifier(orders)),
      adminClockTicksProvider.overrideWithValue(false),
      pendingAlternativeOrderIdsProvider.overrideWith((ref) async => {}),
      pendingOrderAlternativesProvider.overrideWith((ref, id) async => []),
      adminOrderItemsProvider.overrideWith((ref, id) async* {
        yield [];
      }),
      adminOrdersRepositoryProvider
          .overrideWithValue(FakeAdminOrdersRepository(customers: const {})),
      orderActivityProvider.overrideWith((ref, key) async => const []),
    ],
    child: MaterialApp(
      theme: AppTheme.light,
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const UnifiedDashboardScreen(),
    ),
  ));
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
      tester.element(find.byType(UnifiedDashboardScreen)));
  container.read(adminMenuProvider.notifier).state = AdminMenu.orderStatus;
  await tester.pumpAndSettle();
  return container;
}

Map<String, dynamic> _live(int n, int minutesAgo,
        {String status = 'pending', String? preparer}) =>
    _order(n, status: status, preparer: preparer, extra: {
      'created_at': DateTime.now()
          .subtract(Duration(minutes: minutesAgo))
          .toUtc()
          .toIso8601String(),
      'total_amount': 100,
      'customer_name': 'عميل',
      'payment_method': 'cash',
    });

Future<void> _open(WidgetTester tester, ProviderContainer c, String id) async {
  c.read(selectedOrderIdProvider.notifier).state = id;
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() => ActiveStaff.current = null);
  late _FakeBackend backend;
  late PreparerQueueService service;

  void given(List<Map<String, dynamic>> orders) {
    backend = _FakeBackend(orders);
    service = PreparerQueueService(backend, clock: () => _now);
  }

  group('max 2 orders', () {
    test('no active orders: claim allowed', () async {
      given([_order(1)]);
      await service.claim('o1', _preparer);
      expect(backend.byId('o1')['preparer_name'], _preparer.name);
      expect(backend.byId('o1')['status'], 'preparing');
    });

    test('one active order: may switch it and take a second', () async {
      given([_mine(1), _order(2, minute: 6)]);
      await service.switchOrder('o1', _preparer, 'أخرى');
      expect(backend.byId('o1')['is_switched'], isTrue);
      await service.claim('o2', _preparer);
      expect(backend.byId('o2')['preparer_name'], _preparer.name);
    });

    test('one active order: may hold it', () async {
      given([_mine(1)]);
      await service.hold('o1', _preparer, 'أخرى');
      expect(backend.byId('o1')['is_on_hold'], isTrue);
    });

    test('two unfinished orders block a third claim and switching', () async {
      given([
        _mine(1, extra: {'is_switched': true}),
        _mine(2),
        _order(3, minute: 6),
      ]);
      await expectLater(service.claim('o3', _preparer),
          _rejected(PreparerBlockReason.maxOrders, preparerMaxOrdersMessage));
      await expectLater(service.switchOrder('o2', _preparer, 'أخرى'),
          _rejected(PreparerBlockReason.maxOrders, preparerMaxOrdersMessage));
      await expectLater(service.hold('o2', _preparer, 'أخرى'),
          _rejected(PreparerBlockReason.maxOrders));
      expect(backend.byId('o3')['status'], 'pending');
      expect(backend.byId('o2')['is_switched'], isFalse);
    });

    test('held orders count toward the cap', () {
      final queue = PreparerQueue(
        [
          _mine(1, extra: {'is_on_hold': true}),
          _mine(2, extra: {'is_switched': true}),
        ],
        preparerName: _preparer.name,
        now: _now,
      );
      expect(queue.activeAndHeldCount, 2);
      expect(queue.workloadBlock?.reason, PreparerBlockReason.maxOrders);
    });

    for (final (label, change) in <(String, Map<String, dynamic>)>[
      ('prep completed', {'prep_completed_at': _now.toIso8601String()}),
      ('ready', {'status': 'ready_for_delivery'}),
      ('delivered', {'status': 'delivered'}),
      ('cancelled', {'status': 'cancelled'}),
    ]) {
      test('allowed again once one order is $label', () async {
        given([
          _mine(1, extra: {'is_switched': true}),
          _mine(2),
          _order(3, minute: 6),
        ]);
        backend.byId('o2').addAll(change);
        expect((await service.liveQueue(_preparer)).activeAndHeldCount, 1);
        await service.claim('o3', _preparer);
        expect(backend.byId('o3')['preparer_name'], _preparer.name);
      });
    }
  });

  group('overdue lockout', () {
    final late = {
      'created_at': DateTime(2026, 12, 29, 8, 40).toIso8601String(),
    };
    const message =
        '⛔ لديك طلب متأخر (#7) — يجب إنهاؤه أولاً قبل تبديل أو استلام أي طلب آخر';

    test('blocks switching, holding and claiming', () async {
      given([_mine(7, extra: late), _order(8)]);
      await expectLater(service.switchOrder('o7', _preparer, 'أخرى'),
          _rejected(PreparerBlockReason.overdue, message));
      await expectLater(service.hold('o7', _preparer, 'أخرى'),
          _rejected(PreparerBlockReason.overdue, message));
      await expectLater(service.claim('o8', _preparer),
          _rejected(PreparerBlockReason.overdue, message));
      expect(backend.byId('o7')['is_switched'], isFalse);
      expect(backend.byId('o8')['preparer_name'], isNull);
    });

    test('an overdue switched order also blocks claiming', () async {
      given([
        _mine(7, extra: {...late, 'is_switched': true}),
        _order(8),
      ]);
      await expectLater(service.claim('o8', _preparer),
          _rejected(PreparerBlockReason.overdue, message));
    });
  });

  group('FIFO', () {
    test('only the oldest waiting order can be claimed', () async {
      given([_order(11, minute: 5), _order(10, minute: 0)]);
      await expectLater(
        service.claim('o11', _preparer),
        _rejected(
            PreparerBlockReason.fifo, 'يجب استلام الطلب الأقدم أولاً (#10)'),
      );
      await service.claim('o10', _preparer);
      expect(backend.byId('o10')['preparer_name'], _preparer.name);

      final queue = await service.liveQueue(_other);
      expect(queue.oldest?['id'], 'o11');
      await service.claim('o11', _other);
      expect(backend.byId('o11')['preparer_name'], _other.name);
    });

    test('ties break by id and closed orders are ignored', () {
      final queue = waitingQueue([
        _order(3, minute: 0),
        _order(2, minute: 0),
        _order(1, minute: 0, status: 'cancelled'),
        _order(4, minute: 0, status: 'delivered'),
      ], _now);
      expect(queue.map((o) => o['id']), ['o2', 'o3']);
    });

    test('two preparers racing for the same order: one wins', () async {
      given([_order(10, minute: 0), _order(11)]);
      final second = PreparerQueueService(backend, clock: () => _now);
      final results = await Future.wait([
        service
            .claim('o10', _preparer)
            .then((_) => true, onError: (_) => false),
        second.claim('o10', _other).then((_) => true, onError: (_) => false),
      ]);
      expect(results.where((won) => won), hasLength(1));
      expect(oldestWaitingOrder(backend.orders, _now)?['id'], 'o11');
    });
  });

  group('switch notification toggle', () {
    test('off suppresses every channel and on resumes at once', () async {
      SharedPreferences.setMockInitialValues(
          {PreparerSwitchNotifications.prefsKey: false});
      final prefs = PreparerSwitchNotifications();
      await prefs.load();
      expect(prefs.enabled, isFalse);

      final fired = <String>[];
      bool fire() => prefs.dispatch(
            sound: () => fired.add('sound'),
            voice: () => fired.add('voice'),
            banner: () => fired.add('banner'),
          );

      expect(fire(), isFalse);
      expect(fired, isEmpty);

      await prefs.setEnabled(true);
      expect(fire(), isTrue);
      expect(fired, ['sound', 'voice', 'banner']);
      final stored = await SharedPreferences.getInstance();
      expect(stored.getBool('notify_preparer_order_switch'), isTrue);

      fired.clear();
      await prefs.setEnabled(false);
      expect(fire(), isFalse);
      expect(fired, isEmpty);
      expect(stored.getBool('notify_preparer_order_switch'), isFalse);
    });

    test('defaults to on', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = PreparerSwitchNotifications();
      await prefs.load();
      expect(prefs.enabled, isTrue);
    });
  });

  group('dashboard', () {
    final prep = _preparer.copyWith(
      permissionKeys: {'can_switch_order', 'can_hold_order'},
      permissionsLoaded: true,
    );

    testWidgets('preparer sees the FIFO badge and locked newer order',
        (tester) async {
      final c = await _dashboard(tester, prep, [_live(11, 2), _live(10, 5)]);
      expect(find.byKey(const Key('fifo-priority-o10')), findsOneWidget);
      expect(find.byKey(const Key('fifo-locked-o11')), findsOneWidget);

      await _open(tester, c, 'o11');
      expect(find.byKey(const Key('action-start-prep')), findsNothing);
      final locked = find.byKey(const Key('action-start-prep-locked'));
      expect(locked, findsOneWidget);
      await tester.ensureVisible(locked);
      await tester.tap(locked);
      await tester.pump();
      expect(
          find.text('حسب أولوية الحضور، يجب استلام الطلب الأقدم أولاً (#10)'),
          findsOneWidget);

      await _open(tester, c, 'o10');
      expect(find.byKey(const Key('action-start-prep')), findsOneWidget);
      expect(
          find.byKey(const Key('preparer-locked-start-prep')), findsOneWidget);
    });

    testWidgets('overdue order locks switch and hold', (tester) async {
      final c = await _dashboard(tester, prep, [
        _live(7, 60, status: 'preparing', preparer: prep.name),
        _live(8, 1),
      ]);
      expect(find.byKey(const Key('preparer-queue-banner')), findsOneWidget);
      await _open(tester, c, 'o7');
      expect(
          find.byKey(const Key('action-switch-order-locked')), findsOneWidget);
      expect(find.byKey(const Key('action-hold-order-locked')), findsOneWidget);
      expect(find.byKey(const Key('prep-awaiting-cashier')), findsOneWidget);
    });

    testWidgets('admin keeps manual assignment and sees the badge',
        (tester) async {
      const admin = StaffSession(
          id: 'a1',
          name: 'مدير',
          role: 'admin',
          username: 'admin',
          permissionsLoaded: true);
      final c = await _dashboard(tester, admin, [_live(11, 2), _live(10, 5)]);
      expect(find.byKey(const Key('fifo-priority-o10')), findsOneWidget);
      expect(find.byKey(const Key('fifo-locked-o11')), findsNothing);
      await _open(tester, c, 'o11');
      expect(find.byKey(const Key('action-start-prep')), findsOneWidget);

      await tester.longPress(find.byKey(const Key('admin-alarm-mute')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('notify-preparer-order-switch')),
          findsOneWidget);
    });
  });
}
