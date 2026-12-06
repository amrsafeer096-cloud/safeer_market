import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/domain/phone_order.dart';
import 'package:safeer_market/features/admin/presentation/widgets/phone_order_customer_history_panel.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

const _ali = PhoneOrderCustomer(
  source: PhoneOrderCustomerSource.pos,
  posCustomerId: 1,
  fullName: 'علي',
  phone: '01000000001',
);
const _sara = PhoneOrderCustomer(
  source: PhoneOrderCustomerSource.pos,
  posCustomerId: 2,
  fullName: 'سارة',
  phone: '01000000002',
);

Widget _app(PhoneOrderCustomer customer) => ProviderScope(
      overrides: [overrideStaffSession()],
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
        home: Scaffold(
          body: SizedBox(
            width: 340,
            child: PhoneOrderCustomerHistoryPanel(customer: customer),
          ),
        ),
      ),
    );

TabController _tabs(WidgetTester tester) =>
    tester.widget<TabBar>(find.byType(TabBar)).controller!;

void main() {
  testWidgets('a customer opens on «أصناف العميل», with «الطلبات السابقة» '
      'right next to it', (tester) async {
    await tester.pumpWidget(_app(_ali));
    await tester.pumpAndSettle();

    expect(_tabs(tester).index, 0);
    expect(find.text('أصناف العميل'), findsOneWidget);
    expect(find.text('الطلبات السابقة'), findsOneWidget);
    // «أصناف العميل» is the first tab (right side in RTL), the other beside it.
    expect(
      tester.getCenter(find.text('أصناف العميل')).dx,
      greaterThan(tester.getCenter(find.text('الطلبات السابقة')).dx),
    );

    // Past orders are one tap away.
    await tester.tap(find.text('الطلبات السابقة'));
    await tester.pumpAndSettle();
    expect(_tabs(tester).index, 1);
  });

  testWidgets('opening another customer returns to «أصناف العميل»',
      (tester) async {
    await tester.pumpWidget(_app(_ali));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الطلبات السابقة'));
    await tester.pumpAndSettle();
    expect(_tabs(tester).index, 1);

    await tester.pumpWidget(_app(_sara));
    await tester.pumpAndSettle();
    expect(_tabs(tester).index, 0);
  });
}
