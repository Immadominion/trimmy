import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:solana/base58.dart';
import 'package:trimmy/account/account_controller.dart';
import 'package:trimmy/account/auth.dart';
import 'package:trimmy/account/mobile_wallet_service.dart';
import 'package:trimmy/account/wallet_fallback_auth.dart';
import 'package:trimmy/design_study/progress.dart';
import 'package:trimmy/practice_sync/durable_state.dart';

/// Signs the same text MobileWalletSignIn makes, with a key made here.
class _Wallet implements OwnWallet {
  _Wallet(this.key, this.address);
  final SimpleKeyPair key;
  final String address;
  String statement =
      'Sign in to Trimmy. This is free and cannot move your money.';

  @override
  bool get available => true;
  @override
  Future<WalletSignInProof> signIn({
    required String nonce,
    required String issuedAt,
    required String expirationTime,
  }) async {
    final text = [
      'trimmy.xyz wants you to sign in with your Solana account:',
      address,
      '',
      statement,
      '',
      'URI: https://trimmy.xyz',
      'Version: 1',
      'Chain ID: solana:mainnet',
      'Nonce: $nonce',
      'Issued At: $issuedAt',
      'Expiration Time: $expirationTime',
    ].join('\n');
    final signed = await Ed25519().sign(utf8.encode(text), keyPair: key);
    return WalletSignInProof(
      address: address,
      signature: base58encode(signed.bytes),
    );
  }

  @override
  Future<String> signTransaction({
    required String address,
    required String transaction,
  }) => throw UnimplementedError();
}

/// A provider that is down: it never answers.
class _SilentProvider implements PracticeAuth {
  @override
  PracticeAuthState get state => const PracticeAuthState.initializing();
  @override
  Stream<PracticeAuthState> get changes => const Stream.empty();
  @override
  Future<void> initialize() => Future.delayed(const Duration(days: 1));
  @override
  Future<PracticeSignInResult> signInWithOAuth(PracticeOAuthProvider _) async =>
      PracticeSignInResult.failed;
  @override
  Future<PracticeEmailCodeResult> sendEmailCode(String email) async =>
      PracticeEmailCodeResult.unavailable;
  @override
  Future<PracticeSignInResult> signInWithEmailCode({
    required String email,
    required String code,
  }) async => PracticeSignInResult.failed;
  @override
  Future<String?> identityToken({required String expectedSubject}) async =>
      null;
  @override
  Future<void> signOut() async {}
  @override
  Future<void> close() async {}
}

class _Sessions implements WalletSessionStore {
  WalletSession? value;
  @override
  Future<WalletSession?> read() async => value;
  @override
  Future<void> write(WalletSession session) async => value = session;
  @override
  Future<void> clear() async => value = null;
  bool owed = false;
  @override
  Future<bool> providerSignOutOwed() async => owed;
  @override
  Future<void> setProviderSignOutOwed(bool value) async => owed = value;
}

class _Store implements PracticeSyncStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<bool> write(String key, String value) async {
    values[key] = value;
    return true;
  }
}

void main() {
  test('with the provider down, a wallet opens an account, keeps it after a '
      'restart, and signs out on the real API and database', () async {
    final api = Uri.parse(Platform.environment['TRIMMY_WALLET_TEST_API']!);
    final http.Client client = IOClient(HttpClient());
    addTearDown(client.close);
    final key = await Ed25519().newKeyPair();
    final address = base58encode((await key.extractPublicKey()).bytes);
    final wallet = _Wallet(key, address);
    final sessions = _Sessions(), store = _Store();

    (AccountController, WalletFallbackAuth) open() {
      final auth = WalletFallbackAuth(
        provider: _SilentProvider(),
        wallet: wallet,
        client: WalletSignInClient(client: client, baseUri: api),
        store: sessions,
        providerWait: const Duration(milliseconds: 100),
      );
      return (
        AccountController(
          auth: auth,
          guestRepository: OfficeProgressRepository(
            read: (_) => null,
            write: (_, _) async => true,
          ),
          store: store,
          httpClient: client,
          baseUri: api,
          bindingAppId: 'wallet-live-test',
          allowLoopbackForTests: true,
        ),
        auth,
      );
    }

    final (first, _) = open();
    await first.initialize();
    expect(first.signInProviderFailed, isTrue);
    expect(first.canSignInWithWallet, isTrue);
    expect(await first.serverReachable(), isTrue);

    // Other words, even signed by the right key, open nothing.
    final words = wallet.statement;
    wallet.statement = 'Sign in to Trimmy.';
    expect(await first.signInWithWallet(), PracticeSignInResult.failed);
    expect(sessions.value, isNull);
    wallet.statement = words;

    expect(await first.signInWithWallet(), PracticeSignInResult.signedIn);
    expect(first.phase, AccountPhase.active, reason: '${first.errorCode}');
    final account = first.accountId;
    expect(account, isNotNull);
    await first.portfolioRepository!.refresh();
    expect(
      first.portfolioState?.context?.embeddedSolanaWallet.address,
      address,
      reason: 'the server knows this account by its own wallet',
    );
    first.dispose();

    final (second, auth) = open();
    await second.initialize();
    expect(second.phase, AccountPhase.active);
    expect(second.accountId, account);
    final credential = sessions.value!.credential;
    Future<int> context() async => (await client.get(
      api.replace(path: '/v1/account/context'),
      headers: {'authorization': 'Bearer $credential'},
    )).statusCode;
    expect(await context(), 200);

    await second.signOut();
    expect(second.phase, isNot(AccountPhase.active));
    expect(auth.usesOwnWallet, isFalse);
    expect(sessions.value, isNull);
    expect(await context(), 401, reason: 'a copied credential is dead too');
    second.dispose();
  });
}
