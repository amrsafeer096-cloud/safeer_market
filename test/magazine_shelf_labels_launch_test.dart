import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

void main() {
  setUp(() {
    MagazineProjectRepository.debugOverride = MemoryMagazineProjects();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => MagazineProjectRepository.debugOverride = null);

  testWidgets('studio shelf labels opens and back keeps the magazine',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        return Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => showPromotionalMagazineGenerator(
                context,
                products: const [],
                programs: [
                  MagazineProgramSource(
                    id: 'a',
                    description: 'عروض',
                    fujitsuPromId: 1,
                    pageCount: 1,
                    pageNames: const {1: 'جاردينو'},
                    lines: [
                      PromoProgramLine(
                        barcode: '6221',
                        name: 'زيت جاردينو',
                        retailPrice: 40,
                        offerPrice: 30,
                        pageNumber: 1,
                      ),
                    ],
                  ),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        );
      }),
    ));

    Future<void> settle([int frames = 16]) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    await tester.tap(find.text('open'));
    await settle();
    expect(find.byKey(const Key('studio-shelf-labels')), findsOneWidget);
    expect(find.text('زيت جاردينو'), findsWidgets);

    await tester.tap(find.byKey(const Key('studio-shelf-labels')));
    await settle();
    expect(find.byKey(const Key('shelf-labels-screen')), findsOneWidget);
    expect(find.text('زيت جاردينو'), findsWidgets);
    expect(find.byKey(const Key('shelf-keep-merged')), findsOneWidget);

    await tester.pageBack();
    await settle();
    expect(find.byKey(const Key('shelf-labels-screen')), findsNothing);
    expect(find.byKey(const Key('studio-shelf-labels')), findsOneWidget);
    expect(find.text('زيت جاردينو'), findsWidgets);
  });
}
