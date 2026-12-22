import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'kit.dart';

/// Store art directions. One object, one idea and a few words per panel.
const page = Size(1080, 1920);
const deskShot = 'tool/store_listing/screens/desk.png';
const salChair = '$ui0/sal-chair-welcome-v3-still.png';
const orbit = '$ui0/wall-street-orbit';

/// Everything on the desk, lights off: the wall behind each object.
class LightsOff extends StatelessWidget {
  const LightsOff({
    super.key,
    this.shift = 0,
    this.level = .13,
    this.glow = const Alignment(0, -.1),
    this.glowColor = const Color(0xFF8E6BFF),
    this.scale = 1,
  });
  final int shift;
  final double level, scale;
  final Alignment glow;
  final Color glowColor;

  static const things = [
    'calculator', 'coffee', 'clock', 'newspaper', 'headset', 'trophy',
    'magnifier', 'folders', 'bell', 'taxi', 'balance', 'mailbox', //
  ];

  @override
  Widget build(BuildContext context) {
    final l = level;
    return LayoutBuilder(
      builder: (context, box) {
        final cell = 520.0 * scale;
        final cols = (box.maxWidth / cell).ceil() + 1,
            rows = (box.maxHeight / cell).ceil() + 1;
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            const Positioned.fill(child: ColoredBox(color: Color(0xFF0B0A10))),
            Positioned.fill(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: 5 * scale,
                  sigmaY: 5 * scale,
                ),
                child: ColorFiltered(
                  colorFilter: ColorFilter.matrix([
                    .30 * l, .59 * l, .11 * l, 0, 6, //
                    .29 * l, .57 * l, .11 * l, 0, 5,
                    .36 * l, .68 * l, .14 * l, 0, 10,
                    0, 0, 0, 1, 0,
                  ]),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      for (var r = 0; r < rows; r++)
                        for (var c = 0; c < cols; c++)
                          Prop(
                            '$world/${things[(r * 5 + c * 3 + shift) % things.length]}.png',
                            c * cell + (r.isOdd ? 0 : cell * .5) - cell * .1,
                            r * cell + cell * .9,
                            cell * .86,
                          ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: glow,
                    radius: .85,
                    colors: [
                      glowColor.withValues(alpha: .20),
                      glowColor.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Darkens the top and bottom so words always sit on quiet black.
class Fade extends StatelessWidget {
  const Fade({super.key, this.top = .30, this.bottom = .30});
  final double top, bottom;
  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0, top * .45, top, 1 - bottom, 1 - bottom * .45, 1],
          colors: const [
            Color(0xFF08070C),
            Color(0xE608070C),
            Color(0x0008070C),
            Color(0x0008070C),
            Color(0xE608070C),
            Color(0xFF08070C),
          ],
        ),
      ),
    ),
  );
}

/// The one lit object, floating clear of the wall.
class Hero3D extends StatelessWidget {
  const Hero3D(
    this.path,
    this.x,
    this.bottom,
    this.width, {
    super.key,
    this.turn = 0,
    this.flip = false,
    this.drop = 70,
    this.shade = .85,
  });
  final String path;
  final double x, bottom, width, turn, drop, shade;
  final bool flip;
  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Prop(
          path,
          x + drop * .45,
          bottom + drop,
          width,
          turn: turn,
          flip: flip,
          tint: Colors.black,
          amount: 1,
          blur: 34,
          opacity: shade,
        ),
        Prop(path, x, bottom, width, turn: turn, flip: flip),
      ],
    ),
  );
}

/// Small bold headline and one plain sentence.
class Words extends StatelessWidget {
  const Words(
    this.head,
    this.line, {
    super.key,
    this.y = 130,
    this.fromBottom = false,
    this.color = Colors.white,
    this.right = false,
    this.size = 104,
  });
  final String head, line;
  final double y, size;
  final bool fromBottom, right;
  final Color color;
  @override
  Widget build(BuildContext context) => Positioned(
    left: 84,
    right: 84,
    top: fromBottom ? null : y,
    bottom: fromBottom ? y : null,
    child: Column(
      crossAxisAlignment: right
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          head,
          textAlign: right ? TextAlign.right : TextAlign.left,
          style: display(size, color: color, h: 1),
        ),
        const SizedBox(height: 26),
        Text(
          line,
          textAlign: right ? TextAlign.right : TextAlign.left,
          style: body(51, color: color.withValues(alpha: .84), w: 500),
        ),
      ],
    ),
  );
}

class Lockup extends StatelessWidget {
  const Lockup({super.key, this.size = 66, this.color = Colors.white});
  final double size;
  final Color color;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      RawImage(image: art('$ui0/trimmy-mark.png'), width: size * 1.35),
      SizedBox(width: size * .2),
      Text('trimmy', style: display(size, color: color, h: 1)),
    ],
  );
}

/// The balance card exactly as the app shows it, lifted off the screen.
class BalanceCard extends StatelessWidget {
  const BalanceCard({super.key, required this.width});
  final double width;
  static const source = Rect.fromLTRB(78, 452, 1121, 1211);
  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: width * source.height / source.width,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(width * .082),
      boxShadow: const [
        BoxShadow(
          color: Color(0xB3000000),
          blurRadius: 150,
          offset: Offset(20, 70),
        ),
        BoxShadow(color: Color(0x556B4CF0), blurRadius: 260),
      ],
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(width * .082),
      child: CustomPaint(painter: _Crop(art(deskShot), source)),
    ),
  );
}

class _Crop extends CustomPainter {
  const _Crop(this.image, this.source);
  final ui.Image image;
  final Rect source;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawImageRect(
    image,
    source,
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.high,
  );
  @override
  bool shouldRepaint(_Crop old) => false;
}

/// Names on the board, each with a coin for a bullet.
class Names extends StatelessWidget {
  const Names({super.key, required this.bottom});
  final double bottom;
  static const rows = [
    ('TESLA', 'orange'),
    ('NVIDIA', 'lime'),
    ('APPLE', 'violet'),
    ('META', 'blue'),
    ('AMAZON', 'orange'),
    ('MICROSOFT', 'lime'),
  ];
  @override
  Widget build(BuildContext context) => Positioned(
    left: 84,
    right: 84,
    bottom: bottom,
    child: Wrap(
      runSpacing: 34,
      children: [
        for (final (name, coin) in rows)
          SizedBox(
            width: 456,
            child: Row(
              children: [
                RawImage(
                  image: art('$orbit/coin-$coin-v2.png'),
                  width: 68,
                  height: 68,
                ),
                const SizedBox(width: 24),
                Text(name, style: body(46, w: 700).copyWith(letterSpacing: 3)),
              ],
            ),
          ),
      ],
    ),
  );
}

/// Direction A: lights off, one thing lit.
List<Widget> afterHours() => [
  Stack(
    children: [
      const Positioned.fill(child: LightsOff(shift: 0)),
      const Fade(top: .34, bottom: .20),
      const Hero3D('$world/bull.png', 545, 1610, 1290, turn: -.05),
      Positioned(
        left: 0,
        right: 0,
        top: 150,
        child: Text(
          'Wall Street,\nbut fun.',
          textAlign: TextAlign.center,
          style: display(168, h: .98),
        ),
      ),
      const Positioned(
        left: 0,
        right: 0,
        bottom: 118,
        child: Center(child: Lockup()),
      ),
    ],
  ),
  Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      const Positioned.fill(child: LightsOff(shift: 4)),
      const Fade(top: .20, bottom: .36),
      Positioned(
        left: 96,
        top: 330,
        child: Transform.rotate(
          angle: -.17,
          child: const BalanceCard(width: 1180),
        ),
      ),
      const Words(
        '\$10,000 to\npractice with',
        'Paper money, live prices.\nYour rent is safe.',
        y: 140,
        fromBottom: true,
      ),
    ],
  ),
  const Stack(
    children: [
      Positioned.fill(child: LightsOff(shift: 7)),
      Fade(top: .30, bottom: .34),
      Hero3D('$world/ticker.png', 600, 1450, 1240, turn: -.03),
      Words('Names you know', 'Tokenized stocks, on your phone.'),
      Names(bottom: 150),
    ],
  ),
  const Stack(
    children: [
      Positioned.fill(
        child: LightsOff(shift: 2, glow: Alignment(0, .1), level: .11),
      ),
      Fade(top: .16, bottom: .10),
      Hero3D('$sal/sal-deadpan-v2.png', 540, 2560, 1900, drop: 30),
      Words('Meet your boss', 'Sal has seen every crash.\nHe has notes.'),
    ],
  ),
  const Stack(
    children: [
      Positioned.fill(child: LightsOff(shift: 9)),
      Fade(top: .14, bottom: .34),
      Hero3D('$world/briefcase.png', 560, 1390, 1230, turn: .04),
      Words(
        'Day 1 starts now',
        'Short jobs that teach you to read a company before you buy it.',
        y: 140,
        fromBottom: true,
      ),
    ],
  ),
  const Stack(
    children: [
      Positioned.fill(
        child: LightsOff(shift: 5, glowColor: Color(0xFFFFC34D)),
      ),
      Fade(top: .30, bottom: .16),
      Hero3D('$world/safe.png', 560, 1800, 1300, turn: -.03),
      Words(
        'Go real when\nyou\u2019re ready',
        'Buy with USDC, from your own wallet.',
      ),
    ],
  ),
];

/// Direction B: loud colour, giant words, the object standing in front of them.
class Poster extends StatelessWidget {
  const Poster({
    super.key,
    required this.color,
    required this.text,
    required this.words,
    required this.size,
    required this.hero,
    required this.line,
    this.top = 96,
  });
  final Color color, text;
  final String words, line;
  final double size, top;
  final Widget hero;
  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      Positioned.fill(child: ColoredBox(color: color)),
      Positioned(
        left: 56,
        right: 0,
        top: top,
        child: Text(
          words,
          softWrap: false,
          overflow: TextOverflow.visible,
          style: display(size, color: text, h: .84),
        ),
      ),
      hero,
      Positioned(
        left: 64,
        right: 64,
        bottom: 84,
        child: Text(line, style: body(54, color: text, w: 700)),
      ),
    ],
  );
}

List<Widget> posters() => const [
  Poster(
    color: Color(0xFF6B4CF0),
    text: Colors.white,
    words: 'Wall\nStreet,\nbut fun.',
    size: 300,
    line: 'trimmy',
    hero: Hero3D(
      '$world/bull.png',
      570,
      1830,
      1090,
      turn: -.05,
      shade: .30,
      drop: 40,
    ),
  ),
  Poster(
    color: Color(0xFFA9E6CB),
    text: ink,
    words: '\$10k.\nNot\nreal.',
    size: 380,
    line: 'Practice with paper money at live prices.',
    hero: Hero3D(
      '$world/calculator.png',
      700,
      1730,
      740,
      turn: .1,
      shade: .25,
      drop: 40,
    ),
  ),
  Poster(
    color: Color(0xFFFFC34D),
    text: ink,
    words: 'Meet\nyour\nboss.',
    size: 380,
    line: '',
    hero: Hero3D(
      '$sal/sal-skeptical-v2.png',
      620,
      2210,
      1230,
      shade: .22,
      drop: 24,
    ),
  ),
  Poster(
    color: cream,
    text: deep,
    words: 'Go real\nwhen\nready.',
    size: 300,
    line: 'Buy tokenized stocks with USDC, from your own wallet.',
    hero: Hero3D(
      '$world/safe.png',
      560,
      1750,
      1020,
      shade: .22,
      drop: 40,
    ),
  ),
];

class BannerA extends StatelessWidget {
  const BannerA({super.key});
  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      const Positioned.fill(
        child: LightsOff(shift: 0, scale: .46, level: .17),
      ),
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xF008070C), Color(0x0008070C)],
              stops: [.08, .52],
            ),
          ),
        ),
      ),
      const Hero3D('$world/bull.png', 604, 640, 520, turn: -.05, drop: 30),
      Positioned(
        left: 0,
        right: 0,
        top: 46,
        child: Text(
          'Wall Street, but fun.',
          textAlign: TextAlign.center,
          style: display(58, h: 1),
        ),
      ),
    ],
  );
}

class BannerB extends StatelessWidget {
  const BannerB({super.key});
  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      const Positioned.fill(child: ColoredBox(color: violet)),
      Positioned(
        left: 0,
        right: 0,
        top: 34,
        child: Text(
          'trimmy',
          textAlign: TextAlign.center,
          softWrap: false,
          style: display(176, h: 1),
        ),
      ),
      const Hero3D(
        '$world/bull.png',
        604,
        650,
        490,
        turn: -.05,
        drop: 20,
        shade: .3,
      ),
    ],
  );
}

/// Icon ideas, 512 square and opaque.
Map<String, Widget> icons() => {
  'mark': Stack(
    children: const [
      Positioned.fill(child: ColoredBox(color: Color(0xFF0B0A10))),
      Hero3D('$ui0/trimmy-mark.png', 256, 508, 520, drop: 0, shade: 0),
    ],
  ),
  'bull': const Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      Positioned.fill(child: ColoredBox(color: violet)),
      Hero3D('$world/bull.png', 186, 640, 700, drop: 14, shade: .35),
    ],
  ),
  'sal': const Stack(
    clipBehavior: Clip.hardEdge,
    children: [
      Positioned.fill(child: ColoredBox(color: gold)),
      Hero3D('$sal/sal-skeptical-v2.png', 256, 892, 890, drop: 8, shade: .2),
    ],
  ),
};
