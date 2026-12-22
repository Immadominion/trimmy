import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'directions.dart';
import 'kit.dart';

const out = 'build/store_directions';

void main() {
  testWidgets('directions', (tester) async {
    // Real soft shadows; the test default draws them as solid shapes.
    debugDisableShadows = false;
    await loadKit(tester, [
      for (final name in [
        ...LightsOff.things,
        'bull',
        'ticker',
        'briefcase',
        'safe',
      ])
        '$world/$name.png',
      for (final coin in ['orange', 'lime', 'violet', 'blue'])
        '$orbit/coin-$coin-v2.png',
      '$sal/sal-deadpan-v2.png',
      '$sal/sal-skeptical-v2.png',
      '$ui0/trimmy-mark.png',
      deskShot,
    ]);
    for (final (name, panels) in [('a', afterHours()), ('b', posters())]) {
      for (var i = 0; i < panels.length; i++) {
        await renderPng(tester, page, '$out/$name-${i + 1}.png', panels[i]);
      }
    }
    const wide = Size(1200, 600);
    await renderPng(tester, wide, '$out/a-banner.png', const BannerA());
    await renderPng(tester, wide, '$out/b-banner.png', const BannerB());
    for (final MapEntry(:key, :value) in icons().entries) {
      await renderPng(tester, const Size(512, 512), '$out/icon-$key.png', value);
    }
    debugDisableShadows = true;
  });
}
