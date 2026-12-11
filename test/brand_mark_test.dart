//
//  brand_mark_test.dart
//
//  The in-app mark is ALWAYS the night launcher icon's glyph body — the
//  bright-azure to deep-azure ramp — in light and dark appearance alike. It
//  does not follow the theme colour: derived pale tints turned the logo into a
//  light-blue blob, which the user rejected. The frost ramp is reserved for
//  the splash, which paints the mark on the brand gradient.
//

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/components/brand_mark.dart';
import 'package:mithka/theme/app_theme.dart';

const _brandKey = ValueKey('brand-mark-capture');

/// Pumps [mark] on white and returns its opaque pixels as RGB triples.
Future<List<List<int>>> _paint(WidgetTester tester, Widget mark) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: ColoredBox(
        color: const Color(0xFFFFFFFF),
        child: RepaintBoundary(
          key: _brandKey,
          child: Center(child: mark),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_brandKey),
  );
  late final List<List<int>> pixels;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData();
    final bytes = data!.buffer.asUint8List();
    final out = <List<int>>[];
    for (var i = 0; i + 3 < bytes.length; i += 4) {
      if (bytes[i + 3] < 250) continue;
      final rgb = [bytes[i], bytes[i + 1], bytes[i + 2]];
      // Skip the white page itself.
      if (rgb[0] > 250 && rgb[1] > 250 && rgb[2] > 250) continue;
      out.add(rgb);
    }
    image.dispose();
    pixels = out;
  });
  return pixels;
}

List<double> _mean(List<List<int>> pixels) {
  final totals = [0.0, 0.0, 0.0];
  for (final pixel in pixels) {
    for (var i = 0; i < 3; i++) {
      totals[i] += pixel[i];
    }
  }
  return [for (final total in totals) total / pixels.length];
}

/// Captures [mark] on white and returns the raw RGBA bytes plus width.
Future<(List<int>, int)> _capture(WidgetTester tester, Widget mark) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: ColoredBox(
        color: const Color(0xFFFFFFFF),
        child: RepaintBoundary(
          key: _brandKey,
          child: Center(child: mark),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_brandKey),
  );
  late final (List<int>, int) result;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData();
    result = (data!.buffer.asUint8List(), image.width);
    image.dispose();
  });
  return result;
}

void main() {
  tearDown(() => AppTheme.applyBrand(const Color(AppTheme.defaultBrand)));

  test('the fill is the icon body, identical in both appearances', () {
    final body = brandMarkColors();
    expect(body.length, greaterThanOrEqualTo(3));
    // Bright azure at the top-left, deep azure at the bottom-right.
    expect(
      body.first.computeLuminance(),
      greaterThan(body.last.computeLuminance()),
    );
    for (final stop in body) {
      final hsl = HSLColor.fromColor(stop);
      expect(hsl.saturation, greaterThan(0.6), reason: '$stop');
      expect(hsl.hue, closeTo(210, 8), reason: 'the icon is azure: $stop');
    }
  });

  test('a custom theme colour never repaints the mark', () {
    final before = List<Color>.from(brandMarkColors());
    AppTheme.applyBrand(const Color(0xFFE0443E));
    expect(brandMarkColors(), before);
    AppTheme.applyBrand(const Color(0xFF1F9E4B));
    expect(brandMarkColors(), before);
  });

  testWidgets('a red theme still paints the azure mark', (tester) async {
    AppTheme.applyBrand(const Color(0xFFE0443E));

    final pixels = await _paint(tester, BrandMark(size: 120));
    expect(pixels, isNotEmpty);
    final mean = _mean(pixels);
    expect(mean[2], greaterThan(mean[0] + 60), reason: 'mean $mean');
    expect(mean[2], greaterThan(mean[1] + 20), reason: 'mean $mean');
  });

  testWidgets('the fill is a gradient, not one flat colour', (tester) async {
    final pixels = await _paint(tester, BrandMark(size: 120));
    final blues = pixels.map((pixel) => pixel[2]).toSet();
    expect(
      blues.length,
      greaterThan(8),
      reason: 'a flat fill would give one value',
    );
  });

  testWidgets('the square slot keeps the ink at 72% of its box', (
    tester,
  ) async {
    await tester.pumpWidget(Center(child: BrandMark(size: 100)));
    expect(tester.getSize(find.byType(BrandMark)), const Size(100, 100));

    final ink = tester.getSize(find.byKey(const ValueKey('brandMarkInk')));
    expect(ink.height, closeTo(72, 0.01));
    expect(ink.width / ink.height, closeTo(23 / 24, 0.001));
  });

  testWidgets('the square mark strokes the glyph edge', (tester) async {
    final (bytes, width) = await _capture(tester, BrandMark(size: 192));
    final imageHeight = bytes.length ~/ (width * 4);
    final markLeft = (width - 192) ~/ 2;
    final row = imageHeight ~/ 2;
    // Ink is 138 tall and 23/24 as wide, centred in the 192 box.
    final inkLeft = markLeft + ((192 - 192 * 0.72 * 23 / 24) / 2).round();
    bool blue(int x) {
      final i = (row * width + x) * 4;
      final r = bytes[i], g = bytes[i + 1], b = bytes[i + 2], a = bytes[i + 3];
      return a > 200 && b > r + 20 && b > g + 5;
    }

    // A separate circle used to float in this gap; a tight stroke leaves it
    // empty.
    expect(
      [
        for (var x = markLeft; x < inkLeft - 3; x++)
          if (blue(x)) x,
      ],
      isEmpty,
      reason: 'no rim floats away from the glyph',
    );
    // The stroke itself sits on the ink's left edge.
    expect(
      [
        for (var x = inkLeft - 3; x < inkLeft + 8; x++)
          if (blue(x)) x,
      ],
      isNotEmpty,
      reason: 'the hairline rim traces the glyph edge',
    );
  });

  testWidgets('the ink mark defaults to no rim', (tester) async {
    final (bytes, width) = await _capture(tester, BrandMark.ink(ink: 84));
    final cx = width ~/ 2;
    var ringPixel = false;
    for (var y = 2; y < 12; y++) {
      final i = (y * width + cx) * 4;
      final r = bytes[i], g = bytes[i + 1], b = bytes[i + 2], a = bytes[i + 3];
      if (a > 200 && b > r + 20 && b > g + 5) ringPixel = true;
    }
    expect(ringPixel, isFalse, reason: 'ring: false leaves the slot empty');
  });

  testWidgets('the ink constructor hugs the glyph', (tester) async {
    await tester.pumpWidget(Center(child: BrandMark.ink(ink: 84)));
    final box = tester.getSize(find.byType(BrandMark));
    expect(box.height, 84);
    expect(box.width, closeTo(84 * 23 / 24, 0.01));
  });
}
