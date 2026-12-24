import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

void main() {
  late MemoryMagazineProjects repo;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    repo = MemoryMagazineProjects();
    MagazineProjectRepository.debugOverride = repo;
  });
  tearDown(() => MagazineProjectRepository.debugOverride = null);

  Future<List<MagazineLaunchChoice?>> pumpLauncher(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final results = <MagazineLaunchChoice?>[];
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () async =>
                  results.add(await pickMagazineProject(context)),
              child: const Text('launch'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('launch'));
    await tester.pumpAndSettle();
    return results;
  }

  testWidgets('no saved projects opens a new magazine directly',
      (tester) async {
    final results = await pumpLauncher(tester);
    expect(find.byKey(const Key('magazine-launcher')), findsNothing);
    expect(results.single?.resumeProjectId, isNull);
  });

  testWidgets('launcher resumes the latest and manages the others',
      (tester) async {
    repo
      ..seed(
        id: 'old',
        title: 'مجلة نوفمبر',
        programLabels: ['#1700 — عروض الشتاء'],
        totalPages: 4,
        savedPagesCount: 1,
      )
      ..seed(
        id: 'new',
        title: 'مجلة الأسبوع',
        programIds: ['p1', 'p2'],
        programLabels: ['#1715 — عروض الحلواني', '#1716 — عروض الألبان'],
        totalPages: 6,
        savedPagesCount: 3,
      );
    final results = await pumpLauncher(tester);

    expect(find.byKey(const Key('magazine-launcher')), findsOneWidget);
    expect(find.text('مشاريع مجلة العروض'), findsOneWidget);
    final latest = find.byKey(const Key('magazine-latest-card'));
    expect(
      find.descendant(of: latest, matching: find.text('مجلة الأسبوع')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: latest, matching: find.text('محفوظ 3 من 6 صفحة')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: latest,
        matching: find.textContaining('#1715 — عروض الحلواني'),
      ),
      findsOneWidget,
    );
    expect(find.text('إكمال وتعديل هذه المجلة'), findsOneWidget);
    expect(find.byKey(const Key('magazine-project-old')), findsOneWidget);

    // تعديل الاسم
    await tester.tap(find.byKey(const Key('magazine-rename-old')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('magazine-rename-field')), 'مجلة الشتاء');
    await tester.tap(find.byKey(const Key('magazine-rename-save')));
    await tester.pumpAndSettle();
    expect(repo.rows['old']!['title'], 'مجلة الشتاء');
    expect(find.text('مجلة الشتاء'), findsOneWidget);

    // نسخ كمشروع جديد
    await tester.tap(find.byKey(const Key('magazine-duplicate-old')));
    await tester.pumpAndSettle();
    expect(repo.rows, hasLength(3));
    expect(find.text('نسخة من مجلة الشتاء'), findsWidgets);

    // حذف (soft delete, with confirmation)
    await tester.ensureVisible(find.byKey(const Key('magazine-delete-old')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('magazine-delete-old')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('magazine-delete-confirm')));
    await tester.pumpAndSettle();
    expect(repo.rows['old']!['is_deleted'], isTrue);
    expect(repo.rows, hasLength(3));
    expect(find.byKey(const Key('magazine-project-old')), findsNothing);

    await tester.tap(find.byKey(const Key('magazine-resume-latest')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('magazine-launcher')), findsNothing);
    expect(results.single?.resumeProjectId, 'new');
  });

  testWidgets('«إنشاء مجلة جديدة» starts a new magazine', (tester) async {
    repo.seed(id: 'p', title: 'مجلة قديمة');
    final results = await pumpLauncher(tester);
    await tester.tap(find.byKey(const Key('magazine-new-project')));
    await tester.pumpAndSettle();
    expect(results.single, isNotNull);
    expect(results.single!.resumeProjectId, isNull);
  });

  testWidgets('unsaved edits ask before leaving the studio', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () => showPromotionalMagazineGenerator(
              context,
              products: const [],
              programs: [
                MagazineProgramSource(
                  id: 'a',
                  description: 'عروض',
                  pageCount: 1,
                  lines: [
                    for (var i = 0; i < 4; i++)
                      PromoProgramLine(
                        barcode: 'a$i',
                        name: 'صنف $i',
                        retailPrice: 20,
                        offerPrice: 15,
                        pageNumber: 1,
                      ),
                  ],
                ),
              ],
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    Future<void> settle([int frames = 20]) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(find.text('open'));
    await settle();
    await tester.enterText(
        find.byKey(const Key('project-title-field')), 'مجلة رمضان');
    await settle(2);
    expect(find.text('تعديلات غير محفوظة •'), findsOneWidget);
    expect(repo.saves, 0);

    await tester.tap(find.byTooltip('رجوع').first);
    await settle(3);
    expect(find.byKey(const Key('studio-exit-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('studio-exit-cancel')));
    await settle(3);
    expect(find.byKey(const Key('studio-project-bar')), findsOneWidget);

    await tester.tap(find.byTooltip('رجوع').first);
    await settle(3);
    await tester.tap(find.byKey(const Key('studio-exit-save')));
    await settle(15);
    expect(find.byKey(const Key('studio-project-bar')), findsNothing);
    expect(repo.rows.values.single['title'], 'مجلة رمضان');
  });

  testWidgets('no auto-save: edits stay unsaved until «حفظ المشروع» / Ctrl+S',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: FilledButton(
            onPressed: () => showPromotionalMagazineGenerator(
              context,
              products: const [],
              programs: [
                MagazineProgramSource(
                  id: 'a',
                  description: 'عروض',
                  pageCount: 1,
                  lines: [
                    PromoProgramLine(
                      barcode: 'a0',
                      name: 'صنف',
                      retailPrice: 20,
                      offerPrice: 15,
                      pageNumber: 1,
                    ),
                  ],
                ),
              ],
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.enterText(
        find.byKey(const Key('project-title-field')), 'مجلة تلقائية');
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(repo.saves, 0);
    expect(find.text('تعديلات غير محفوظة •'), findsOneWidget);

    await tester.tap(find.byKey(const Key('project-save')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(repo.saves, 1);
    expect(repo.rows.values.single['title'], 'مجلة تلقائية');
    expect(find.textContaining('تم الحفظ ✓'), findsOneWidget);

    await tester.enterText(
        find.byKey(const Key('project-title-field')), 'مجلة يدوية');
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(repo.saves, 1);
    expect(find.text('تعديلات غير محفوظة •'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(repo.saves, 2);
    expect(repo.rows.values.single['title'], 'مجلة يدوية');
  });
}
