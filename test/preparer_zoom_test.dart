import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/presentation/widgets/preparer_zoom.dart';

/// A header bar + an order page of 40 rows that scrolls.
class _Host extends StatefulWidget {
  const _Host();

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  var order = 'a';
  final scroll = ScrollController();
  var extraBottomSeen = 0.0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        actions: [
          const PreparerZoomBar(),
          TextButton(
            key: const Key('next-order'),
            onPressed: () => setState(() => order = 'b'),
            child: const Text('next'),
          ),
        ],
      ),
      body: PreparerZoomable(
        key: ValueKey('zoom-$order'),
        builder: (context, extraBottom, physics) {
          extraBottomSeen = extraBottom;
          return ListView(
            key: const Key('page'),
            controller: scroll,
            physics: physics,
            padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + extraBottom),
            children: [
              for (var i = 0; i < 40; i++)
                SizedBox(height: 60, child: Text('صنف $i')),
            ],
          );
        },
      ),
    );
  }
}

Future<_HostState> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(500, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const ProviderScope(
    child: MaterialApp(home: _Host()),
  ));
  await tester.pump();
  await tester.pump();
  return tester.state<_HostState>(find.byType(_Host));
}

InteractiveViewer _viewer(WidgetTester tester) => tester
    .widget<InteractiveViewer>(find.byKey(const Key('preparer-zoom-viewer')));

String _label(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('prep-zoom-label'))).data!;

void main() {
  testWidgets('starts at 100 % with panning off and the page scrolling',
      (tester) async {
    final host = await _pump(tester);

    expect(_label(tester), '100%');
    final viewer = _viewer(tester);
    expect(viewer.minScale, 1.0);
    expect(viewer.maxScale, 5.0);
    expect(viewer.scaleEnabled, isTrue);
    expect(viewer.panEnabled, isFalse);

    // Plain vertical scrolling works with zero conflict.
    await tester.drag(find.byKey(const Key('page')), const Offset(0, -300));
    await tester.pump();
    expect(host.scroll.offset, greaterThan(250));
    expect(_label(tester), '100%');
  });

  testWidgets(
      '+ and − step by 25 % 25 % to 200 %, 50 % to 500 %; the badge resets',
      (tester) async {
    await _pump(tester);

    Future<void> tap(String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    await tap('prep-zoom-in');
    expect(_label(tester), '125%');
    expect(_viewer(tester).panEnabled, isTrue);
    await tap('prep-zoom-in');
    expect(_label(tester), '150%');
    await tap('prep-zoom-out');
    expect(_label(tester), '125%');

    for (var i = 0; i < 12; i++) {
      await tap('prep-zoom-in');
    }
    expect(_label(tester), '500%');
    // The + button stops at 500 %.
    expect(
      tester
          .widget<IconButton>(find.descendant(
              of: find.byKey(const Key('prep-zoom-in')),
              matching: find.byType(IconButton)))
          .onPressed,
      isNull,
    );

    await tap('prep-zoom-reset');
    expect(_label(tester), '100%');
    expect(_viewer(tester).panEnabled, isFalse);
    // − is disabled at 100 %.
    expect(
      tester
          .widget<IconButton>(find.descendant(
              of: find.byKey(const Key('prep-zoom-out')),
              matching: find.byType(IconButton)))
          .onPressed,
      isNull,
    );
  });

  testWidgets(
      'zooming enlarges the whole page and leaves room under the '
      'last row', (tester) async {
    final host = await _pump(tester);
    final before = tester.getSize(find.text('صنف 0'));

    await tester.tap(find.byKey(const Key('prep-zoom-in')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('prep-zoom-in')));
    await tester.pumpAndSettle();

    // 150 %: every row is bigger together, and the bottom padding grew so
    // the last row can still be scrolled into the visible part.
    final scale = _label(tester) == '150%' ? 1.5 : 0;
    expect(scale, 1.5);
    final transform = tester
        .widget<Transform>(find
            .descendant(
              of: find.byKey(const Key('preparer-zoom-viewer')),
              matching: find.byType(Transform),
            )
            .first)
        .transform;
    expect(transform.getMaxScaleOnAxis(), closeTo(1.5, 0.001));
    expect(host.extraBottomSeen, greaterThan(100));
    expect(before.height, 60);
  });

  testWidgets('the mouse wheel scrolls the page and never zooms it',
      (tester) async {
    final host = await _pump(tester);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(tester.getCenter(find.byKey(const Key('page')))),
    );
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 200)));
    await tester.pump();

    expect(host.scroll.offset, greaterThan(0));
    expect(_label(tester), '100%');

    // Scrolled to the very end the wheel still must not zoom.
    host.scroll.jumpTo(host.scroll.position.maxScrollExtent);
    await tester.pump();
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 200)));
    await tester.pump();
    expect(_label(tester), '100%');
  });

  testWidgets('switching to another order starts at 100 % again',
      (tester) async {
    await _pump(tester);
    await tester.tap(find.byKey(const Key('prep-zoom-in')));
    await tester.pumpAndSettle();
    expect(_label(tester), '125%');

    await tester.tap(find.byKey(const Key('next-order')));
    await tester.pumpAndSettle();

    expect(_label(tester), '100%');
    expect(_viewer(tester).panEnabled, isFalse);
  });

  testWidgets('the bar hides once the page is gone', (tester) async {
    await _pump(tester);
    expect(find.byKey(const Key('preparer-zoom-bar')), findsOneWidget);

    await tester.pumpWidget(const ProviderScope(
      child: MaterialApp(home: Scaffold(body: SizedBox())),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preparer-zoom-bar')), findsNothing);
  });

  testWidgets(
      'a second finger freezes list scrolling at once; lifting it '
      'restores scrolling', (tester) async {
    final host = await _pump(tester);
    ScrollPhysics? physics() =>
        tester.widget<ListView>(find.byKey(const Key('page'))).physics;

    expect(physics(), isNot(isA<NeverScrollableScrollPhysics>()));

    final center = tester.getCenter(find.byKey(const Key('page')));
    final a = await tester.startGesture(center);
    await tester.pump();
    expect(physics(), isNot(isA<NeverScrollableScrollPhysics>()));

    final b = await tester.startGesture(center + const Offset(80, 0));
    await tester.pump();
    expect(physics(), isA<NeverScrollableScrollPhysics>());

    await b.up();
    await tester.pump();
    expect(physics(), isNot(isA<NeverScrollableScrollPhysics>()));
    await a.up();
    await tester.pump();

    // A real two-finger pinch zooms on the first try, without the list
    // having scrolled.
    final g1 = await tester.startGesture(center - const Offset(20, 0));
    final g2 = await tester.startGesture(center + const Offset(20, 0));
    await tester.pump();
    await g1.moveBy(const Offset(-60, 0));
    await g2.moveBy(const Offset(60, 0));
    await tester.pump();
    await g1.up();
    await g2.up();
    await tester.pumpAndSettle();
    expect(_label(tester), isNot('100%'));
    expect(host.scroll.offset, 0);
    expect(physics(), isNot(isA<NeverScrollableScrollPhysics>()));
  });
}
