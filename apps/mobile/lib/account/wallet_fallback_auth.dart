import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'auth.dart';
import 'mobile_wallet_service.dart';
import 'onramp_wallet_signer.dart';
import 'wallet_possession_client.dart';
import 'wallet_possession_signer.dart';
import 'wallet_setup.dart';
import 'wallet_trade_signer.dart';

/// A signed-in wallet account on this phone. The credential says which wallet
/// signed in; it cannot sign, and every order still needs that wallet.
class WalletSession {
  const WalletSession({
    required this.credential,
    required this.address,
    required this.expiresAt,
  });

  final String credential, address;
  final DateTime expiresAt;
  String get subject => 'solana:$address';

  Map<String, Object> toJson() => {
    'credential': credential,
    'address': address,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
  };

  /// Null for anything that is not a whole, valid session.
  static WalletSession? fromJson(Object? value) {
    if (value is! Map) return null;
    final credential = value['credential'], address = value['address'];
    final expiresAt = value['expiresAt'] is String
        ? DateTime.tryParse(value['expiresAt'] as String)
        : null;
    if (credential is! String ||
        address is! String ||
        expiresAt == null ||
        !expiresAt.isUtc ||
        RegExp(r'^tw1_[A-Za-z0-9_-]{43}$').stringMatch(credential) !=
            credential ||
        RegExp(r'^[1-9A-HJ-NP-Za-km-z]{32,44}$').stringMatch(address) !=
            address) {
      return null;
    }
    return WalletSession(
      credential: credential,
      address: address,
      expiresAt: expiresAt,
    );
  }
}

abstract interface class WalletSessionStore {
  Future<WalletSession?> read();
  Future<void> write(WalletSession session);
  Future<void> clear();

  /// Whether a sign-out still has to reach the provider.
  Future<bool> providerSignOutOwed();
  Future<void> setProviderSignOutOwed(bool owed);
}

/// Kept in the phone's protected storage, like the guest desk's credential.
final class SecureWalletSessionStore implements WalletSessionStore {
  SecureWalletSessionStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(migrateWithBackup: true),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  static const _key = 'trimmy.wallet_session.v1';
  static const _owedKey = 'trimmy.provider_sign_out_owed.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<WalletSession?> read() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return null;
    try {
      return WalletSession.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(WalletSession session) =>
      _storage.write(key: _key, value: jsonEncode(session.toJson()));

  @override
  Future<void> clear() => _storage.delete(key: _key);

  @override
  Future<bool> providerSignOutOwed() async =>
      await _storage.read(key: _owedKey) != null;

  @override
  Future<void> setProviderSignOutOwed(bool owed) => owed
      ? _storage.write(key: _owedKey, value: '1')
      : _storage.delete(key: _owedKey);
}

class WalletSignInChallenge {
  const WalletSignInChallenge({
    required this.nonce,
    required this.issuedAt,
    required this.expirationTime,
    required this.proof,
  });
  final String nonce, issuedAt, expirationTime, proof;
}

/// The three wallet sign-in requests. Every failure is a plain exception: the
/// caller shows one message and nothing here is retried.
class WalletSignInClient {
  WalletSignInClient({
    required this._client,
    required this._baseUri,
    this._timeout = const Duration(seconds: 12),
  });

  final http.Client _client;
  final Uri _baseUri;
  final Duration _timeout;

  Future<WalletSignInChallenge> challenge() async {
    final value = await _post('challenge', const {});
    String text(String key, String shape) {
      final field = value[key];
      if (field is String && RegExp(shape).stringMatch(field) == field) {
        return field;
      }
      throw const FormatException('Invalid wallet sign-in challenge');
    }

    const time = r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$';
    return WalletSignInChallenge(
      nonce: text('nonce', r'^[0-9a-f]{32}$'),
      issuedAt: text('issuedAt', time),
      expirationTime: text('expirationTime', time),
      proof: text('proof', r'^[A-Za-z0-9_-]{43}$'),
    );
  }

  Future<WalletSession> open(
    WalletSignInChallenge challenge,
    WalletSignInProof signed,
  ) async {
    final session = WalletSession.fromJson(
      await _post('session', {
        'nonce': challenge.nonce,
        'issuedAt': challenge.issuedAt,
        'expirationTime': challenge.expirationTime,
        'proof': challenge.proof,
        'address': signed.address,
        'signature': signed.signature,
      }),
    );
    if (session == null || session.address != signed.address) {
      throw const FormatException('Invalid wallet session');
    }
    return session;
  }

  /// Ends the session on the server, so a copy of it is useless.
  Future<void> close(String credential) =>
      _post('sign-out', const {}, credential: credential);

  Future<Map<String, Object?>> _post(
    String action,
    Map<String, String> body, {
    String? credential,
  }) => () async {
    final request =
        http.Request('POST', _baseUri.replace(path: '/v1/auth/wallet/$action'))
          ..followRedirects = false
          ..headers['accept'] = 'application/json'
          ..headers['content-type'] = 'application/json'
          ..body = jsonEncode(body);
    if (credential != null) {
      request.headers['authorization'] = 'Bearer $credential';
    }
    final response = await _client.send(request);
    final content = <int>[];
    await for (final chunk in response.stream) {
      if (content.length + chunk.length > 4096) {
        throw const FormatException('Wallet sign-in answer is too large');
      }
      content.addAll(chunk);
    }
    if (response.statusCode != 200) {
      throw http.ClientException('Wallet sign-in was refused');
    }
    final value = jsonDecode(utf8.decode(content));
    if (value is! Map<String, dynamic> || value['schemaVersion'] != 1) {
      throw const FormatException('Invalid wallet sign-in answer');
    }
    return value;
  }().timeout(_timeout);
}

/// The app's sign-in: the provider, plus the user's own wallet beside it.
///
/// The provider can be down, or refuse new users, without closing Trimmy. A
/// wallet account never asks the provider for anything: not to sign in, not to
/// open the app again, not to sign an order. One account is current at a time.
class WalletFallbackAuth
    implements
        PracticeAuth,
        WalletSignInAuth,
        WalletPossessionSigner,
        WalletSetup,
        DeviceWallets,
        OnrampWalletSigner,
        WalletTradeSigner {
  WalletFallbackAuth({
    required this._provider,
    required this._wallet,
    required this._client,
    required this._store,
    DateTime Function()? now,
    this._providerWait = const Duration(seconds: 8),
  }) : _now = now ?? DateTime.now,
       _state = _provider.state;

  final PracticeAuth _provider;
  final OwnWallet _wallet;
  final WalletSignInClient _client;
  final WalletSessionStore _store;
  final DateTime Function() _now;

  /// After this long without an answer the app says it is still waiting, and
  /// offers another way in. A late answer is still accepted.
  final Duration _providerWait;

  final _changes = StreamController<PracticeAuthState>.broadcast(sync: true);
  StreamSubscription<PracticeAuthState>? _subscription;
  Future<void>? _initialization;
  PracticeAuthState _state;
  WalletSession? _session;
  bool _providerSilent = false, _providerSigningIn = false;

  /// Signing out of a wallet account promises that nobody is signed in on this
  /// phone. The provider may be down at that moment and still hold an older
  /// account, so the promise is kept here, across restarts, until the provider
  /// opens with nobody signed in.
  bool _providerSignOutOwed = false;

  /// Once this run has asked for a sign-out, the provider saying nobody is
  /// signed in only repeats that request. The next start is the proof.
  bool _providerSignOutAsked = false;
  bool _signingIn = false, _signing = false, _closed = false;
  int _generation = 0;

  @override
  PracticeAuthState get state => _state;
  @override
  Stream<PracticeAuthState> get changes => _changes.stream;
  @override
  bool get walletSignInAvailable =>
      _wallet.available &&
      _provider.state.status != PracticeAuthStatus.disabled;
  @override
  bool get usesOwnWallet => _session != null;

  static bool _holdsAccount(PracticeAuthState provider) =>
      provider.status == PracticeAuthStatus.signedIn ||
      provider.status == PracticeAuthStatus.waiting;

  void _publish() {
    // One result per attempt: nothing the provider says midway is shown.
    if (_closed || _signingIn) return;
    final session = _session;
    var provider = _provider.state;
    if (session == null &&
        _providerSignOutOwed &&
        !_providerSigningIn &&
        _holdsAccount(provider)) {
      unawaited(_endProvider());
      provider = const PracticeAuthState.signedOut();
    }
    final next = session != null
        ? PracticeAuthState.signedIn(session.subject)
        : _providerSilent && provider.status == PracticeAuthStatus.initializing
        // Nobody is brought back after a sign-out, so there is no one to wait for.
        ? _providerSignOutOwed
              ? const PracticeAuthState.failed()
              : const PracticeAuthState.waiting()
        : provider;
    if (next == _state) return;
    _state = next;
    _changes.add(next);
  }

  @override
  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    if (_closed) return;
    WalletSession? stored;
    try {
      stored = await _store.read();
    } catch (_) {
      // Unreadable storage holds no usable session.
    }
    if (_wallet.available) _providerSignOutOwed |= await _signOutOwed();
    if (_closed) return;
    // After the read above, so an owed sign-out is known before the first event.
    _subscription = _provider.changes.listen((_) => _publish());
    if (_session != null) return;
    if (!_signingIn && stored != null) {
      if (_now().isBefore(stored.expiresAt)) {
        _session = stored;
        _publish();
        return;
      }
      unawaited(_store.clear().catchError((Object _) {}));
    }
    await _startProvider();
  }

  Future<void> _startProvider() async {
    try {
      await _provider.initialize().timeout(_providerWait);
    } on TimeoutException {
      _providerSilent = true;
    }
    _publish();
    if (_providerSignOutOwed &&
        !_providerSignOutAsked &&
        _provider.state.status == PracticeAuthStatus.signedOut) {
      await _oweProviderSignOut(false);
    }
  }

  /// Unknown counts as owed: signing in again is a smaller harm than opening
  /// an account somebody signed out of.
  Future<bool> _signOutOwed() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return await _store.providerSignOutOwed();
      } catch (_) {
        // Phone storage can fail once while the phone is still starting.
      }
    }
    return true;
  }

  /// Whether it was saved. If not, it still holds until the app closes.
  Future<bool> _oweProviderSignOut(bool owed) async {
    _providerSignOutOwed = owed;
    try {
      await _store.setProviderSignOutOwed(owed);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _endProvider() async {
    _providerSignOutAsked = true;
    try {
      await _provider.signOut();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Whether the provider can take a request. One that never answers would
  /// leave the person waiting on a button forever.
  Future<bool> _providerAnswers() async {
    try {
      await _provider.initialize().timeout(_providerWait);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  @override
  Future<PracticeSignInResult> signInWithWallet() async {
    if (_closed || _signingIn || !walletSignInAvailable) {
      return PracticeSignInResult.unavailable;
    }
    _signingIn = true;
    final generation = ++_generation;
    bool current() => !_closed && generation == _generation;
    try {
      // First, so a wallet is never opened for a server that is not there.
      final challenge = await _client.challenge();
      if (!current()) return PracticeSignInResult.sessionChanged;
      final signed = await _wallet.signIn(
        nonce: challenge.nonce,
        issuedAt: challenge.issuedAt,
        expirationTime: challenge.expirationTime,
      );
      if (!current()) return PracticeSignInResult.sessionChanged;
      final session = await _client.open(challenge, signed);
      if (!current()) {
        unawaited(_client.close(session.credential).catchError((Object _) {}));
        return PracticeSignInResult.sessionChanged;
      }
      try {
        await _store.write(session);
      } catch (_) {
        // Still signed in until the app closes; the wallet can sign in again.
      }
      if (!current()) {
        // Signed out meanwhile: what was just saved must not come back.
        unawaited(_forget(session).catchError((Object _) {}));
        return PracticeSignInResult.sessionChanged;
      }
      final previous = _session;
      _session = session;
      if (previous != null && previous.credential != session.credential) {
        // Replaced, so nothing on this phone could end it later.
        unawaited(_client.close(previous.credential).catchError((Object _) {}));
      }
      return PracticeSignInResult.signedIn;
    } on MobileWalletException catch (error) {
      return switch (error.code) {
        'MOBILE_WALLET_CANCELLED' => PracticeSignInResult.cancelled,
        'MOBILE_WALLET_NO_WALLET' => PracticeSignInResult.noWallet,
        _ => PracticeSignInResult.failed,
      };
    } catch (_) {
      return PracticeSignInResult.failed;
    } finally {
      _signingIn = false;
      _publish();
    }
  }

  /// A provider sign-in that works replaces a wallet account on this phone.
  Future<PracticeSignInResult> _withProvider(
    Future<PracticeSignInResult> Function() attempt,
  ) async {
    if (_signingIn || _providerSigningIn) {
      return PracticeSignInResult.unavailable;
    }
    _providerSigningIn = true;
    try {
      if (!await _providerAnswers()) return PracticeSignInResult.failed;
      // The provider answers "signed in" at once for an account it still holds,
      // so one that was signed out of has to be gone before a new attempt.
      if (_providerSignOutOwed &&
          _holdsAccount(_provider.state) &&
          !await _endProvider()) {
        return PracticeSignInResult.failed;
      }
      final result = await attempt();
      final session = _session;
      if (result == PracticeSignInResult.signedIn) {
        // Chosen by the person just now, so no earlier sign-out applies to it.
        if (_providerSignOutOwed) unawaited(_oweProviderSignOut(false));
        if (session != null) {
          _session = null;
          unawaited(_forget(session).catchError((Object _) {}));
        }
      }
      return result;
    } finally {
      _providerSigningIn = false;
      _publish();
    }
  }

  @override
  Future<PracticeSignInResult> signInWithOAuth(
    PracticeOAuthProvider provider,
  ) => _withProvider(() => _provider.signInWithOAuth(provider));

  @override
  Future<PracticeSignInResult> signInWithEmailCode({
    required String email,
    required String code,
  }) => _withProvider(
    () => _provider.signInWithEmailCode(email: email, code: code),
  );

  @override
  Future<PracticeEmailCodeResult> sendEmailCode(String email) async =>
      await _providerAnswers()
      ? _provider.sendEmailCode(email)
      : PracticeEmailCodeResult.failed;

  /// Ends it on this phone and on the server. Either one is enough to make it
  /// unusable, so only both failing is a failed sign-out.
  Future<void> _forget(WalletSession session) async {
    Future<bool> done(Future<void> work) =>
        work.then((_) => true, onError: (Object _) => false);
    final results = await Future.wait([
      done(_store.clear()),
      done(_client.close(session.credential)),
    ]);
    if (!results.contains(true)) {
      throw const PracticeAuthException('PRACTICE_SIGN_OUT_FAILED');
    }
  }

  @override
  Future<void> signOut() async {
    if (_closed) return;
    _generation++;
    final session = _session;
    if (session == null) {
      await _provider.signOut();
      return;
    }
    _session = null;
    final noted = _oweProviderSignOut(true);
    unawaited(_provider.initialize().catchError((Object _) {}));
    final ended = _endProvider();
    _publish();
    await _forget(session);
    // The provider may take forever, so it is waited for only when nothing
    // else would remember this.
    if (!await noted &&
        !await ended.timeout(_providerWait, onTimeout: () => false)) {
      throw const PracticeAuthException('PRACTICE_SIGN_OUT_FAILED');
    }
  }

  @override
  Future<String?> identityToken({required String expectedSubject}) async {
    final session = _session;
    if (session == null) {
      return _provider.identityToken(expectedSubject: expectedSubject);
    }
    if (session.subject != expectedSubject) return null;
    if (_now().isBefore(session.expiresAt)) return session.credential;
    _generation++;
    _session = null;
    unawaited(_store.clear().catchError((Object _) {}));
    // The provider was never needed until now. It says who, if anyone, is left.
    unawaited(_startProvider());
    return null;
  }

  @override
  Future<String> signReviewedTransaction({
    required String expectedSubject,
    required String wallet,
    required String transaction,
  }) async {
    final session = _session;
    if (session == null) {
      final provider = _provider;
      if (provider is! WalletTradeSigner) {
        throw const WalletTradeException('WALLET_UNAVAILABLE');
      }
      return (provider as WalletTradeSigner).signReviewedTransaction(
        expectedSubject: expectedSubject,
        wallet: wallet,
        transaction: transaction,
      );
    }
    if (session.subject != expectedSubject || session.address != wallet) {
      throw const WalletTradeException('ACCOUNT_CHANGED');
    }
    if (_signing) throw const WalletTradeException('WALLET_BUSY');
    _signing = true;
    try {
      final signed = await _wallet.signTransaction(
        address: wallet,
        transaction: transaction,
      );
      if (!identical(_session, session)) {
        throw const WalletTradeException('ACCOUNT_CHANGED');
      }
      return signed;
    } on MobileWalletException catch (error) {
      throw WalletTradeException(switch (error.code) {
        'MOBILE_WALLET_CANCELLED' => 'SIGNING_CANCELLED',
        _ => 'WALLET_UNAVAILABLE',
      });
    } finally {
      _signing = false;
    }
  }

  @override
  Future<List<String>> solanaWallets({
    required String expectedSubject,
    bool refresh = false,
  }) async {
    final session = _session, provider = _provider;
    if (session != null) {
      if (session.subject == expectedSubject) return [session.address];
      throw const WalletSetupException(WalletSetupFailure.accountChanged);
    }
    if (provider is! DeviceWallets) {
      throw const WalletSetupException(WalletSetupFailure.unavailable);
    }
    return (provider as DeviceWallets).solanaWallets(
      expectedSubject: expectedSubject,
      refresh: refresh,
    );
  }

  @override
  Future<String> ensureSolanaWallet({required String expectedSubject}) async {
    final provider = _provider;
    if (_session != null || provider is! WalletSetup) {
      throw const WalletSetupException(WalletSetupFailure.unavailable);
    }
    return (provider as WalletSetup).ensureSolanaWallet(
      expectedSubject: expectedSubject,
    );
  }

  @override
  Future<String> sign({
    required String expectedSubject,
    required WalletPossessionChallenge challenge,
  }) async {
    final provider = _provider;
    if (_session != null || provider is! WalletPossessionSigner) {
      throw const WalletPossessionException(
        WalletPossessionFailure.notConfigured,
      );
    }
    return (provider as WalletPossessionSigner).sign(
      expectedSubject: expectedSubject,
      challenge: challenge,
    );
  }

  @override
  Future<String> signOnrampOwnership({
    required String expectedSubject,
    required OnrampWalletChallenge challenge,
  }) async {
    final provider = _provider;
    if (_session != null || provider is! OnrampWalletSigner) {
      throw const WalletTradeException('WALLET_UNAVAILABLE');
    }
    return (provider as OnrampWalletSigner).signOnrampOwnership(
      expectedSubject: expectedSubject,
      challenge: challenge,
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _generation++;
    _state = const PracticeAuthState.signedOut();
    await _subscription?.cancel();
    await _changes.close();
    await _provider.close();
  }
}
