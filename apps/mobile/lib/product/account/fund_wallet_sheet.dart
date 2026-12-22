import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../account/account_controller.dart';
import '../../account/account_amounts.dart';
import '../../account/account_data_models.dart';
import '../../account/account_portfolio.dart';
import '../../account/wallet_setup.dart';
import '../../account/config.dart';
import '../../l10n/l10n.dart';
import '../design/product_theme.dart';
import '../../ui_review/review_animated_splash.dart';
import 'crossmint_onramp.dart';
import 'incoming_funding_sheet.dart';
import '../design/product_components.dart';

class FundWalletSheet extends StatefulWidget {
  const FundWalletSheet({
    super.key,
    required this.account,
    this.cardAvailable = crossmintCardAvailable,
  });
  final AccountController account;

  /// Whether card checkout takes real payments. Until it does, only the crypto
  /// deposit is shown.
  final Future<bool> Function(AccountController account) cardAvailable;
  @override
  State<FundWalletSheet> createState() => _FundWalletSheetState();
}

class _FundWalletSheetState extends State<FundWalletSheet>
    with WidgetsBindingObserver {
  bool _busy = false, _copied = false, _foreground = true, _refreshing = false;

  /// Creating the wallet failed; the message is built in the app language.
  bool _setupFailed = false;
  bool _card = false, _cardAvailable = false;
  bool _externalFunding = false,
      _pendingFunding = false,
      _openingFunding = false;

  /// The whole deposit address, to check every character before sending.
  bool _fullAddress = false;
  bool _checked = false, _refreshFailed = false;
  Timer? _poll, _copyTimer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
    unawaited(_checkFunding());
    unawaited(_checkCard());
    _poll = Timer.periodic(const Duration(seconds: 8), (_) => _refresh());
  }

  Future<void> _checkCard() async {
    if (widget.account.usesOwnWallet) return;
    final available = await widget.cardAvailable(widget.account);
    if (mounted && available) setState(() => _cardAvailable = true);
  }

  Future<void> _checkFunding() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final results = await Future.wait([
        widget.account.externalFundingAvailable(),
        widget.account.hasPendingIncomingFunding(),
      ]);
      if (mounted) {
        setState(() {
          _externalFunding = results[0];
          _pendingFunding = results[1];
        });
      }
    } catch (_) {
      /* Unsupported server keeps the QR flow available. */
    }
  }

  Future<void> _transferFromWallet() async {
    if (_openingFunding || (!_externalFunding && !_pendingFunding)) return;
    setState(() => _openingFunding = true);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: ProductColor.paper,
        builder: (_) => IncomingFundingSheet(
          account: widget.account,
          allowNew: _externalFunding,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _openingFunding = false);
        unawaited(_refresh());
        unawaited(_checkFunding());
      }
    }
  }

  Future<void> _refresh() async {
    if (!_foreground ||
        _openingFunding ||
        _refreshing ||
        widget.account.phase != AccountPhase.active) {
      return;
    }
    // The last outcome stays on screen while a poll runs; it changes only
    // when the poll finishes, so a failing wallet does not flicker every 8s.
    _refreshing = true;
    var failed = false;
    try {
      await widget.account.refreshPortfolio();
    } catch (_) {
      failed = true;
    } finally {
      _refreshFailed = failed;
      _refreshing = false;
      _checked = true;
      if (mounted) setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) unawaited(_refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _copyTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _setup() async {
    setState(() {
      _busy = true;
      _setupFailed = false;
    });
    try {
      final outcome = await widget.account.setUpWallet();
      if (!mounted) return;
      setState(
        () => _setupFailed =
            outcome != WalletSetupOutcome.ready &&
            outcome != WalletSetupOutcome.awaitingServer,
      );
      unawaited(_refresh());
    } catch (_) {
      if (mounted) {
        setState(() => _setupFailed = true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String address) async {
    await Clipboard.setData(ClipboardData(text: address));
    if (!mounted) return;
    setState(() => _copied = true);
    _copyTimer?.cancel();
    _copyTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.account,
    builder: (context, _) {
      final portfolio = widget.account.portfolioState;
      final wallet = portfolio?.context?.embeddedSolanaWallet;
      final address = wallet?.isCandidate == true ? wallet!.address : null;
      final l10n = context.l10n;
      final walletIssue = wallet?.status == EmbeddedSolanaWalletStatus.ambiguous
          ? l10n.fundWalletUnconfirmed
          : portfolio?.phase == AccountPortfolioPhase.offline
          ? l10n.fundWalletOffline
          : _refreshFailed ||
                (_checked && (portfolio?.issue != null || wallet == null))
          ? l10n.fundWalletLoadFailed
          : null;
      final type = Theme.of(context).textTheme;
      return SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            24,
            18,
            24,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.commonAddMoney,
                      style: type.headlineMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.commonClose,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              if (_cardAvailable) ...[
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: ShapeDecoration(
                    color: const Color(0xFFF3F2F6),
                    shape: productSquircle(20),
                  ),
                  child: Row(
                    children: [
                      for (final card in [false, true])
                        Expanded(
                          child: Semantics(
                            selected: _card == card,
                            child: GestureDetector(
                              onTap: () => setState(() {
                                _card = card;
                                _setupFailed = false;
                              }),
                              child: AnimatedContainer(
                                duration: productDuration(context, 200),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 13,
                                ),
                                decoration: ShapeDecoration(
                                  color: _card == card
                                      ? Colors.white
                                      : Colors.transparent,
                                  shape: productSquircle(16),
                                  shadows: _card == card
                                      ? [
                                          const BoxShadow(
                                            color: Color(0x12000000),
                                            offset: Offset(0, 2),
                                            blurRadius: 4,
                                          ),
                                        ]
                                      : [],
                                ),
                                child: Text(
                                  card ? l10n.fundTabCash : l10n.fundTabCrypto,
                                  textAlign: TextAlign.center,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: type.titleMedium,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (address == null) ...[
                const SizedBox(height: 24),
                if (wallet?.status == EmbeddedSolanaWalletStatus.missing) ...[
                  Image.asset(
                    'assets/images/career_world/safe.png',
                    height: 110,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.fundWalletMissingTitle,
                    textAlign: TextAlign.center,
                    style: type.titleLarge,
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _busy || !widget.account.canSetUpWallet
                        ? null
                        : _setup,
                    child: Text(
                      _busy ? l10n.fundCreatingWallet : l10n.fundCreateWallet,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ] else if (walletIssue != null) ...[
                  Text(
                    walletIssue,
                    key: const ValueKey('fund-wallet-unavailable'),
                    textAlign: TextAlign.center,
                    style: type.titleMedium,
                  ),
                  const SizedBox(height: 16),
                  TextButton(
                    key: const ValueKey('fund-wallet-retry'),
                    onPressed: _refreshing ? null : _refresh,
                    child: Text(
                      _refreshing ? l10n.commonChecking : l10n.commonTryAgain,
                    ),
                  ),
                ] else
                  const Center(child: TrimmyLiquidMark(size: 64)),
              ] else if (_card &&
                  PracticeAccountConfig.fromEnvironment().apiUri != null)
                CrossmintOnrampForm(
                  account: widget.account,
                  origin: PracticeAccountConfig.fromEnvironment().apiUri!,
                  onTransfer: () => setState(() => _card = false),
                )
              else ...[
                const SizedBox(height: 24),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: ShapeDecoration(
                      color: const Color(0xFFF2F7F4),
                      shape: productSquircle(28),
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 250),
                      child: QrImageView(
                        key: const ValueKey('wallet-deposit-qr'),
                        data: address,
                        version: QrVersions.auto,
                        padding: const EdgeInsets.all(18),
                        backgroundColor: Colors.white,
                        eyeStyle: const QrEyeStyle(
                          eyeShape: QrEyeShape.square,
                          color: Color(0xFF225B48),
                        ),
                        dataModuleStyle: const QrDataModuleStyle(
                          dataModuleShape: QrDataModuleShape.circle,
                          color: Color(0xFF225B48),
                        ),
                        semanticsLabel: l10n.fundDepositQrLabel(address),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'Solana',
                  textAlign: TextAlign.center,
                  style: type.titleLarge,
                ),
                const SizedBox(height: 5),
                if (_fullAddress)
                  SelectableText(
                    address,
                    key: const ValueKey('deposit-address-full'),
                    textAlign: TextAlign.center,
                    style: type.bodyMedium?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  )
                else ...[
                  Semantics(
                    label: address,
                    child: Text(
                      shortenAddress(address),
                      textAlign: TextAlign.center,
                      style: type.bodyMedium,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('show-deposit-address'),
                    onPressed: () => setState(() => _fullAddress = true),
                    child: Text(l10n.fundShowFullAddress),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  l10n.fundSendOnlyWarning,
                  textAlign: TextAlign.center,
                  style: type.bodySmall,
                ),
                const SizedBox(height: 22),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_externalFunding || _pendingFunding) ...[
                        Expanded(
                          child: ProductButton(
                            key: const ValueKey('transfer-from-wallet'),
                            label: _pendingFunding
                                ? l10n.incomingCheckTransfer
                                : l10n.incomingTitle,
                            icon: Icons.account_balance_wallet_outlined,
                            compact: true,
                            onPressed: _openingFunding
                                ? null
                                : _transferFromWallet,
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: ProductButton(
                          key: const ValueKey('copy-deposit-address'),
                          label: _copied
                              ? l10n.fundAddressCopied
                              : l10n.fundCopyAddress,
                          icon: _copied
                              ? Icons.done_rounded
                              : Icons.copy_rounded,
                          compact: true,
                          secondary: _externalFunding || _pendingFunding,
                          onPressed: () => _copy(address),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_setupFailed)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    l10n.fundCreateWalletFailed,
                    style: type.bodyMedium,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
