import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:safeer_market/core/utils/image_watermark.dart';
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
    expect(image.width, closeTo(160 * 0.28, 0.01));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity,
        inInclusiveRange(0.28, 0.35));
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
    expect(box.dx - topRight.dx, closeTo(SafeerWatermark.frameInset, 0.01));
    expect(topRight.dy - box.dy, closeTo(SafeerWatermark.frameInset, 0.01));
  });

  testWidgets('watermark is skipped on thumbnails under 56 px', (tester) async {
    await tester.pumpWidget(_host(48));
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('the white frame leaves a band above the photo for the mark',
      (tester) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 200,
          child: SafeerWatermarkFrame(
            child: ColoredBox(key: Key('photo'), color: Colors.red),
          ),
        ),
      ),
    ));
    await tester.pump();

    final frame = tester.getRect(find.byType(SafeerWatermarkFrame));
    final photo = tester.getRect(find.byKey(const Key('photo')));
    final mark = tester.getRect(find.byType(Image));

    // Pure white behind the photo.
    final white = tester
        .widgetList<ColoredBox>(find.descendant(
          of: find.byType(SafeerWatermarkFrame),
          matching: find.byType(ColoredBox),
        ))
        .any((box) => box.color == const Color(0xFFFFFFFF));
    expect(white, isTrue);
    // The mark is ~28 % of the width, in the top-right corner...
    expect(mark.width, closeTo(200 * 0.28, 0.01));
    expect(frame.right - mark.right, closeTo(SafeerWatermark.frameInset, 0.01));
    // ...entirely above the photo, which has white margins on every side.
    expect(mark.bottom, lessThanOrEqualTo(photo.top));
    expect(photo.left - frame.left, closeTo(200 * 0.05, 0.01));
    expect(frame.right - photo.right, closeTo(200 * 0.05, 0.01));
    expect(frame.bottom - photo.bottom, closeTo(200 * 0.05, 0.01));
  });

  testWidgets('the frame is skipped on thumbnails under 56 px', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 48,
            height: 48,
            child: SafeerWatermarkFrame(
              child: ColoredBox(key: Key('photo'), color: Colors.red),
            ),
          ),
        ),
      ),
    ));
    expect(tester.getSize(find.byKey(const Key('photo'))), const Size(48, 48));
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('baked image: square, white margins, mark top-right over '
      'a centred product', (tester) async {
    await tester.runAsync(() async {
      // A 600×400 solid red "product photo".
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 600, 400),
        ui.Paint()..color = const ui.Color(0xFFFF0000),
      );
      final source = await recorder.endRecording().toImage(600, 400);
      final sourcePng = (await source.toByteData(
        format: ui.ImageByteFormat.png,
      ))!
          .buffer
          .asUint8List();

      final baked = await bakeSafeerWatermark(sourcePng);
      expect(baked, isNotNull);

      final codec = await ui.instantiateImageCodec(baked!);
      final image = (await codec.getNextFrame()).image;
      expect(image.width, image.height);
      expect(image.width, greaterThanOrEqualTo(bakedMinSide.round()));
      final side = image.width;

      final raw = (await image.toByteData())!;
      ui.Color at(double fx, double fy) {
        final x = (fx * side).round().clamp(0, side - 1);
        final y = (fy * side).round().clamp(0, side - 1);
        final o = (y * side + x) * 4;
        return ui.Color.fromARGB(
          raw.getUint8(o + 3),
          raw.getUint8(o),
          raw.getUint8(o + 1),
          raw.getUint8(o + 2),
        );
      }

      const white = ui.Color(0xFFFFFFFF);
      // Margins (≥ 13 %) are pure white on every side.
      expect(at(0.05, 0.5), white);
      expect(at(0.95, 0.9), white);
      expect(at(0.5, 0.95), white);
      expect(at(0.05, 0.05), white);
      // The product is centred in the area under the top band.
      expect(at(0.5, 0.6).red, 255);
      expect(at(0.5, 0.6).green, lessThan(40));
      // The logo sits in the top-right corner, faded but visible.
      var markPixels = 0;
      for (var fx = 0.72; fx < 0.97; fx += 0.01) {
        for (var fy = 0.03; fy < 0.2; fy += 0.01) {
          if (at(fx, fy) != white) markPixels++;
        }
      }
      expect(markPixels, greaterThan(20));
      // ...and not in the top-left.
      expect(at(0.1, 0.1), white);
    });
  });
}