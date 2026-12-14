import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

/// The app mark: one flat glyph, filled at paint time with the launcher
/// icon's own body colours.
///
/// The mark is ALWAYS the night launcher icon's glyph — the bright-azure to
/// deep-azure ramp — in light and dark appearance alike (「始终用深色图标的
/// 主体部分做 logo」). It deliberately does not follow the theme colour: the
/// derived pale tints read as a light-blue logo rather than the app's mark.
/// The stops are sampled from `assets/app_icons/mithkax_default_night.png`.
const List<Color> _markBody = [
  Color(0xFF48B7FD),
  Color(0xFF20A0F7),
  Color(0xFF0C88EE),
  Color(0xFF0775E9),
  Color(0xFF0267EE),
];

/// The gradient every in-app [BrandMark] paints, in both appearances.
List<Color> brandMarkColors() => _markBody;

/// The share of a [BrandMark]'s box the glyph's ink fills, so a mark sitting
/// in a row keeps the weight the shipped rasters had.
const double _inkShare = 0.72;

/// Ink width over height: the glyph is 23 units wide on the 24 unit grid.
const double _aspect = 23 / 24;

/// The glyph on a 24 × 24 grid, vertically filling it and 23 units wide.
///
/// Traced from `tool/app_icons/mithkax_mark.svg`, the canonical geometry; a
/// change to either has to land in both.
final Path brandMarkGlyph = Path()
  ..moveTo(0.5, 9.354)
  ..cubicTo(0.5, 8.933, 0.5, 8.512, 0.67, 8.071)
  ..cubicTo(0.753, 7.855, 0.87, 7.652, 1.016, 7.472)
  ..cubicTo(1.313, 7.105, 1.678, 6.894, 2.043, 6.683)
  ..lineTo(12.394, 0.707)
  ..cubicTo(13.111, 0.293, 13.828, -0.121, 14.55, 0.033)
  ..cubicTo(14.854, 0.098, 15.131, 0.257, 15.339, 0.489)
  ..cubicTo(15.833, 1.037, 15.833, 1.865, 15.833, 2.692)
  ..lineTo(15.833, 5.191)
  ..cubicTo(15.833, 5.688, 15.833, 6.184, 16.13, 6.513)
  ..cubicTo(16.255, 6.652, 16.42, 6.748, 16.603, 6.787)
  ..cubicTo(17.036, 6.879, 17.466, 6.631, 17.896, 6.382)
  ..lineTo(20.061, 5.133)
  ..cubicTo(20.778, 4.719, 21.494, 4.305, 22.216, 4.459)
  ..cubicTo(22.521, 4.524, 22.797, 4.683, 23.006, 4.915)
  ..cubicTo(23.5, 5.463, 23.5, 6.291, 23.5, 7.119)
  ..lineTo(23.5, 19.072)
  ..cubicTo(23.5, 19.493, 23.5, 19.914, 23.33, 20.355)
  ..cubicTo(23.247, 20.572, 23.13, 20.774, 22.984, 20.955)
  ..cubicTo(22.687, 21.322, 22.322, 21.532, 21.957, 21.743)
  ..lineTo(19.272, 23.293)
  ..cubicTo(18.555, 23.707, 17.839, 24.121, 17.117, 23.967)
  ..cubicTo(16.812, 23.903, 16.535, 23.743, 16.327, 23.511)
  ..cubicTo(15.833, 22.963, 15.833, 22.135, 15.833, 21.308)
  ..lineTo(15.833, 18.809)
  ..cubicTo(15.833, 18.312, 15.833, 17.816, 15.537, 17.487)
  ..cubicTo(15.412, 17.348, 15.246, 17.252, 15.063, 17.213)
  ..cubicTo(14.63, 17.121, 14.2, 17.369, 13.77, 17.618)
  ..lineTo(11.606, 18.867)
  ..cubicTo(10.889, 19.281, 10.172, 19.695, 9.45, 19.541)
  ..cubicTo(9.146, 19.476, 8.869, 19.317, 8.661, 19.085)
  ..cubicTo(8.167, 18.537, 8.167, 17.709, 8.167, 16.881)
  ..lineTo(8.167, 14.382)
  ..cubicTo(8.167, 13.886, 8.167, 13.389, 7.87, 13.06)
  ..cubicTo(7.745, 12.922, 7.58, 12.826, 7.397, 12.787)
  ..cubicTo(6.964, 12.695, 6.534, 12.943, 6.104, 13.191)
  ..lineTo(3.939, 14.441)
  ..cubicTo(3.222, 14.855, 2.506, 15.268, 1.784, 15.115)
  ..cubicTo(1.479, 15.05, 1.203, 14.891, 0.994, 14.659)
  ..cubicTo(0.5, 14.111, 0.5, 13.283, 0.5, 12.455)
  ..close();

/// Paints [brandMarkGlyph] filled with the launcher icon's body gradient.
///
/// The fill is resolved while building. A `const` instance would be
/// canonicalised, and the element would be skipped whenever an ancestor
/// rebuilt, so a theme/appearance change would leave the old fill on screen —
/// both constructors stay non-const on purpose.
// ignore_for_file: prefer_const_constructors_in_immutables
class BrandMark extends StatelessWidget {
  /// A square [size] box whose ink fills [_inkShare] of it — the spacing the
  /// 1024 px rasters were drawn with, so existing layouts keep their weight.
  BrandMark({
    super.key,
    required double size,
    this.opacity = 1,
    this.colors,
    // Off by default: the white rim only reads as separation on the splash's
    // brand-ladder background; on cards, sheets and title bars it is a stray
    // halo around every logo placement.
    this.ring = false,
  }) : box = size,
       ink = null;

  /// The ink exactly [ink] tall, with the box hugging it. For layouts that
  /// space the mark by its geometry rather than by a square slot.
  BrandMark.ink({
    super.key,
    required this.ink,
    this.opacity = 1,
    this.colors,
    this.ring = false,
  }) : box = null;

  /// Square slot; the ink fills [_inkShare] of it. Null on [BrandMark.ink].
  final double? box;

  /// Ink height; the box hugs it. Null on the square constructor.
  final double? ink;

  /// Multiplies the fill's alpha, for watermarks.
  final double opacity;

  /// Overrides the theme-derived gradient (the splash keeps the pale one).
  final List<Color>? colors;

  /// Draws a hairline stroke along the glyph's own edge. Only the splash
  /// turns it on (the mark and the page share the brand ladder, so the white
  /// rim is what separates them there); [BrandMark.ink] never wears it
  /// because its box hugs the glyph and the stroke would fall outside.
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final inkHeight = ink ?? box! * _inkShare;
    final fill = colors ?? brandMarkColors();
    return SizedBox(
      width: box ?? inkHeight * _aspect,
      height: box ?? inkHeight,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (ring)
            Positioned.fill(
              child: CustomPaint(
                key: const ValueKey('brandMarkRing'),
                painter: _BrandMarkRingPainter(fill, opacity, inkHeight),
              ),
            ),
          SizedBox(
            width: inkHeight * _aspect,
            height: inkHeight,
            child: CustomPaint(
              key: const ValueKey('brandMarkInk'),
              painter: _BrandMarkPainter(fill, opacity),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrandMarkPainter extends CustomPainter {
  _BrandMarkPainter(this.colors, this.opacity);

  final List<Color> colors;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.scale(size.height / 24);
    final paint = Paint()
      ..isAntiAlias = true
      ..shader = LinearGradient(
        colors: [
          for (final color in colors)
            color.withValues(alpha: color.a * opacity),
        ],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(const Rect.fromLTWH(0, 0, 24, 24));
    canvas.drawPath(brandMarkGlyph, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BrandMarkPainter old) =>
      old.opacity != opacity || !listEquals(old.colors, colors);
}

/// The mark's hairline rim: a stroke tracing the glyph's own contour, not a
/// circle floating around it. The outline hugs the ink, so it reads as an edge
/// on the logo at every size (the splash used to paint a separate 176pt circle
/// with a visible gap around a 138pt glyph).
class _BrandMarkRingPainter extends CustomPainter {
  _BrandMarkRingPainter(this.colors, this.opacity, this.inkHeight);

  final List<Color> colors;
  final double opacity;
  final double inkHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final inkWidth = inkHeight * _aspect;
    final scale = inkHeight / 24;
    final origin = Offset(
      (size.width - inkWidth) / 2,
      (size.height - inkHeight) / 2,
    );
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(scale);
    // Widths are device-independent: a 2.4px halo at the splash's 138px ink,
    // shrinking with the mark so a 40px logo does not grow a fat border.
    final outer = math.max(1.1, inkHeight * 0.018) / scale;
    final inner = math.max(0.55, inkHeight * 0.0085) / scale;
    // White reads on the brand splash and on dark pages; the thin azure core
    // keeps the rim visible on white cards and sheets.
    canvas.drawPath(
      brandMarkGlyph,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outer
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true
        ..color = Colors.white.withValues(alpha: 0.92 * opacity),
    );
    canvas.drawPath(
      brandMarkGlyph,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = inner
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true
        ..color = Color.lerp(
          colors.first,
          Colors.white,
          0.18,
        )!.withValues(alpha: 0.8 * opacity),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BrandMarkRingPainter old) =>
      old.opacity != opacity ||
      old.inkHeight != inkHeight ||
      !listEquals(old.colors, colors);
}
