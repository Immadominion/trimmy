import 'dart:io';

import 'package:flutter/material.dart';

import 'kit.dart';

/// Six portrait previews cut from one Wall Street street, so the scene carries
/// on as people swipe. Objects may cross a panel edge; words and phones never do.
const panel = Size(1080, 1920), panels = 6;
const ground = 1770.0;

/// Phone captures from the Seeker, 1200 x 2670.
const shots = [
  'tool/store_listing/screens/desk.png',
  'tool/store_listing/screens/market.png',
  'tool/store_listing/screens/career.png',
  'tool/store_listing/screens/stock.png',
  'tool/store_listing/screens/real.png',
];

List<String> get availableShots => [
  for (final shot in shots)
    if (File(shot).existsSync()) shot,
];

class Phone extends StatelessWidget {
  const Phone(
    this.shot,
    this.x,
    this.top,
    this.width, {
    super.key,
    this.turn = 0,
  });
  final String shot;
  final double x, top, width, turn;
  @override
  Widget build(BuildContext context) {
    final edge = width * .026, height = width * 2670 / 1200;
    return Positioned(
      left: x - width / 2 - edge,
      top: top,
      child: Transform.rotate(
        angle: turn,
        child: Container(
          width: width + edge * 2,
          height: height + edge * 2,
          padding: EdgeInsets.all(edge),
          decoration: BoxDecoration(
            color: const Color(0xFF120A33),
            borderRadius: BorderRadius.circular(width * .125),
            border: Border.all(color: const Color(0xFF4A3B8F), width: 3),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66200A78),
                blurRadius: 70,
                offset: Offset(0, 40),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(width * .10),
            child: File(shot).existsSync()
                ? RawImage(
                    image: art(shot),
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.high,
                  )
                : const ColoredBox(color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class Headline extends StatelessWidget {
  const Headline(
    this.index,
    this.text,
    this.line, {
    super.key,
    this.size = 124,
    this.top = 118,
  });
  final int index;
  final String text, line;
  final double size, top;
  @override
  Widget build(BuildContext context) => Positioned(
    left: panel.width * index + 60,
    top: top,
    width: panel.width - 120,
    child: Column(
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: display(size).copyWith(
            shadows: const [
              Shadow(
                color: Color(0x553A1FB8),
                blurRadius: 26,
                offset: Offset(0, 8),
              ),
            ],
          ),
        ),
        const SizedBox(height: 26),
        Text(line, textAlign: TextAlign.center, style: body(42, w: 650)),
      ],
    ),
  );
}

class StreetPainter extends CustomPainter {
  const StreetPainter();
  @override
  void paint(Canvas canvas, Size s) {
    canvas
      ..drawRect(
        Rect.fromLTRB(0, ground - 60, s.width, s.height),
        Paint()..color = const Color(0xFFE9E0FF),
      )
      ..drawRect(
        Rect.fromLTRB(0, ground + 22, s.width, ground + 40),
        Paint()..color = const Color(0xFFBBA6FF),
      )
      ..drawRect(
        Rect.fromLTRB(0, ground + 40, s.width, s.height),
        Paint()..color = const Color(0xFF6E50E6),
      );
    for (var x = 40.0; x < s.width; x += 270) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, ground + 88, 140, 14),
          const Radius.circular(7),
        ),
        Paint()..color = const Color(0xFFFFD97D),
      );
    }
  }

  @override
  bool shouldRepaint(StreetPainter old) => false;
}

class Street6 extends StatelessWidget {
  const Street6({super.key});
  static double at(int index, double x) => panel.width * index + x;

  @override
  Widget build(BuildContext context) {
    final width = panel.width * panels;
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xFF5530EE),
                  Color(0xFF8562FA),
                  Color(0xFFCBBBFF),
                ],
                stops: [0, .52, 1],
              ),
            ),
          ),
        ),
        for (var i = 0; i < panels; i++)
          Positioned(
            left: panel.width * i,
            top: 0,
            width: panel.width,
            height: panel.height,
            child: ClipRect(
              child: CustomPaint(
                painter: Rays(
                  const Offset(540, 1120),
                  1500,
                  alpha: i == 0 ? .17 : .09,
                ),
              ),
            ),
          ),
        for (var i = 0; i * 330 < width + 330; i++)
          Prop(
            '$world/skyscraper.png',
            i * 330 + 20,
            ground + 90,
            i.isEven ? 860 : 700,
            tint: violet,
            amount: .76,
          ),
        for (var i = 0; i * 520 < width + 520; i++)
          Prop(
            '$world/skyscraper.png',
            i * 520 + 250,
            ground + 120,
            i % 3 == 0 ? 700 : 560,
            tint: violet,
            amount: .5,
          ),
        const Positioned.fill(child: CustomPaint(painter: StreetPainter())),

        // 1. Sal outside the exchange.
        Prop('$world/exchange.png', at(0, 540), ground - 20, 1020),
        Prop('$sal/sal-celebrating-v2.png', at(0, 540), ground + 92, 900),
        Prop('$world/bull.png', at(1, -40), ground + 96, 430),

        // 2. The desk.
        Phone(shots[0], at(1, 560), 560, 610, turn: -.035),
        Prop('$world/briefcase.png', at(1, 910), ground + 104, 330),
        Prop('$world/street-sign.png', at(2, 0), ground + 60, 330),

        // 3. The market.
        Phone(shots[1], at(2, 540), 560, 610, turn: .03),
        Prop('$world/ticker.png', at(2, 1040), ground + 86, 560),

        // 4. The career.
        Phone(shots[2], at(3, 560), 560, 610, turn: -.03),
        Prop('$world/taxi.png', at(3, 170), ground + 124, 420),
        Prop('$world/trophy.png', at(3, 940), ground + 100, 300),

        // 5. Reasons.
        Phone(shots[3], at(4, 520), 560, 610, turn: .035),
        Prop('$world/newspaper.png', at(4, 160), ground + 110, 320),
        Prop('$world/fountain.png', at(4, 1060), ground + 70, 470),

        // 6. Real mode.
        Phone(shots[4], at(5, 540), 560, 610, turn: -.03),
        Prop('$world/safe.png', at(5, 900), ground + 108, 370),
        Prop('$world/bell.png', at(5, 170), ground + 104, 280),

        const Headline(
          0,
          'Play your way up Wall Street',
          'The stock market game where\nyou start as the intern',
          size: 142,
          top: 250,
        ),
        Positioned(
          left: 0,
          top: 96,
          width: panel.width,
          child: Text(
            'trimmy',
            textAlign: TextAlign.center,
            style: display(96),
          ),
        ),
        const Headline(
          1,
          'Start rich.\nOn paper.',
          r'$10,000 in paper money, yours on day one',
        ),
        const Headline(
          2,
          'Real companies.\nLive prices.',
          'Trade the companies you already know',
        ),
        const Headline(
          3,
          'Clock in.\nLearn the job.',
          'Short workdays on the intern desk, with Sal',
        ),
        const Headline(
          4,
          'Own your\nreasons.',
          'Say why you bought. See why others did.',
        ),
        const Headline(
          5,
          'Ready for\nthe real one?',
          'Buy tokenized stocks with your Solana wallet',
        ),
        Sparkle(at(0, 800), 118, 52),
        Sparkle(at(1, 960), 150, 44),
        Sparkle(at(2, 960), 330, 36, color: Colors.white),
        Sparkle(at(3, 920), 170, 48),
        Sparkle(at(4, 130), 180, 40),
        Sparkle(at(5, 970), 140, 46),
      ],
    );
  }
}

/// Panel [index] on its own, cut from the whole street.
class Preview extends StatelessWidget {
  const Preview(this.index, {super.key});
  final int index;
  @override
  Widget build(BuildContext context) => ClipRect(
    child: OverflowBox(
      alignment: Alignment.topLeft,
      minWidth: panel.width * panels,
      maxWidth: panel.width * panels,
      minHeight: panel.height,
      maxHeight: panel.height,
      child: Transform.translate(
        offset: Offset(-panel.width * index, 0),
        child: const Street6(),
      ),
    ),
  );
}
