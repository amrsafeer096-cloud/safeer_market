// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/widgets/top_countdown_notification.dart';

Future<BuildContext> _pump(WidgetTester tester) async {
  late BuildContext ctx;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(builder: (c) {
        ctx = c;
        return const SizedBox.expand();
      }),
    ),
  ));
  return ctx;
}

void main() {
  testWidgets('counts down from 5 and closes itself', (tester) async {
    final ctx = await _pump(tester);
    var closed = false;
    TopCountdownNotification.show(ctx, title: 'تنبيه', message: 'x')
        .then((_) => closed = true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('تنبيه'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('4'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('تنبيه'), findsNothing);
    expect(closed, isTrue);
    expect(TopCountdownNotification.isShowing, isFalse);
  });

  testWidgets('the dismissing Enter never reaches the focused widget',
      (tester) async {
    var enters = 0;
    final focus = FocusNode();
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (c) {
          ctx = c;
          return Focus(
            focusNode: focus,
            autofocus: true,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.enter) {
                enters++;
              }
              return KeyEventResult.handled;
            },
            child: const SizedBox.expand(),
          );
        }),
      ),
    ));
    await tester.pump();
    final original =
        ServicesBinding.instance.keyEventManager.keyMessageHandler;

    TopCountdownNotification.show(ctx, title: 'تنبيه');
    await tester.pump(const Duration(milliseconds: 300));
    expect(TopCountdownNotification.suppressesSubmit, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('تنبيه'), findsNothing);
    expect(enters, 0);
    expect(
      identical(
        ServicesBinding.instance.keyEventManager.keyMessageHandler,
        original,
      ),
      isTrue,
    );

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 450)),
    );
    expect(TopCountdownNotification.suppressesSubmit, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(enters, 1);
    focus.dispose();
  });

  testWidgets('Enter closes the newest first, then Escape the next',
      (tester) async {
    final ctx = await _pump(tester);
    TopCountdownNotification.show(ctx, title: 'الأول');
    TopCountdownNotification.show(ctx, title: 'الثاني');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('الأول'), findsOneWidget);
    expect(find.text('الثاني'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('الثاني'), findsNothing);
    expect(find.text('الأول'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('الأول'), findsNothing);
    expect(TopCountdownNotification.isShowing, isFalse);
  });
}
