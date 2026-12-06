import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/addresses/domain/entities/address.dart';
import 'package:safeer_market/features/addresses/presentation/providers/addresses_providers.dart';
import 'package:safeer_market/features/auth/domain/entities/app_user.dart';
import 'package:safeer_market/features/auth/presentation/providers/auth_providers.dart';
import 'package:safeer_market/features/checkout/presentation/providers/checkout_providers.dart';
import 'package:safeer_market/features/checkout/presentation/widgets/delivery_instructions_section.dart';
import 'package:safeer_market/features/orders/domain/delivery_instructions.dart';

import 'test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('compatible instructions stay, bell options replace each other', () {
    var selected = DeliveryInstructions.toggle(
      const [],
      DeliveryInstructions.callOnArrival,
    );
    selected = DeliveryInstructions.toggle(
      selected,
      DeliveryInstructions.doNotRing,
    );
    expect(selected, [
      DeliveryInstructions.callOnArrival,
      DeliveryInstructions.doNotRing,
    ]);

    selected = DeliveryInstructions.toggle(
      selected,
      DeliveryInstructions.ringTheBell,
    );
    expect(selected, [
      DeliveryInstructions.callOnArrival,
      DeliveryInstructions.ringTheBell,
    ]);

    expect(
      DeliveryInstructions.receiptLine(selected),
      'تعليمات التوصيل: اتصل عند الوصول • اطرق الجرس',
    );
    expect(DeliveryInstructions.receiptLine(const []), isNull);
    expect(
      DeliveryInstructions.parse(['لا تطرق الجرس', 'اطرق الجرس']),
      [DeliveryInstructions.ringTheBell],
    );
  });

  testWidgets('checkout cards toggle and prefill from the address', (tester) async {
    final address = Address(
      id: 'addr-1',
      title: 'المنزل',
      area: 'مدينة نصر',
      street: 'شارع 9',
      building: '12',
      deliveryInstructions: const [
        DeliveryInstructions.callOnArrival,
        DeliveryInstructions.doNotRing,
      ],
    );
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(FakeAuthRepository(
        user: const AppUser(id: 'user-1', fullName: 'عمرو'),
      )),
      addressesRepositoryProvider.overrideWithValue(
        FakeAddressesRepository([address]),
      ),
    ]);
    addTearDown(container.dispose);

    container.read(selectedAddressIdProvider.notifier).state = address.id;
    await container.read(addressesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: DeliveryInstructionsSection(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('اتصل عند الوصول'), findsOneWidget);
    expect(find.text('لا تطرق الجرس'), findsOneWidget);
    expect(find.text('اتركه بالاستقبال'), findsOneWidget);
    expect(find.text('اطرق الجرس'), findsOneWidget);
    expect(
      find.text('استخدم تعليماتي لهذا العنوان في المرة القادمة'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));

    await tester.tap(find.text('اطرق الجرس'));
    await tester.pumpAndSettle();

    expect(
      container.read(checkoutDeliveryInstructionsProvider),
      [
        DeliveryInstructions.callOnArrival,
        DeliveryInstructions.ringTheBell,
      ],
    );
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(container.read(saveDeliveryInstructionsForAddressProvider), isTrue);
  });
}
