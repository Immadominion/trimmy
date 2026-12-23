import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trimmy/account/auth.dart';
import 'package:trimmy/account/mobile_wallet_service.dart';
import 'package:trimmy/account/wallet_fallback_auth.dart';
import 'package:trimmy/account/wallet_possession_client.dart';
import 'package:trimmy/account/wallet_possession_signer.dart';
import 'package:trimmy/account/wallet_setup.dart';
import 'package:trimmy/account/wallet_trade_signer.dart';

const mine = 'So11111111111111111111111111111111111111112';
const other = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';
const privy = 'did:privy:alice';
final credential = 'tw1_${'A' * 43}';
final start = DateTime.utc(2026, 12, 22, 10);
final challenge = {
  'schemaVersion': 1,
  'domain': 'trimmy.xyz',
  'nonce': '0' * 32,
  'issuedAt': '2026-12-22T10:00:00.000Z',
  'expirationTime': '2026-12-22T10:10:00.000Z',
  'proof': 'p' * 43,
};

class Provider
    implements
        PracticeAuth,
        WalletTradeSigner,
        DeviceWallets,
        WalletSetup,
        WalletPossessionSigner {
  @override
  PracticeAuthState state = const PracticeAuthState.initializing();
  final events = StreamController<PracticeAuthState>.broadcast(sync: true);
  Future<void> Function()? start;
  PracticeSignInResult result = PracticeSignInResult.failed;
  final calls = <String>[];

  void emit(PracticeAuthState value) {
    state = value;
    events.add(value);
  }

  @override
  Stream<PracticeAuthState> get changes => events.stream;
  @override
  Future<void> initialize() async {
    calls.add('initialize');
    await (start?.call() ??
        Future.sync(() => emit(const PracticeAuthState.signedOut())));
  }

  Future<PracticeSignInResult> _login() async {
    // Like the real one: an account it still holds needs no new sign-in.
    if (state.status == PracticeAuthStatus.signedIn) {
      return PracticeSignInResult.signedIn;
    }
    calls.add('signIn');
    if (result == PracticeSignInResult.signedIn) {
      emit(const PracticeAuthState.signedIn(privy));
    }
    return result;
  }

  @override
  Future<PracticeSignInResult> signInWithOAuth(PracticeOAuthProvider _) =>
      _login();
  @override
  Future<PracticeEmailCodeResult> sendEmailCode(String email) async =>
      PracticeEmailCodeResult.sent;
  @override
  Future<PracticeSignInResult> signInWithEmailCode({
    required String email,
    required String code,
  }) => _login();
  @override
  Future<String?> identityToken({required String expectedSubject}) async {
    calls.add('identityToken');
    return state.subject == expectedSubject ? 'privy-token' : null;
  }

  @override
  Future<void> signOut() async {
    calls.add('signOut');
    emit(const PracticeAuthState.signedOut());
    if (signOutFails) throw const PracticeAuthException('offline');
  }

  bool signOutFails = false;

  @override
  Future<String> signReviewedTransaction({
    required String expectedSubject,
    required String wallet,
    required String transaction,
  }) async {
    calls.add('trade');
    return 'signed-by-privy';
  }

  @override
  Future<List<String>> solanaWallets({
    required String expectedSubject,
    bool refresh = false,
  }) async {
    calls.add('wallets');
    return [other];
  }

  @override
  Future<String> ensureSolanaWallet({required String expectedSubject}) async {
    calls.add('setup');
    return other;
  }

  @override
  Future<String> sign({
    required String expectedSubject,
    required WalletPossessionChallenge challenge,
  }) async {
    calls.add('possession');
    return 'proof';
  }

  @override
  Future<void> close() => events.close();
}

class Wallet implements OwnWallet {
  @override
  bool available = true;
  final asked = <String>[];
  String address = mine;
  String? failure;
  Future<void>? hold;

  Future<void> _answer(String what) async {
    asked.add(what);
    if (hold != null) await hold;
    if (failure != null) throw MobileWalletException(failure!);
  }

  @override
  Future<WalletSignInProof> signIn({
    required String nonce,
    required String issuedAt,
    required String expirationTime,
  }) async {
    await _answer('signIn $nonce');
    return WalletSignInProof(address: address, signature: '1' * 88);
  }

  @override
  Future<String> signTransaction({
    required String address,
    required String transaction,
  }) async {
    await _answer('sign $address $transaction');
    return 'signed-by-wallet';
  }
}

class Store implements WalletSessionStore {
  Store([this.session]);
  WalletSession? session;
  bool broken = false, owed = false;

  /// Fails this many reads or writes of the owed sign-out.
  int owedFailures = 0;
  void _checkOwed() {
    _check();
    if (owedFailures > 0) {
      owedFailures--;
      throw StateError('storage');
    }
  }

  void _check() {
    if (broken) throw StateError('storage');
  }

  @override
  Future<WalletSession?> read() async {
    _check();
    return session;
  }

  @override
  Future<void> write(WalletSession value) async {
    _check();
    session = value;
  }

  @override
  Future<void> clear() async {
    _check();
    session = null;
  }

  @override
  Future<bool> providerSignOutOwed() async {
    _checkOwed();
    return owed;
  }

  @override
  Future<void> setProviderSignOutOwed(bool value) async {
    _checkOwed();
    owed = value;
  }
}

void main() {
  late Provider provider;
  late Wallet wallet;
  late Store store;
  late DateTime now;
  late List<http.Request> requests;
  late Map<String, http.Response Function()> answers;
  late WalletFallbackAuth auth;
  late List<PracticeAuthState> seen;

  http.Response json(Object value, [int status = 200]) =>
      http.Response(jsonEncode(value), status);
  Map<String, Object> opened([String address = mine]) => {
    'schemaVersion': 1,
    'credential': credential,
    'address': address,
    'expiresAt': start.add(const Duration(days: 30)).toIso8601String(),
  };
  WalletSession saved({Duration left = const Duration(days: 30)}) =>
      WalletSession(
        credential: credential,
        address: mine,
        expiresAt: start.add(left),
      );

  WalletFallbackAuth build([Duration wait = const Duration(seconds: 8)]) {
    auth = WalletFallbackAuth(
      provider: provider,
      wallet: wallet,
      client: WalletSignInClient(
        client: MockClient((request) async {
          requests.add(request);
          return answers[request.url.path.split('/').last]!();
        }),
        baseUri: Uri.parse('https://api.example.test'),
      ),
      store: store,
      now: () => now,
      providerWait: wait,
    );
    seen = [];
    auth.changes.listen(seen.add);
    return auth;
  }

  Iterable<String> paths() => requests.map((r) => r.url.path.split('/').last);

  setUp(() {
    provider = Provider();
    wallet = Wallet();
    store = Store();
    now = start;
    requests = [];
    answers = {
      'challenge': () => json(challenge),
      'session': () => json(opened()),
      'sign-out': () => json({'schemaVersion': 1}),
    };
  });
  tearDown(() => auth.close());

  group('the provider works', () {
    test('it is passed through unchanged', () async {
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedOut());
      provider.result = PracticeSignInResult.signedIn;
      expect(
        await auth.signInWithOAuth(PracticeOAuthProvider.google),
        PracticeSignInResult.signedIn,
      );
      expect(auth.state, const PracticeAuthState.signedIn(privy));
      expect(auth.usesOwnWallet, isFalse);
      expect(await auth.identityToken(expectedSubject: privy), 'privy-token');
      expect(
        await auth.signReviewedTransaction(
          expectedSubject: privy,
          wallet: other,
          transaction: 'tx',
        ),
        'signed-by-privy',
      );
      expect(await auth.solanaWallets(expectedSubject: privy), [other]);
      expect(wallet.asked, isEmpty);
      expect(requests, isEmpty);
      await auth.signOut();
      expect(auth.state, const PracticeAuthState.signedOut());
    });

    test('a build without a provider offers no wallet either', () {
      provider.state = const PracticeAuthState.disabled();
      build();
      expect(auth.walletSignInAvailable, isFalse);
    });
  });

  group('the provider is down', () {
    test('one that is slow is waited for, not failed or signed out', () async {
      provider.start = () => Completer<void>().future;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      expect(seen, [const PracticeAuthState.waiting()]);
      expect(auth.walletSignInAvailable, isTrue);
    });

    test('nobody is waited for after a sign-out it missed', () async {
      provider.start = () => Completer<void>().future;
      store.owed = true;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      expect(seen, [const PracticeAuthState.failed()]);

      // It holds the account but could not check it: the same promise.
      provider = Provider();
      provider.start = () async =>
          provider.emit(const PracticeAuthState.waiting());
      build();
      await auth.initialize();
      await pumpEventQueue();
      expect(auth.state, const PracticeAuthState.signedOut());
      expect(provider.calls, contains('signOut'));
      expect(store.owed, isTrue, reason: 'only the next start proves it');
    });

    test('a late answer still brings the user back', () async {
      final late = Completer<void>();
      provider.start = () => late.future;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      provider.emit(const PracticeAuthState.signedIn(privy));
      late.complete();
      expect(auth.state, const PracticeAuthState.signedIn(privy));
    });

    test('the wallet signs in while it is still silent', () async {
      provider.start = () => Completer<void>().future;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      expect(await auth.signInWithWallet(), PracticeSignInResult.signedIn);
      expect(auth.state, const PracticeAuthState.signedIn('solana:$mine'));
      expect(provider.calls, ['initialize']);
    });

    test('its own buttons stop waiting and say so', () async {
      provider.start = () => Completer<void>().future;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      expect(
        await auth.signInWithOAuth(PracticeOAuthProvider.google),
        PracticeSignInResult.failed,
      );
      expect(
        await auth.sendEmailCode('a@example.test'),
        PracticeEmailCodeResult.failed,
      );
      expect(provider.calls, isNot(contains('signIn')));
      expect(await auth.signInWithWallet(), PracticeSignInResult.signedIn);
    });

    test('nothing it says later replaces the wallet account', () async {
      build();
      await auth.initialize();
      await auth.signInWithWallet();
      seen.clear();
      provider.emit(const PracticeAuthState.failed());
      provider.emit(const PracticeAuthState.signedOut());
      provider.emit(const PracticeAuthState.signedIn(privy));
      expect(seen, isEmpty);
      expect(auth.state.subject, 'solana:$mine');
    });
  });

  group('signing in with a wallet', () {
    test('sends the server exactly what the wallet signed', () async {
      build();
      await auth.initialize();
      expect(await auth.signInWithWallet(), PracticeSignInResult.signedIn);
      expect(paths(), ['challenge', 'session']);
      expect(wallet.asked, ['signIn ${'0' * 32}']);
      expect(jsonDecode(requests.last.body), {
        'nonce': '0' * 32,
        'issuedAt': '2026-12-22T10:00:00.000Z',
        'expirationTime': '2026-12-22T10:10:00.000Z',
        'proof': 'p' * 43,
        'address': mine,
        'signature': '1' * 88,
      });
      expect(requests.every((r) => !r.followRedirects), isTrue);
      expect(store.session?.credential, credential);
      expect(auth.usesOwnWallet, isTrue);
      expect(
        await auth.identityToken(expectedSubject: 'solana:$mine'),
        credential,
      );
      expect(await auth.identityToken(expectedSubject: privy), isNull);
      expect(provider.calls, ['initialize']);
    });

    test('a server that is down never opens the wallet', () async {
      build();
      await auth.initialize();
      for (final answer in <http.Response Function()>[
        () => json({'error': 'x'}, 503),
        () => http.Response('<html>', 200),
        () => json({...challenge, 'nonce': 'a\nURI: https://other.example'}),
        () => json({...challenge, 'issuedAt': 'now'}),
        () => json({...challenge, 'proof': ''}),
        () => http.Response('x' * 5000, 200),
        () => throw http.ClientException('offline'),
      ]) {
        answers['challenge'] = answer;
        expect(await auth.signInWithWallet(), PracticeSignInResult.failed);
      }
      expect(wallet.asked, isEmpty);
      expect(auth.state, const PracticeAuthState.signedOut());
    });

    test('each wallet answer has its own result', () async {
      build();
      await auth.initialize();
      for (final (code, result) in [
        ('MOBILE_WALLET_CANCELLED', PracticeSignInResult.cancelled),
        ('MOBILE_WALLET_NO_WALLET', PracticeSignInResult.noWallet),
        ('MOBILE_WALLET_TIMEOUT', PracticeSignInResult.failed),
        ('MOBILE_WALLET_ACCOUNT_CHANGED', PracticeSignInResult.failed),
      ]) {
        wallet.failure = code;
        expect(await auth.signInWithWallet(), result, reason: code);
      }
      expect(paths(), everyElement('challenge'));
      expect(store.session, isNull);
      expect(auth.usesOwnWallet, isFalse);
    });

    test('a refused or mismatched session signs nobody in', () async {
      build();
      await auth.initialize();
      for (final answer in <http.Response Function()>[
        () => json({'error': 'x'}, 401),
        () => json(opened(other)),
        () => json({...opened(), 'credential': 'tw1_short'}),
        () => json({...opened(), 'expiresAt': 'later'}),
      ]) {
        answers['session'] = answer;
        expect(await auth.signInWithWallet(), PracticeSignInResult.failed);
      }
      expect(store.session, isNull);
      expect(auth.state, const PracticeAuthState.signedOut());
    });

    test('a second tap does not open the wallet twice', () async {
      build();
      await auth.initialize();
      final hold = Completer<void>();
      wallet.hold = hold.future;
      final first = auth.signInWithWallet();
      expect(await auth.signInWithWallet(), PracticeSignInResult.unavailable);
      expect(
        await auth.signInWithOAuth(PracticeOAuthProvider.x),
        PracticeSignInResult.unavailable,
      );
      hold.complete();
      expect(await first, PracticeSignInResult.signedIn);
      expect(wallet.asked, hasLength(1));
    });

    test('signing out meanwhile wins, and the new session is ended', () async {
      build();
      await auth.initialize();
      final hold = Completer<void>();
      answers['session'] = () {
        unawaited(auth.signOut());
        return json(opened());
      };
      wallet.hold = hold.future;
      final attempt = auth.signInWithWallet();
      hold.complete();
      expect(await attempt, PracticeSignInResult.sessionChanged);
      await pumpEventQueue();
      expect(auth.usesOwnWallet, isFalse);
      expect(store.session, isNull);
      expect(paths().last, 'sign-out');
    });

    test('storage that refuses keeps the user signed in for now', () async {
      store.broken = true;
      build();
      await auth.initialize();
      expect(await auth.signInWithWallet(), PracticeSignInResult.signedIn);
      expect(auth.usesOwnWallet, isTrue);
    });
  });

  group('a saved wallet session', () {
    test('opens without asking the provider at all', () async {
      store.session = saved();
      provider.start = () => throw StateError('must not start');
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedIn('solana:$mine'));
      expect(provider.calls, isEmpty);
      expect(requests, isEmpty);
    });

    test('that has expired is dropped and the provider decides', () async {
      store.session = saved(left: Duration.zero);
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedOut());
      expect(store.session, isNull);
    });

    test('that expires while open signs out and starts the provider', () async {
      store.session = saved();
      build();
      await auth.initialize();
      now = start.add(const Duration(days: 30));
      expect(await auth.identityToken(expectedSubject: 'solana:$mine'), isNull);
      await pumpEventQueue();
      expect(auth.usesOwnWallet, isFalse);
      expect(provider.calls, ['initialize']);
      expect(auth.state, const PracticeAuthState.signedOut());
    });

    test('survives storage only as a whole, valid record', () {
      final whole = saved().toJson();
      expect(WalletSession.fromJson(whole)?.address, mine);
      for (final broken in <Object?>[
        null,
        'text',
        {...whole, 'credential': 'tg1_${'A' * 43}'},
        {...whole, 'credential': '$credential\n'},
        {...whole, 'address': 'not-an-address'},
        {...whole, 'expiresAt': '2027-01-01T00:00:00'},
        {'credential': credential},
      ]) {
        expect(WalletSession.fromJson(broken), isNull, reason: '$broken');
      }
    });
  });

  group('signing out of a wallet account', () {
    test('ends it here, on the server, and in the provider', () async {
      build();
      await auth.initialize();
      await auth.signInWithWallet();
      await auth.signOut();
      expect(auth.state, const PracticeAuthState.signedOut());
      expect(store.session, isNull);
      expect(requests.last.url.path, '/v1/auth/wallet/sign-out');
      expect(requests.last.headers['authorization'], 'Bearer $credential');
      expect(provider.calls, contains('signOut'));
    });

    test('works offline, and fails only when nothing was ended', () async {
      build();
      await auth.initialize();
      answers['sign-out'] = () => throw http.ClientException('offline');
      await auth.signInWithWallet();
      await auth.signOut();
      expect(store.session, isNull);

      await auth.signInWithWallet();
      store.broken = true;
      await expectLater(auth.signOut(), throwsA(isA<PracticeAuthException>()));
    });
  });

  group('a sign-out the provider missed', () {
    void holdsAlice() =>
        provider.start = () async =>
            provider.emit(const PracticeAuthState.signedIn(privy));

    Future<void> signOutWhileDown() async {
      provider.start = () => Completer<void>().future;
      provider.signOutFails = true;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      await auth.signInWithWallet();
      await auth.signOut();
      expect(store.owed, isTrue);
      provider = Provider();
    }

    test('is kept: the older account never comes back', () async {
      await signOutWhileDown();
      holdsAlice();
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedOut());
      expect(seen, isNot(contains(const PracticeAuthState.signedIn(privy))));
      expect(provider.calls, contains('signOut'));
      // One accepted sign-out proves nothing. The next start does.
      expect(store.owed, isTrue);

      provider = Provider();
      build();
      await auth.initialize();
      expect(provider.calls, isNot(contains('signOut')));
      expect(store.owed, isFalse);
    });

    test('is kept when the provider answers late', () async {
      await signOutWhileDown();
      provider.start = () => Completer<void>().future;
      build(const Duration(milliseconds: 20));
      await auth.initialize();
      provider.emit(const PracticeAuthState.signedIn(privy));
      expect(auth.state, const PracticeAuthState.signedOut());
      expect(provider.calls, contains('signOut'));
    });

    test('is not forgotten by a sign-out during the start itself', () async {
      final slow = Completer<void>();
      provider.start = () => slow.future;
      build();
      final starting = auth.initialize();
      await pumpEventQueue();
      expect(await auth.signInWithWallet(), PracticeSignInResult.signedIn);
      await auth.signOut();
      slow.complete();
      await starting;
      expect(provider.state.status, PracticeAuthStatus.signedOut);
      expect(store.owed, isTrue, reason: 'it only repeats what it was told');
    });

    test(
      'is not undone by a provider button in a new wallet account',
      () async {
        await signOutWhileDown();
        build();
        await auth.initialize();
        store.owed = true;
        provider = Provider()..start = () => Completer<void>().future;
        build(const Duration(milliseconds: 20));
        await auth.initialize();
        await auth.signInWithWallet();
        provider.start = () async {};
        provider.emit(const PracticeAuthState.signedIn(privy));

        provider.signOutFails = true;
        expect(
          await auth.signInWithOAuth(PracticeOAuthProvider.google),
          PracticeSignInResult.failed,
        );
        expect(auth.state.subject, 'solana:$mine');

        provider
          ..signOutFails = false
          ..emit(const PracticeAuthState.signedIn(privy))
          ..result = PracticeSignInResult.cancelled;
        expect(
          await auth.signInWithOAuth(PracticeOAuthProvider.google),
          PracticeSignInResult.cancelled,
          reason: 'a real sign-in ran, not a silent return to the old account',
        );
        expect(auth.state.subject, 'solana:$mine');
        expect(store.owed, isTrue);
      },
    );

    test('counts as owed when the phone cannot say', () async {
      holdsAlice();
      store.owedFailures = 1;
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedIn(privy));

      provider = Provider();
      holdsAlice();
      store.owedFailures = 2;
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedOut());
    });

    test('that nothing recorded is reported', () async {
      build();
      await auth.initialize();
      await auth.signInWithWallet();
      provider.signOutFails = true;
      store.owedFailures = 1;
      await expectLater(auth.signOut(), throwsA(isA<PracticeAuthException>()));
      expect(auth.state, const PracticeAuthState.signedOut());
    });

    test('does not touch an account signed in to afterwards', () async {
      await signOutWhileDown();
      build();
      store.owed = true;
      provider.result = PracticeSignInResult.cancelled;
      provider.start = () async {};
      await auth.initialize();
      await auth.signInWithOAuth(PracticeOAuthProvider.google);
      expect(store.owed, isTrue, reason: 'cancelling keeps the promise');
      provider.result = PracticeSignInResult.signedIn;
      await auth.signInWithOAuth(PracticeOAuthProvider.google);
      await pumpEventQueue();
      expect(auth.state, const PracticeAuthState.signedIn(privy));
      expect(provider.calls, isNot(contains('signOut')));
      expect(store.owed, isFalse);

      provider = Provider();
      holdsAlice();
      build();
      await auth.initialize();
      expect(auth.state, const PracticeAuthState.signedIn(privy));
    });
  });

  test('signing in again ends the wallet session it replaces', () async {
    build();
    await auth.initialize();
    await auth.signInWithWallet();
    final second = 'tw1_${'B' * 43}';
    answers['session'] = () => json({...opened(), 'credential': second});
    expect(await auth.signInWithWallet(), PracticeSignInResult.signedIn);
    await pumpEventQueue();
    expect(requests.last.url.path, '/v1/auth/wallet/sign-out');
    expect(requests.last.headers['authorization'], 'Bearer $credential');
    expect(store.session?.credential, second);
    expect(auth.usesOwnWallet, isTrue);
  });

  test('a provider sign-in that works replaces the wallet account', () async {
    build();
    await auth.initialize();
    await auth.signInWithWallet();
    provider.result = PracticeSignInResult.cancelled;
    await auth.signInWithOAuth(PracticeOAuthProvider.google);
    expect(auth.usesOwnWallet, isTrue);
    provider.result = PracticeSignInResult.signedIn;
    await auth.signInWithOAuth(PracticeOAuthProvider.google);
    await pumpEventQueue();
    expect(auth.state, const PracticeAuthState.signedIn(privy));
    expect(store.session, isNull);
    expect(paths().last, 'sign-out');
  });

  group('orders from a wallet account', () {
    Future<String> sign({
      String subject = 'solana:$mine',
      String from = mine,
    }) => auth.signReviewedTransaction(
      expectedSubject: subject,
      wallet: from,
      transaction: 'tx',
    );
    Matcher fails(String code) => throwsA(
      isA<WalletTradeException>().having((e) => e.code, 'code', code),
    );

    setUp(() async {
      build();
      await auth.initialize();
      await auth.signInWithWallet();
      wallet.asked.clear();
    });

    test('are signed by that wallet and never by the provider', () async {
      expect(await sign(), 'signed-by-wallet');
      expect(wallet.asked, ['sign $mine tx']);
      expect(provider.calls, isNot(contains('trade')));
    });

    test('for another account or wallet are refused before it opens', () async {
      await expectLater(sign(subject: privy), fails('ACCOUNT_CHANGED'));
      await expectLater(sign(from: other), fails('ACCOUNT_CHANGED'));
      expect(wallet.asked, isEmpty);
    });

    test('declined, broken or doubled say so', () async {
      wallet.failure = 'MOBILE_WALLET_CANCELLED';
      await expectLater(sign(), fails('SIGNING_CANCELLED'));
      wallet.failure = 'MOBILE_WALLET_ACCOUNT_CHANGED';
      await expectLater(sign(), fails('WALLET_UNAVAILABLE'));
      wallet.failure = null;
      final hold = Completer<void>();
      wallet.hold = hold.future;
      final first = sign();
      await expectLater(sign(), fails('WALLET_BUSY'));
      hold.complete();
      expect(await first, 'signed-by-wallet');
    });

    test('signed after a sign-out are thrown away', () async {
      final hold = Completer<void>();
      wallet.hold = hold.future;
      final pending = sign();
      unawaited(auth.signOut());
      hold.complete();
      await expectLater(pending, fails('ACCOUNT_CHANGED'));
    });

    test('never reach the provider wallet tools', () async {
      expect(await auth.solanaWallets(expectedSubject: 'solana:$mine'), [mine]);
      await expectLater(
        auth.solanaWallets(expectedSubject: privy),
        throwsA(isA<WalletSetupException>()),
      );
      await expectLater(
        auth.ensureSolanaWallet(expectedSubject: 'solana:$mine'),
        throwsA(isA<WalletSetupException>()),
      );
      expect(provider.calls, ['initialize']);
    });
  });
}
