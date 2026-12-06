import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/home/presentation/widgets/safeer_watermark.dart';

Widget _host(double size) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            key: const Key('host'),
            width: size,
            height: size,
            child: const Stack(
              fit: StackFit.expand,
              children: [ColoredBox(color: Colors.white), SafeerWatermark()],
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('watermark shows on a card-sized image, faded and tap-proof',
      (tester) async {
    await tester.pumpWidget(_host(160));

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.width, closeTo(160 * 0.20, 0.01));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity,
        inInclusiveRange(0.22, 0.30));
    expect(
      find.descendant(
        of: find.byType(SafeerWatermark),
        matching: find.byType(IgnorePointer),
      ),
      findsOneWidget,
    );
    // Pinned to the top-right corner.
    final topRight = tester.getTopRight(find.byType(Image));
    final box = tester.getTopRight(find.byKey(const Key('host')));
    expect(box.dx - topRight.dx, closeTo(5, 0.01));
    expect(topRight.dy - box.dy, closeTo(5, 0.01));
  });

  testWidgets('watermark is skipped on thumbnails under 56 px', (tester) async {
    await tester.pumpWidget(_host(48));
    expect(find.byType(Image), findsNothing);
  });
}
