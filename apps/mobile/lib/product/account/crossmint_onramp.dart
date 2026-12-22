import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../../account/account_controller.dart';
import '../../account/config.dart';
import '../../account/onramp_wallet_signer.dart';
import '../../l10n/l10n.dart';
import '../design/product_theme.dart';
import '../design/product_motion_icon.dart';
import '../design/product_success_mark.dart';

class OnrampFailure implements Exception {
  const OnrampFailure(this.code);
  final String code;

  /// What to tell the person, in the app language. The server code stays the
  /// key; amounts are formatted for the reader's locale.
  String message(AppLocalizations l10n, AppFormats formats) => switch (code) {
    'ONRAMP_NOT_ENABLED' => l10n.onrampErrorNotEnabled,
    'ACCOUNT_REQUIRED' => l10n.onrampErrorSignIn,
    'ONRAMP_EXPIRED' => l10n.onrampErrorExpired,
    'ONRAMP_BUSY' => l10n.onrampErrorBusy,
    'ONRAMP_AMOUNT_INVALID' => l10n.onrampErrorAmount(
      formats.usd('5'),
      formats.usd('10,000'),
    ),
    'WALLET_REQUIRED' ||
    'ONRAMP_WALLET_CHANGED' => l10n.onrampErrorWalletChanged,
    _ => l10n.onrampErrorUnavailable,
  };
}

/// Problems the form finds itself, as opposed to server [OnrampFailure] codes.
enum _OnrampIssue { step, receiptEmail, refresh }

/// Uses the documented Crossmint checkout URL. Card details and identity
/// documents stay in the system browser, outside Trimmy's app and API.
Uri crossmintCheckoutUri(Map<String, dynamic> order) {
  final environment = order['environment'];
  final clientKey = order['clientKey'];
  if ((environment != 'staging' && environment != 'production') ||
      clientKey is! String ||
      !clientKey.startsWith('ck_${environment}_') ||
      order['clientSecret'] is! String ||
      order['orderId'] is! String) {
    throw const OnrampFailure('ONRAMP_UNAVAILABLE');
  }
  return Uri.https(
    environment == 'staging' ? 'staging.crossmint.com' : 'www.crossmint.com',
    '/sdk/2024-03-05/embedded-checkout',
    {
      'apiKey': clientKey,
      'orderId': order['orderId'],
      'clientSecret': order['clientSecret'],
      'payment': jsonEncode({
        'crypto': {'enabled': false},
        'fiat': {
          'enabled': true,
          'allowedMethods': {'card': true, 'applePay': true, 'googlePay': true},
        },
      }),
      'appearance': jsonEncode({
        'variables': {
          'colors': {'accent': '#8056D9', 'backgroundPrimary': '#FFFFFF'},
        },
        'rules': {
          'DestinationInput': {'display': 'hidden'},
          'ReceiptEmailInput': {'display': 'hidden'},
        },
      }),
    },
  );
}

class CrossmintOnrampClient {
  CrossmintOnrampClient(this.origin, this.account, {http.Client? transport})
    : _http = transport ?? http.Client(),
      _identity = account.accountId,
      _epoch = account.navigationEpoch {
    if (origin.scheme != 'https' || origin.userInfo.isNotEmpty) {
      throw ArgumentError('HTTPS required');
    }
  }
  final Uri origin;
  final AccountController account;
  final String? _identity;
  final int _epoch;
  final http.Client _http;
  bool _closed = false;
  bool get current =>
      !_closed &&
      account.accountId == _identity &&
      _identity != null &&
      account.navigationEpoch == _epoch &&
      account.phase == AccountPhase.active;
  void close() {
    _closed = true;
    _http.close();
  }

  Future<Map<String, dynamic>> request(
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    if (!current) throw const OnrampFailure('ACCOUNT_REQUIRED');
    final token = await account.freshIdentityToken();
    if (!current) throw const OnrampFailure('ACCOUNT_REQUIRED');
    final request =
        http.Request(
            body == null ? 'GET' : 'POST',
            origin.resolve('/v1/funding/$path'),
          )
          ..followRedirects = false
          ..headers.addAll({
            'authorization': 'Bearer ${token.token}',
            'accept': 'application/json',
          });
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await _http
        .send(request)
        .timeout(const Duration(seconds: 30));
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      bytes.addAll(chunk);
      if (bytes.length > 32768) throw const OnrampFailure('ONRAMP_UNAVAILABLE');
    }
    if (!current) throw const OnrampFailure('ACCOUNT_REQUIRED');
    final value = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw OnrampFailure(value['code'] as String? ?? 'ONRAMP_UNAVAILABLE');
    }
    return value;
  }
}

/// True only when the server's card checkout takes real payments. A test
/// checkout, an older server or a failed read keeps the card tab hidden.
Future<bool> crossmintCardAvailable(AccountController account) async {
  final origin = PracticeAccountConfig.fromEnvironment().apiUri;
  if (origin == null || origin.scheme != 'https') return false;
  final client = CrossmintOnrampClient(origin, account);
  try {
    return isLiveCardCheckout(await client.request('capabilities'));
  } catch (_) {
    return false;
  } finally {
    client.close();
  }
}

bool isLiveCardCheckout(Map<String, dynamic> capability) =>
    capability['enabled'] == true && capability['environment'] == 'production';

class CrossmintOnrampForm extends StatefulWidget {
  const CrossmintOnrampForm({
    super.key,
    required this.account,
    required this.origin,
    required this.onTransfer,
  });
  final AccountController account;
  final Uri origin;
  final VoidCallback onTransfer;
  @override
  State<CrossmintOnrampForm> createState() => _CrossmintOnrampFormState();
}

class _CrossmintOnrampFormState extends State<CrossmintOnrampForm>
    with WidgetsBindingObserver {
  late final _client = CrossmintOnrampClient(widget.origin, widget.account);
  final _storage = const FlutterSecureStorage();
  late final _storageKey =
      'trimmy.onramp.pending.v1.${widget.account.accountId}';
  final _amount = TextEditingController(text: '50');
  final _email = TextEditingController();
  final _amountFocus = FocusNode();
  Map<String, dynamic>? _capability, _order, _challenge;
  String? _walletToken, _creationId;

  /// An [OnrampFailure] or an [_OnrampIssue]. The text is built when shown,
  /// so it follows the app language.
  Object? _error;
  bool _busy = true,
      _checking = false,
      _finished = false,
      _deliveryFailed = false;
  bool _active = true;
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _client.close();
    _amount.dispose();
    _email.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_active && _order != null) unawaited(_check());
  }

  void _showError(Object error) {
    if (mounted) {
      setState(
        () => _error = error is OnrampFailure ? error : _OnrampIssue.step,
      );
    }
  }

  String? _errorText(AppLocalizations l10n, AppFormats formats) =>
      switch (_error) {
        final OnrampFailure failure => failure.message(l10n, formats),
        _OnrampIssue.step => l10n.onrampErrorStep,
        _OnrampIssue.receiptEmail => l10n.onrampErrorEmail,
        _OnrampIssue.refresh => l10n.onrampErrorRefresh,
        _ => null,
      };

  Future<void> _load() async {
    try {
      _capability = await _client.request('capabilities');
      final saved = await _storage.read(key: _storageKey);
      if (saved != null && _client.current) {
        _order = jsonDecode(saved) as Map<String, dynamic>;
        crossmintCheckoutUri(_order!);
        _watch();
        unawaited(_check());
      }
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _continue() async {
    if (_busy || !_client.current) return;
    // Accept the reader's decimal mark; the exact check and the server both
    // read the plain form ("12.5").
    final amount = context.formats.normalizeDecimalInput(_amount.text.trim()),
        email = _email.text.trim();
    if (!RegExp(r'^(?:0|[1-9][0-9]{0,4})(?:\.[0-9]{1,2})?$').hasMatch(amount) ||
        double.parse(amount) < 5 ||
        double.parse(amount) > 10000) {
      _showError(const OnrampFailure('ONRAMP_AMOUNT_INVALID'));
      return;
    }
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      setState(() => _error = _OnrampIssue.receiptEmail);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_walletToken == null && _challenge == null) {
        final link = await _client.request('wallet', {'email': email});
        if (link['verified'] == true) {
          _walletToken = link['walletToken'] as String;
        } else {
          _challenge = link;
          return;
        }
      } else if (_challenge != null) {
        final challenge = OnrampWalletChallenge.parse(
          wallet: _challenge!['wallet'],
          message: _challenge!['message'],
        );
        final signature = await widget.account.signOnrampOwnership(challenge);
        final link = await _client.request('verify', {
          'challengeToken': _challenge!['challengeToken'],
          'proof': signature,
        });
        _walletToken = link['walletToken'] as String;
        _challenge = null;
      }
      if (!_client.current) return;
      final order = await _client.request('orders', {
        'walletToken': _walletToken,
        'amount': amount,
        'requestId': _creationId ??= _requestId(),
      });
      if (order['wallet'] !=
          widget
              .account
              .portfolioState
              ?.context
              ?.embeddedSolanaWallet
              .address) {
        throw const OnrampFailure('ONRAMP_WALLET_CHANGED');
      }
      crossmintCheckoutUri(order);
      // Persist before opening payment. Relaunching can resume the same order;
      // credentials stay in platform secure storage, scoped to the saved account.
      await _storage.write(key: _storageKey, value: jsonEncode(order));
      if (!mounted || !_client.current) return;
      setState(() => _order = order);
      _watch();
      await _openCheckout();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openCheckout() async {
    if (!_client.current || _order == null) return;
    try {
      final opened = await launchUrl(
        crossmintCheckoutUri(_order!),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) throw const OnrampFailure('ONRAMP_UNAVAILABLE');
    } catch (error) {
      _showError(error);
    }
  }

  void _watch() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_active) unawaited(_check());
    });
  }

  Future<void> _check() async {
    if (_checking ||
        _order == null ||
        !_client.current ||
        _finished ||
        _deliveryFailed) {
      return;
    }
    _checking = true;
    try {
      final result = await _client.request('status', {
        'orderToken': _order!['orderToken'],
      });
      if (!mounted) return;
      if (result['status'] == 'completed') {
        _timer?.cancel();
        await _storage.delete(key: _storageKey);
        if (!mounted || !_client.current) return;
        setState(() {
          _finished = true;
          _error = null;
        });
        if (result['environment'] == 'production') {
          await widget.account.refreshPortfolio();
        }
      } else if (result['status'] == 'failed') {
        _timer?.cancel();
        setState(() => _deliveryFailed = true);
      }
    } catch (error) {
      if (error is OnrampFailure && error.code == 'ONRAMP_EXPIRED') {
        _timer?.cancel();
        _showError(error);
      } else if (mounted) {
        setState(() => _error = _OnrampIssue.refresh);
      }
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final formats = context.formats;
    final error = _errorText(l10n, formats);
    if (_order != null) {
      final test = _order!['environment'] == 'staging';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 22),
          Center(
            child: _finished
                ? const ProductSuccessMark(size: 64)
                : const ProductMotionIcon(file: 'asset-bell.png', size: 64),
          ),
          const SizedBox(height: 20),
          Text(
            _finished
                ? (test ? l10n.onrampTestDoneTitle : l10n.onrampDoneTitle)
                : _deliveryFailed
                ? l10n.onrampFailedTitle
                : l10n.onrampPendingTitle,
            style: type.headlineMedium,
          ),
          const SizedBox(height: 10),
          Text(
            _finished
                ? (test ? l10n.onrampTestDoneBody : l10n.onrampDoneBody)
                : _deliveryFailed
                ? l10n.onrampFailedBody
                : l10n.onrampPendingBody,
            style: type.bodyLarge,
          ),
          const SizedBox(height: 20),
          if (!_finished && !_deliveryFailed)
            FilledButton(
              onPressed: _openCheckout,
              child: Text(l10n.onrampOpenPayment),
            ),

          if (error != null) Text(error, style: type.bodyMedium),
          const SizedBox(height: 12),
          SelectableText(
            l10n.onrampOrderId('${_order!['orderId']}'),
            style: type.bodySmall,
          ),
        ],
      );
    }
    if (_capability?['enabled'] != true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 18),
          Text(
            _busy
                ? l10n.onrampCheckingOptions
                : error ?? l10n.onrampCardUnavailable,
            style: type.bodyLarge,
          ),
          const SizedBox(height: 14),
          TextButton(
            onPressed: widget.onTransfer,
            child: Text(l10n.onrampTransferFromWallet),
          ),
          if (!_busy)
            TextButton(
              onPressed: () {
                setState(() {
                  _busy = true;
                  _error = null;
                });
                unawaited(_load());
              },
              child: Text(l10n.commonTryAgain),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        if (_capability?['environment'] == 'staging')
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              l10n.onrampTestCheckout,
              style: type.labelLarge?.copyWith(color: ProductColor.ink),
            ),
          ),
        Text(l10n.onrampMethods, style: type.titleMedium),
        const SizedBox(height: 4),
        Text(l10n.onrampMethodsNote, style: type.bodySmall),
        const SizedBox(height: 22),
        Text(l10n.onrampAmountLabel, style: type.titleMedium),
        const SizedBox(height: 18),
        // A tap anywhere in the box, padding included, puts the cursor in
        // the amount.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: _amountFocus.requestFocus,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
            decoration: ShapeDecoration(
              color: const Color(0xFFF5F1FC),
              shape: productSquircle(24),
            ),
            child: TextField(
              key: const ValueKey('onramp-amount'),
              controller: _amount,
              focusNode: _amountFocus,
              onChanged: (_) {
                _creationId = null;
                if (_error != null) setState(() => _error = null);
              },
              enabled: !_busy,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(
                  formats.decimalInputCharacters,
                ),
              ],
              style: type.headlineLarge,
              // English keeps "$ 50 USD". Other languages show their own
              // dollar symbol (US$ or $US) on its usual side, which already
              // says US dollars.
              decoration: InputDecoration(
                filled: false,
                prefixText: formats.dollarFirst
                    ? '${formats.dollarSymbol} '
                    : null,
                suffixText: formats.isEnglish
                    ? 'USD'
                    : formats.dollarFirst
                    ? null
                    : ' ${formats.dollarSymbol}',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            for (final amount in ['25', '50', '100'])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _amount.text = amount;
                            _creationId = null;
                            _error = null;
                          }),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(formats.usd(amount)),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        TextField(
          key: const ValueKey('onramp-email'),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          controller: _email,
          enabled: !_busy && _walletToken == null && _challenge == null,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          decoration: InputDecoration(
            labelText: l10n.onrampReceiptEmail,
            filled: true,
            fillColor: ProductColor.paperRaised,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(18),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(18),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(18),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          _challenge == null ? l10n.onrampUsdcNote : l10n.onrampConfirmWallet,
          style: type.bodyMedium,
        ),
        if (_challenge != null)
          ExpansionTile(
            title: Text(l10n.onrampVerificationMessage),
            shape: const Border(),
            collapsedShape: const Border(),
            children: [
              SelectableText(
                _challenge!['message'] as String,
                style: type.bodySmall,
              ),
            ],
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text(error, style: type.bodyMedium),
          ),
        const SizedBox(height: 22),
        FilledButton(
          onPressed: _busy ? null : _continue,
          child: Text(
            _busy
                ? l10n.onrampOneMoment
                : _challenge == null
                ? l10n.commonContinue
                : l10n.onrampVerifyContinue,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.onrampPoweredByCrossmint,
          style: type.bodySmall,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

String _requestId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
