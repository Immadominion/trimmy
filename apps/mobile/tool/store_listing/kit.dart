import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Draws the Solana dApp Store artwork from the app's own images, at exact
/// pixel sizes. Run from apps/mobile:
///   flutter test tool/store_listing/render_test.dart
const violet = Color(0xFF6B4CF0),
    deep = Color(0xFF3A1FB8),
    night = Color(0xFF24107F),
    lilac = Color(0xFFB9A6FF),
    cream = Color(0xFFFFF8EC),
    gold = Color(0xFFFFC34D),
    mint = Color(0xFFA9E6CB),
    ink = Color(0xFF17104A);

final Map<String, ui.Image> _images = {};

Future<void> loadKit(WidgetTester tester, List<String> paths) async {
  await tester.runAsync(() async {
    for (final (family, file) in [
      ('Display', 'bricolage/BricolageGrotesque-Variable.ttf'),
      ('Body', 'manrope/Manrope-Variable.ttf'),
    ]) {
      final bytes = File('assets/fonts/$file').readAsBytesSync();
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
    }
    for (final path in paths) {
      final codec = await ui.instantiateImageCodec(
        File(path).readAsBytesSync(),
      );
      _images[path] = (await codec.getNextFrame()).image;
    }
  });
}

ui.Image art(String path) => _images[path]!;

const world = 'assets/images/career_world',
    sal = 'assets/images/ui_review/sal',
    ui0 = 'assets/images/ui_review';

/// Bold display text. [size] is in canvas pixels.
TextStyle display(double size, {Color color = Colors.white, double h = .96}) =>
    TextStyle(
      fontFamily: 'Display',
      fontSize: size,
      height: h,
      color: color,
      letterSpacing: -size * .028,
      fontVariations: const [
        FontVariation('wght', 800),
        FontVariation('opsz', 96),
        FontVariation('wdth', 100),
      ],
    );

TextStyle body(double size, {Color color = Colors.white, double w = 700}) =>
    TextStyle(
      fontFamily: 'Body',
      fontSize: size,
      height: 1.25,
      color: color,
      fontVariations: [FontVariation('wght', w)],
    );

/// One picture, placed by its bottom centre so buildings sit on the ground.
class Prop extends StatelessWidget {
  const Prop(
    this.path,
    this.x,
    this.bottom,
    this.width, {
    super.key,
    this.tint,
    this.amount = 0,
    this.turn = 0,
    this.flip = false,
    this.opacity = 1,
    this.blur = 0,
  });
  final String path;
  final double x, bottom, width, amount, turn, opacity, blur;
  final Color? tint;
  final bool flip;

  @override
  Widget build(BuildContext context) {
    final image = art(path), height = width * image.height / image.width;
    Widget child = RawImage(
      image: image,
      width: width,
      height: height,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.high,
    );
    if (tint != null && amount > 0) {
      child = ColorFiltered(
        colorFilter: ColorFilter.mode(
          tint!.withValues(alpha: amount),
          BlendMode.srcATop,
        ),
        child: child,
      );
    }
    if (blur > 0) {
      child = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: child,
      );
    }
    if (opacity < 1) child = Opacity(opacity: opacity, child: child);
    return Positioned(
      left: x - width / 2,
      top: bottom - height,
      child: Transform.rotate(
        angle: turn,
        child: Transform.flip(flipX: flip, child: child),
      ),
    );
  }
}

/// Soft sun rays from one point.
class Rays extends CustomPainter {
  const Rays(this.centre, this.radius, {this.alpha = .10, this.count = 14});
  final Offset centre;
  final double radius, alpha;
  final int count;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.white.withValues(alpha: alpha),
          Colors.white.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCircle(center: centre, radius: radius));
    const full = 6.283185307;
    for (var i = 0; i < count; i++) {
      canvas.drawPath(
        Path()
          ..moveTo(centre.dx, centre.dy)
          ..arcTo(
            Rect.fromCircle(center: centre, radius: radius),
            full * i / count,
            full / count / 2,
            false,
          )
          ..close(),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(Rays old) => false;
}

/// A four-point sparkle, as used through the app.
class Sparkle extends StatelessWidget {
  const Sparkle(this.x, this.y, this.size, {super.key, this.color = gold});
  final double x, y, size;
  final Color color;
  @override
  Widget build(BuildContext context) => Positioned(
    left: x - size / 2,
    top: y - size / 2,
    child: CustomPaint(
      size: Size.square(size),
      painter: _SparklePainter(color),
    ),
  );
}

class _SparklePainter extends CustomPainter {
  const _SparklePainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width, c = w / 2, q = w * .10;
    canvas.drawPath(
      Path()
        ..moveTo(c, 0)
        ..quadraticBezierTo(c + q, c - q, w, c)
        ..quadraticBezierTo(c + q, c + q, c, w)
        ..quadraticBezierTo(c - q, c + q, 0, c)
        ..quadraticBezierTo(c - q, c - q, c, 0),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_SparklePainter old) => old.color != color;
}

Future<void> renderPng(
  WidgetTester tester,
  Size size,
  String out,
  Widget child,
) async {
  final key = GlobalKey();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(size: size),
        child: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox.fromSize(size: size, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File(out)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}
