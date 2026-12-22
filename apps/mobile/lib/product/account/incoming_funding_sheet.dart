import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../account/account_controller.dart';
import '../../account/account_amounts.dart';
import '../../account/incoming_funding_controller.dart';
import '../../account/incoming_funding_models.dart';
import '../../l10n/l10n.dart';
import '../design/product_components.dart';
import '../design/product_theme.dart';

/// The external wallet supplies funds; the signed-in Trimmy wallet stays fixed.
class IncomingFundingSheet extends StatefulWidget {
  const IncomingFundingSheet({
    super.key,
    required this.account,
    this.allowNew = true,
  });
  final AccountController account;
  final bool allowNew;
  @override
  State<IncomingFundingSheet> createState() => _IncomingFundingSheetState();
}

class _IncomingFundingSheetState extends State<IncomingFundingSheet>
    with WidgetsBindingObserver {
  IncomingFundingController? _funding;
  final _amount = TextEditingController(), _signature = TextEditingController();
  String _asset = 'USDC';

  AppLocalizations get _l10n => context.l10n;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.account.addListener(_accountChanged);
    try {
      _funding = widget.account.createIncomingFunding(allowNew: widget.allowNew)
        ..addListener(_changed);
      unawaited(_funding!.initialize());
    } on FundingFailure {
      /* Account changed while opening the sheet. */
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _accountChanged() {
    if (_funding?.current == false) _funding?.invalidate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _funding?.setForeground(state == AppLifecycleState.resumed);
  @override
  void dispose() {
    widget.account.removeListener(_accountChanged);
    WidgetsBinding.instance.removeObserver(this);
    _funding?.removeListener(_changed);
    _funding?.dispose();
    _amount.dispose();
    _signature.dispose();
    super.dispose();
  }

  Widget _address(String title, String address) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.bodySmall),
              Semantics(
                label: address,
                child: Text(
                  shortenAddress(address),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: _l10n.incomingCopyAddress(title),
          icon: const Icon(Icons.copy_rounded, size: 18),
          onPressed: () => Clipboard.setData(ClipboardData(text: address)),
        ),
      ],
    ),
  );
  Widget _status(IconData icon, String title, String detail) => Column(
    children: [
      const SizedBox(height: 16),
      Icon(icon, size: 42, color: ProductColor.violet),
      const SizedBox(height: 20),
      Text(
        title,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const SizedBox(height: 10),
      Text(
        detail,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      const SizedBox(height: 24),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final f = _funding, p = f?.phase, type = Theme.of(context).textTheme;
    final reviewing = p == IncomingFundingPhase.review;
    final editing =
        p == IncomingFundingPhase.details ||
        p == IncomingFundingPhase.preparing;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          16,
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
                  child: Text(_l10n.incomingTitle, style: type.titleLarge),
                ),
                IconButton(
                  tooltip: _l10n.incomingClose,
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (f == null || p == IncomingFundingPhase.invalidated)
              _status(
                Icons.lock_outline_rounded,
                _l10n.incomingAccountChanged,
                _l10n.incomingAccountChangedBody,
              )
            else if (p == IncomingFundingPhase.loading ||
                p == IncomingFundingPhase.connecting)
              _status(
                Icons.account_balance_wallet_outlined,
                p == IncomingFundingPhase.loading
                    ? _l10n.incomingCheckingWallet
                    : _l10n.incomingChooseWallet,
                p == IncomingFundingPhase.loading
                    ? ''
                    : _l10n.incomingReturnHere,
              )
            else if (p == IncomingFundingPhase.disconnected && !widget.allowNew)
              _status(
                Icons.info_outline_rounded,
                _l10n.incomingChecked,
                _l10n.incomingUnavailable,
              )
            else if (p == IncomingFundingPhase.disconnected) ...[
              _status(
                Icons.account_balance_wallet_outlined,
                _l10n.incomingBringMoney,
                _l10n.incomingBringMoneyBody,
              ),
              ProductButton(
                label: _l10n.incomingConnect,
                icon: Icons.account_balance_wallet_outlined,
                onPressed: f.busy ? null : () => unawaited(f.connect()),
              ),
            ] else if (editing || reviewing) ...[
              if (editing) ...[
                Row(
                  children: [
                    for (final asset in ['USDC', 'SOL'])
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            right: asset == 'USDC' ? 8 : 0,
                          ),
                          child: ChoiceChip(
                            label: Center(child: Text(asset)),
                            selected: _asset == asset,
                            showCheckmark: false,
                            side: BorderSide.none,
                            onSelected: f.busy
                                ? null
                                : (_) => setState(() => _asset = asset),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _amount,
                  enabled: !f.busy,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: type.headlineLarge,
                  decoration: InputDecoration(
                    labelText: _l10n.incomingAmount,
                    suffixText: _asset,
                    filled: true,
                    fillColor: ProductColor.paperRaised,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ] else ...[
                Text(
                  '${formatRawUnits(f.review!.amountRaw, f.review!.decimals)} ${f.review!.asset}',
                  textAlign: TextAlign.center,
                  style: type.headlineLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  _l10n.incomingIntoAccount,
                  textAlign: TextAlign.center,
                  style: type.bodyMedium,
                ),
                const SizedBox(height: 20),
              ],
              _address(_l10n.incomingFrom, f.source!),
              _address(_l10n.incomingYourWallet, f.recipient),
              if (reviewing) ...[
                const SizedBox(height: 12),
                _detail(
                  _l10n.incomingNetworkFee,
                  '${formatRawUnits(f.review!.feeRaw, 9)} SOL',
                ),
                if (f.review!.createsAccount)
                  _detail(
                    _l10n.incomingAccountDeposit,
                    '${formatRawUnits(f.review!.rentRaw, 9)} SOL',
                  ),
                const SizedBox(height: 8),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  _l10n.incomingKeepSol,
                  style: type.bodySmall,
                ),
              ),
              ProductButton(
                label: reviewing
                    ? _l10n.incomingContinue
                    : f.busy
                    ? _l10n.incomingPreparing
                    : _l10n.incomingReview,
                onPressed: reviewing
                    ? (f.canConfirm ? () => unawaited(f.confirm()) : null)
                    : (f.canEdit
                          ? () => unawaited(
                              f.prepare(_asset, _amount.text.trim()),
                            )
                          : null),
              ),
              if (reviewing)
                TextButton(onPressed: f.edit, child: Text(_l10n.incomingEditAmount)),
            ] else if (p == IncomingFundingPhase.approving)
              _status(
                Icons.open_in_new_rounded,
                _l10n.incomingApprove,
                _l10n.incomingApproveBody,
              )
            else if (p == IncomingFundingPhase.pending) ...[
              _status(
                Icons.hourglass_top_rounded,
                _l10n.incomingConfirming,
                _l10n.incomingConfirmingBody,
              ),
              const LinearProgressIndicator(minHeight: 3),
            ] else if (p == IncomingFundingPhase.uncertain) ...[
              _status(
                Icons.info_outline_rounded,
                _l10n.incomingCheckWallet,
                f.error == 'PENDING_OTHER_ACCOUNT'
                    ? _l10n.incomingOtherAccount
                    : _l10n.incomingMaybeSent,
              ),
              if (f.canAcknowledge) ...[
                TextField(
                  controller: _signature,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: _l10n.incomingTransactionId,
                  ),
                ),
                const SizedBox(height: 10),
                TextButton(
                  onPressed: () =>
                      unawaited(f.reconcileSignature(_signature.text.trim())),
                  child: Text(_l10n.incomingCheckTransaction),
                ),
                const SizedBox(height: 12),
                ProductButton(
                  label: _l10n.incomingIChecked,
                  secondary: true,
                  onPressed: () => unawaited(f.acknowledgeUnknown()),
                ),
              ],
            ] else if (p == IncomingFundingPhase.confirmed) ...[
              _status(
                Icons.check_circle_outline_rounded,
                _l10n.incomingAdded,
                _l10n.incomingAddedBody,
              ),
              ProductButton(
                label: _l10n.incomingDone,
                onPressed: () => Navigator.pop(context),
              ),
            ] else if (p == IncomingFundingPhase.failed) ...[
              _status(
                Icons.info_outline_rounded,
                _l10n.incomingFailed,
                _l10n.incomingFailedBody,
              ),
              ProductButton(label: _l10n.incomingStartNew, onPressed: f.edit),
            ],
            if (p == IncomingFundingPhase.uncertain &&
                f != null &&
                f.error != 'PENDING_OTHER_ACCOUNT')
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  f.error == 'INVALID_SIGNATURE' || f.error == 'INVALID_REVIEW'
                      ? _l10n.incomingWrongTransaction
                      : f.checkingCandidate
                      ? _l10n.incomingCheckingId
                      : f.error == 'TRANSFER_UNAVAILABLE' ||
                            f.error == 'UNAVAILABLE'
                      ? _l10n.incomingInterrupted
                      : '',
                  textAlign: TextAlign.center,
                  style: type.bodySmall,
                ),
              ),
            if (f?.signature != null)
              TextButton(
                onPressed: () => unawaited(
                  launchUrl(
                    Uri.https('solscan.io', '/tx/${f!.signature}'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                child: Text(_l10n.incomingViewTransaction),
              ),
            if (f?.error != null &&
                {
                  IncomingFundingPhase.details,
                  IncomingFundingPhase.disconnected,
                  IncomingFundingPhase.review,
                }.contains(p))
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  _error(f!.error!),
                  textAlign: TextAlign.center,
                  style: type.bodyMedium,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        Flexible(child: Text(value, textAlign: TextAlign.end)),
      ],
    ),
  );
  String _error(String code) => switch (code) {
    'INVALID_AMOUNT' =>
      _l10n.incomingErrorAmount,
    'REVIEW_EXPIRED' => _l10n.incomingErrorExpired,
    'SOURCE_IS_DESTINATION' =>
      _l10n.incomingErrorSameWallet,
    'MOBILE_WALLET_NO_WALLET' =>
      _l10n.incomingErrorNoWallet,
    'MOBILE_WALLET_CANCELLED' =>
      _l10n.incomingErrorCancelled,
    'INSUFFICIENT_FUNDS' || 'INSUFFICIENT_BALANCE' =>
      _l10n.incomingErrorFunds,
    'ACCOUNT_CHANGED' =>
      _l10n.incomingErrorAccount,
    'INVALID_REVIEW' || 'REVIEW_MISMATCH' =>
      _l10n.incomingErrorReview,
    _ => _l10n.incomingErrorOther,
  };
}
