import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trimmy/account/account_controller.dart';
import 'package:trimmy/account/account_data.dart';
import 'package:trimmy/account/wallet_setup.dart';
import 'package:trimmy/product/account/fund_wallet_sheet.dart';
import 'package:trimmy/product/design/product_theme.dart';
import 'package:trimmy/ui_review/review_animated_splash.dart';
import '../../support/account_data_fixtures.dart' as fixtures;

class _Reader implements AccountPortfolioReader {
  bool fail = false;
  AccountDataFailure failure = AccountDataFailure.unavailable;
  String? walletStatus;
  @override
  String get accountId => fixtures.account;
  @override
  Future<AccountContextSnapshot> readContext() async {
    if (fail) throw AccountDataException(failure);
    return AccountContextSnapshot.fromEnvelope(
      fixtures.contextEnvelope(
        embeddedWallet: walletStatus == null ? null : {'status': walletStatus},
      ),
      expectedUserId: fixtures.account,
    );
  }

  @override
  Future<AccountHoldingsSnapshot> readHoldings({
    int? minimumObservedSlot,
  }) async => AccountHoldingsSnapshot.fromEnvelope(
    fixtures.holdingsEnvelope(),
    expectedUserId: fixtures.account,
  );
  @override
  void cancelPending() {}
  @override
  void close() {}
}

class _Account extends ChangeNotifier implements AccountController {
  _Account(this.portfolioRepository);
  @override
  final AccountPortfolioRepository portfolioRepository;
  int refreshes = 0;
  bool setupThrows = false, fundingEnabled = false, pendingFunding = false;
  @override
  bool usesOwnWallet = false;
  @override
  Future<bool> externalFundingAvailable() async => fundingEnabled;
  @override
  Future<bool> hasPendingIncomingFunding() async => pendingFunding;
  Completer<void>? hold;
  @override
  AccountPhase get phase => AccountPhase.active;
  @override
  AccountPortfolioState get portfolioState => portfolioRepository.state;
  @override
  bool get canSetUpWallet => true;
  @override
  Future<void> refreshPortfolio() async {
    refreshes++;
    if (hold != null) await hold!.future;
    await portfolioRepository.refresh();
    notifyListeners();
  }

  @override
  Future<WalletSetupOutcome> setUpWallet() async {
    if (setupThrows) throw StateError('SDK unavailable');
    return WalletSetupOutcome.ready;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Reader reader;
  late AccountPortfolioRepository repository;
  late _Account account;
  setUp(() {
    reader = _Reader();
    repository = AccountPortfolioRepository(
      reader: reader,
      clock: () => DateTime.parse('2026-09-14T17:28:28Z'),
    );
    account = _Account(repository);
  });
  Future<void> mount(
    WidgetTester tester, {
    double textScale = 1,
    bool card = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: productTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: FundWalletSheet(
            account: account,
            cardAvailable: (_) async => card,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> clean(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    repository.dispose();
    account.dispose();
    debugDefaultTargetPlatformOverride = null;
  }

  testWidgets(
    'Android hides new transfers when unavailable but keeps pending recovery',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await mount(tester);
      expect(find.text('Transfer from wallet'), findsNothing);
      expect(find.text('Check wallet transfer'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      account.pendingFunding = true;
      await mount(tester);
      expect(find.text('Check wallet transfer'), findsOneWidget);
      expect(find.byKey(const ValueKey('wallet-deposit-qr')), findsOneWidget);
      await clean(tester);
    },
  );
  testWidgets('the cash tab stays hidden until card checkout is live', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Cash'), findsNothing);
    expect(find.byKey(const ValueKey('wallet-deposit-qr')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await mount(tester, card: true);
    expect(find.text('Cash'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    // Card checkout proves a provider wallet, which this account does not have.
    account.usesOwnWallet = true;
    await mount(tester, card: true);
    expect(find.text('Cash'), findsNothing);
    expect(find.byKey(const ValueKey('wallet-deposit-qr')), findsOneWidget);
    await clean(tester);
  });
  for (final width in [320.0, 390.0]) {
    testWidgets('wallet actions share a row at width $width', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      account.fundingEnabled = true;
      for (final scale in [1.0, 1.6]) {
        await mount(tester, textScale: scale);
        final transfer = tester.getRect(
          find.byKey(const ValueKey('transfer-from-wallet')),
        );
        final copy = tester.getRect(
          find.byKey(const ValueKey('copy-deposit-address')),
        );
        final qr = tester.getRect(
          find.byKey(const ValueKey('wallet-deposit-qr')),
        );
        expect(transfer.right, lessThan(copy.left));
        expect(transfer.top, copy.top);
        expect(transfer.height, copy.height);
        expect(transfer.top, greaterThan(qr.bottom));
        expect(copy.right, lessThanOrEqualTo(width - 24));
        expect(tester.takeException(), isNull);
      }
      await clean(tester);
    });
  }
  testWidgets('iOS never exposes the Android wallet adapter entry', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    account.fundingEnabled = true;
    await mount(tester);
    expect(find.text('Transfer from wallet'), findsNothing);
    expect(find.byKey(const ValueKey('wallet-deposit-qr')), findsOneWidget);
    await clean(tester);
  });

  testWidgets(
    'failed wallet read offers retry and recovers to deposit address',
    (tester) async {
      reader.fail = true;
      await mount(tester);
      expect(
        find.byKey(const ValueKey('fund-wallet-unavailable')),
        findsOneWidget,
      );
      expect(find.byType(TrimmyLiquidMark), findsNothing);
      reader.fail = false;
      await tester.tap(find.byKey(const ValueKey('fund-wallet-retry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('wallet-deposit-qr')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('fund-wallet-unavailable')),
        findsNothing,
      );
      expect(account.refreshes, 2);
      await clean(tester);
    },
  );

  testWidgets(
    'ambiguous wallet has an actionable state instead of an endless loader',
    (tester) async {
      reader.walletStatus = 'ambiguous';
      await mount(tester);
      expect(find.text('We couldn’t confirm your wallet.'), findsOneWidget);
      expect(find.byKey(const ValueKey('fund-wallet-retry')), findsOneWidget);
      expect(find.byType(TrimmyLiquidMark), findsNothing);
      expect(find.byKey(const ValueKey('wallet-deposit-qr')), findsNothing);
      await clean(tester);
    },
  );

  testWidgets('wallet creation exception releases the button for retry', (
    tester,
  ) async {
    reader.walletStatus = 'missing';
    account.setupThrows = true;
    await mount(tester);
    await tester.tap(find.text('Create wallet'));
    await tester.pump();
    expect(
      find.text('Couldn’t create your wallet. Try again.'),
      findsOneWidget,
    );
    expect(find.text('Creating…'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Create wallet'),
          )
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
    await clean(tester);
  });

  testWidgets(
    'deposit polls pause in background and refresh immediately on resume',
    (tester) async {
      await mount(tester);
      final initial = account.refreshes;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 9));
      expect(account.refreshes, initial);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(account.refreshes, initial + 1);
      await clean(tester);
    },
  );

  testWidgets(
    'a wallet that cannot load keeps saying so while it polls, without flickering',
    (tester) async {
      // A failure that is not being offline: "Couldn’t load your wallet."
      reader
        ..fail = true
        ..failure = AccountDataFailure.invalidRequest;
      await mount(tester);
      final message = find.text('Couldn’t load your wallet.');
      expect(message, findsOneWidget);
      account.hold = Completer<void>();
      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        message,
        findsOneWidget,
        reason: 'the poll in flight does not clear the message',
      );
      account.hold!.complete();
      account.hold = null;
      await tester.pump(const Duration(milliseconds: 50));
      expect(message, findsOneWidget);
      await clean(tester);
    },
  );

  testWidgets('the full deposit address can be shown and selected', (
    tester,
  ) async {
    await mount(tester);
    expect(find.byKey(const ValueKey('deposit-address-full')), findsNothing);
    await tester.ensureVisible(
      find.byKey(const ValueKey('show-deposit-address')),
    );
    await tester.tap(find.byKey(const ValueKey('show-deposit-address')));
    await tester.pump();
    final full = tester.widget<SelectableText>(
      find.byKey(const ValueKey('deposit-address-full')),
    );
    expect(full.data, hasLength(greaterThanOrEqualTo(32)));
    expect(full.data!.contains('…'), isFalse);
    await clean(tester);
  });
}
