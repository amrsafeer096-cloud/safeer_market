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

  testWidgets(
      'the frame keeps the photo full-size with the mark over its '
      'top-right corner', (tester) async {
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
    // No extra padding: the photo fills the whole box.
    expect(photo, frame);
    // The mark is ~28 % of the width, faded, in the top-right corner, over
    // the photo.
    expect(mark.width, closeTo(200 * 0.28, 0.01));
    expect(frame.right - mark.right, closeTo(SafeerWatermark.frameInset, 0.01));
    expect(mark.top - frame.top, closeTo(SafeerWatermark.frameInset, 0.01));
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity,
        inInclusiveRange(0.25, 0.32));
  });

  testWidgets('showMark: false leaves only the photo (baked-in mark)',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 200,
          height: 200,
          child: SafeerWatermarkFrame(
            showMark: false,
            child: ColoredBox(key: Key('photo'), color: Colors.red),
          ),
        ),
      ),
    ));
    expect(find.byType(Image), findsNothing);
    expect(
        tester.getSize(find.byKey(const Key('photo'))), const Size(200, 200));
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

  testWidgets(
      'baked image: full size on white, mark top-right over the '
      'product', (tester) async {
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
      // Same size and aspect as the photo: no margin added.
      expect(image.width, 600);
      expect(image.height, 400);

      final raw = (await image.toByteData())!;
      ui.Color at(double fx, double fy) {
        final x = (fx * image.width).round().clamp(0, image.width - 1);
        final y = (fy * image.height).round().clamp(0, image.height - 1);
        final o = (y * image.width + x) * 4;
        return ui.Color.fromARGB(
          raw.getUint8(o + 3),
          raw.getUint8(o),
          raw.getUint8(o + 1),
          raw.getUint8(o + 2),
        );
      }

      // The product fills the picture right up to the edges.
      expect(at(0.02, 0.5).red, 255);
      expect(at(0.02, 0.5).green, lessThan(40));
      expect(at(0.5, 0.98).green, lessThan(40));
      expect(at(0.1, 0.1).green, lessThan(40));
      expect(at(0.5, 0.5).green, lessThan(40));
      // The logo, faded, over the top-right corner of the photo: some pixels
      // there are no longer pure red.
      var markPixels = 0;
      for (var fx = 0.7; fx < 0.97; fx += 0.01) {
        for (var fy = 0.03; fy < 0.2; fy += 0.01) {
          final c = at(fx, fy);
          if (c.green > 40 || c.red < 250) markPixels++;
        }
      }
      expect(markPixels, greaterThan(20));
    });
  });

  testWidgets('baked image: long side is capped, aspect kept', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 800, 400),
        ui.Paint()..color = const ui.Color(0xFF00AA00),
      );
      final source = await recorder.endRecording().toImage(800, 400);
      final png = (await source.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final baked = await bakeSafeerWatermark(png, maxSide: 400);
      final image =
          (await (await ui.instantiateImageCodec(baked!)).getNextFrame()).image;
      expect((image.width, image.height), (400, 200));
    });
  });
}
