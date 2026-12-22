import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'kit.dart';
import 'previews.dart';

const out = String.fromEnvironment('OUT', defaultValue: 'build/store_listing');

const props = [
  '$world/skyscraper.png',
  '$world/exchange.png',
  '$world/bull.png',
  '$world/taxi.png',
  '$world/bell.png',
  '$world/ticker.png',
  '$world/trophy.png',
  '$world/newspaper.png',
  '$world/coffee.png',
  '$world/plant.png',
  '$world/lobby.png',
  '$world/street-sign.png',
  '$world/subway.png',
  '$world/bridge.png',
  '$world/fountain.png',
  '$world/safe.png',
  '$world/briefcase.png',
  '$world/desk.png',
  '$sal/sal-celebrating-v2.png',
  '$sal/sal-proud-v2.png',
  '$ui0/trimmy-mark.png',
  '$ui0/rookie-briefcase-v1.png',
];

/// The far and near rows of towers, tinted into the sky for depth.
List<Widget> towers(double ground, List<(double, double)> row, double tint) => [
  for (final (x, w) in row)
    Prop('$world/skyscraper.png', x, ground, w, tint: violet, amount: tint),
];

class Street extends CustomPainter {
  const Street(this.y);
  final double y;
  @override
  void paint(Canvas canvas, Size s) {
    final top = Path()
      ..moveTo(0, y)
      ..quadraticBezierTo(s.width / 2, y - s.width * .03, s.width, y)
      ..lineTo(s.width, s.height)
      ..lineTo(0, s.height)
      ..close();
    canvas.drawPath(top, Paint()..color = const Color(0xFFE9E0FF));
    canvas.drawPath(
      top.shift(const Offset(0, 26)),
      Paint()..color = const Color(0xFFCDBDFF),
    );
  }

  @override
  bool shouldRepaint(Street old) => old.y != y;
}

/// Icon: the brand mark, enlarged, on a background that holds up on black.
class StoreIcon extends StatelessWidget {
  const StoreIcon({super.key, required this.colors, this.lift = 0});
  final List<Color> colors;
  final double lift;
  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-.3, -.5),
              radius: 1.15,
              colors: colors,
            ),
          ),
        ),
      ),
      if (lift > 0)
        Prop(
          '$ui0/trimmy-mark.png',
          256,
          512,
          470,
          tint: night,
          amount: 1,
          opacity: .34,
          blur: 16,
        ),
      Prop(
        '$ui0/trimmy-mark.png',
        256,
        490,
        470,
        tint: Colors.white,
        amount: lift,
      ),
      if (lift > 0) const Sparkle(372, 150, 74),
    ],
  );
}

class Banner1200 extends StatelessWidget {
  const Banner1200({super.key});
  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF5B35F2), Color(0xFF8E6BFF), Color(0xFFC9B8FF)],
              stops: [0, .55, 1],
            ),
          ),
        ),
      ),
      const Positioned.fill(
        child: CustomPaint(painter: Rays(Offset(600, 350), 900, alpha: .17)),
      ),
      ...towers(660, const [
        (-10, 470),
        (150, 560),
        (330, 500),
        (470, 380),
        (735, 390),
        (875, 520),
        (1045, 570),
        (1215, 480),
      ], .74),
      ...towers(690, const [
        (60, 520),
        (245, 430),
        (960, 440),
        (1145, 530),
      ], .46),
      const Positioned.fill(child: CustomPaint(painter: Street(548))),
      const Prop('$world/exchange.png', 322, 584, 330),
      const Prop('$world/ticker.png', 905, 566, 315),
      const Prop('$world/bull.png', 122, 612, 255),
      const Prop('$world/taxi.png', 1098, 616, 250, flip: true),
      const Prop('$sal/sal-celebrating-v2.png', 600, 632, 400),
      Positioned(
        left: 0,
        right: 0,
        top: 76,
        child: Text(
          'trimmy',
          textAlign: TextAlign.center,
          style: display(138, h: 1).copyWith(
            shadows: const [
              Shadow(
                color: Color(0x553A1FB8),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
          ),
        ),
      ),
      const Sparkle(822, 100, 46),
      const Sparkle(860, 146, 22, color: Colors.white),
      const Sparkle(372, 214, 26, color: Colors.white),
    ],
  );
}

void main() {
  testWidgets('banner', (tester) async {
    await loadKit(tester, props);
    await renderPng(
      tester,
      const Size(1200, 600),
      '$out/banner.png',
      const Banner1200(),
    );
  });
  testWidgets('icons', (tester) async {
    await loadKit(tester, props);
    const s = Size(512, 512);
    await renderPng(
      tester,
      s,
      '$out/icon-cream.png',
      const StoreIcon(colors: [Color(0xFFFFFDF6), Color(0xFFFFF3DC)]),
    );
    await renderPng(
      tester,
      s,
      '$out/icon-violet.png',
      const StoreIcon(
        colors: [Color(0xFF8D6BFF), Color(0xFF4A27D9)],
        lift: .62,
      ),
    );
  });
  // The launcher's front layer: the violet icon without its background, which
  // android/app/src/main/res/drawable/ic_launcher_background.xml draws.
  testWidgets('launcher', (tester) async {
    await loadKit(tester, props);
    await renderPng(
      tester,
      const Size(512, 512),
      '$out/icon-mark.png',
      const StoreIcon(
        colors: [Color(0x008D6BFF), Color(0x004A27D9)],
        lift: .62,
      ),
    );
  });
  testWidgets('previews', (tester) async {
    await loadKit(tester, [...props, ...availableShots]);
    for (var i = 0; i < panels; i++) {
      await renderPng(tester, panel, '$out/preview-${i + 1}.png', Preview(i));
    }
  });
}
