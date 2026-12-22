import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../design/product_theme.dart';
import 'product_tab_top.dart';

enum ProductTab { desk, market, floor, profile }

class ProductShell extends StatefulWidget {
  const ProductShell({
    super.key,
    required this.desk,
    required this.market,
    required this.floor,
    required this.profile,
    this.initialTab = ProductTab.desk,
    this.onTabChanged,
  });

  final Widget desk, market, floor, profile;
  final ProductTab initialTab;
  final ValueChanged<ProductTab>? onTabChanged;

  @override
  State<ProductShell> createState() => ProductShellState();
}

class _TabSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}

class ProductShellState extends State<ProductShell> {
  late var _tab = widget.initialTab;
  ProductTab? _playingIcon;
  Timer? _iconTimer;
  // One scroll and one signal per tab, so going back to the start moves
  // only the open tab.
  final _scrolls = [for (final _ in ProductTab.values) ScrollController()];
  final _tops = [for (final _ in ProductTab.values) _TabSignal()];

  @override
  void initState() {
    super.initState();
    _playIcon(widget.initialTab);
  }

  @override
  void dispose() {
    _iconTimer?.cancel();
    for (final scroll in _scrolls) {
      scroll.dispose();
    }
    for (final top in _tops) {
      top.dispose();
    }
    super.dispose();
  }

  void _playIcon(ProductTab tab) {
    _iconTimer?.cancel();
    _playingIcon = tab;
    _iconTimer = Timer(const Duration(milliseconds: 1250), () {
      if (mounted) setState(() => _playingIcon = null);
    });
  }

  ProductTab get selectedTab => _tab;

  void select(ProductTab tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      _playIcon(tab);
    });
    widget.onTabChanged?.call(tab);
  }

  /// A tap on a tab. The open tab again goes back to its start.
  void _tapped(ProductTab tab) {
    if (tab != _tab) return select(tab);
    productScrollTo(context, _scrolls[tab.index], 0);
    _tops[tab.index].fire();
  }

  @override
  void didUpdateWidget(covariant ProductShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab &&
        widget.initialTab != _tab) {
      _tab = widget.initialTab;
      _playIcon(_tab);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // Back from another tab returns to the desk; from the desk it leaves.
    canPop: _tab == ProductTab.desk,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) select(ProductTab.desk);
    },
    child: _shell(context),
  );

  Widget _shell(BuildContext context) {
    final pages = [widget.desk, widget.market, widget.floor, widget.profile];
    // The outer controller is the open tab's, so a tap on the iOS status
    // bar scrolls that tab only.
    return PrimaryScrollController(
      controller: _scrolls[_tab.index],
      child: Scaffold(
        body: IndexedStack(
          index: _tab.index,
          children: [
            for (var index = 0; index < pages.length; index++)
              TickerMode(
                enabled: index == _tab.index,
                child: ProductTabTop(
                  signal: _tops[index],
                  child: PrimaryScrollController(
                    controller: _scrolls[index],
                    child: pages[index],
                  ),
                ),
              ),
          ],
        ),
        bottomNavigationBar: ColoredBox(
          color: ProductColor.paper,
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: 73,
              child: Row(
                children: [
                  _destination(ProductTab.desk),
                  _destination(ProductTab.market),
                  _destination(ProductTab.floor),
                  _destination(ProductTab.profile),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _destination(ProductTab tab) {
    final selected = tab == _tab;
    final l10n = context.l10n;
    final label = switch (tab) {
      ProductTab.desk => l10n.tabDesk,
      ProductTab.market => l10n.tabMarket,
      ProductTab.floor => l10n.tabCareer,
      ProductTab.profile => l10n.tabProfile,
    };
    final asset = switch (tab) {
      ProductTab.desk => 'desk',
      ProductTab.market => 'market',
      ProductTab.floor => 'career',
      ProductTab.profile => 'profile',
    };
    final gif =
        (tab == ProductTab.desk || tab == ProductTab.profile) &&
        _playingIcon == tab &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    final marketMotion =
        (tab == ProductTab.market || tab == ProductTab.floor) &&
        _playingIcon == tab &&
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    final iconFile = tab == ProductTab.market ? 'market-shop' : asset;
    final icon = ColorFiltered(
      colorFilter: _tint(selected ? ProductColor.violet : ProductColor.ink),
      child: Image.asset(
        'assets/images/ui_review/icons8/nav-plumpy-$iconFile.${gif ? 'gif' : 'png'}',
        key: ValueKey('nav-$asset-${gif ? 'animated' : 'still'}'),
        width: 30,
        height: 30,
        gaplessPlayback: true,
        filterQuality: FilterQuality.high,
      ),
    );
    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        label: label,
        child: InkWell(
          key: ValueKey('product-tab-${tab.name}'),
          onTap: () => _tapped(tab),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedScale(
                scale: selected ? 1.1 : 1,
                duration: productDuration(context, selected ? 280 : 160),
                curve: Curves.easeOutCubic,
                child: marketMotion
                    ? TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: productDuration(context, 430),
                        curve: Curves.easeOutBack,
                        builder: (context, value, child) => Transform.translate(
                          offset: Offset(0, (1 - value) * 5),
                          child: Transform.rotate(
                            angle: (1 - value) * -.08,
                            child: child,
                          ),
                        ),
                        child: icon,
                      )
                    : icon,
              ),
              const SizedBox(height: 3),
              // Longer translations shrink to fit the tab instead of
              // wrapping or clipping.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: selected
                          ? ProductColor.violet
                          : ProductColor.muted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Redraws the two-tone black icons in [color], keeping their lighter shade
/// and transparency.
ColorFilter _tint(Color color) => ColorFilter.matrix([
  1 - color.r, 0, 0, 0, color.r * 255, //
  0, 1 - color.g, 0, 0, color.g * 255, //
  0, 0, 1 - color.b, 0, color.b * 255, //
  0, 0, 0, 1, 0,
]);
