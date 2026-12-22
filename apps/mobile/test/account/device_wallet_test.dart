import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trimmy/account/account_data_models.dart';
import 'package:trimmy/account/account_portfolio.dart';
import 'package:trimmy/account/http_account_data_client.dart';
import 'package:trimmy/practice_sync/http_transport.dart';

const account = '11111111-1111-4111-8111-111111111111';
const mine = 'So11111111111111111111111111111111111111112';
const other = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';

void main() {
  Future<AccountContextSnapshot> read(DeviceWalletReader? wallets) {
    final client = HttpAccountDataClient(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'schemaVersion': 1,
            'userId': account,
            'xIdentity': {'status': 'missing'},
            'embeddedSolanaWallet': {
              'status': 'candidate',
              'address': mine,
              'verifiedAtUnixSeconds': 1800000000,
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
      baseUri: Uri.parse('https://api.example.test'),
      accountId: account,
      identityToken: () async =>
          const PracticeIdentityToken(accountId: account, token: 'a.b.c'),
    );
    addTearDown(client.close);
    return HttpAccountPortfolioReader(
      client,
      deviceWallets: wallets,
    ).readContext();
  }

  test("the address is kept when it is this device's own wallet", () async {
    final asked = <bool>[];
    final context = await read(({refresh = false}) async {
      asked.add(refresh);
      return [mine];
    });
    expect(context.embeddedSolanaWallet.address, mine);
    expect(asked, [false]);
  });

  test('an address the device does not hold is dropped everywhere', () async {
    for (final own in [
      [other],
      <String>[],
      [mine, other],
    ]) {
      final asked = <bool>[];
      final context = await read(({refresh = false}) async {
        asked.add(refresh);
        return own;
      });
      expect(context.embeddedSolanaWallet.isCandidate, isFalse);
      expect(context.embeddedSolanaWallet.address, isNull);
      expect(
        context.embeddedSolanaWallet.status,
        EmbeddedSolanaWalletStatus.ambiguous,
      );
      expect(asked, [false, true], reason: 'the provider is asked again first');
    }
  });

  test('a wallet made on another device is found by asking again', () async {
    final context = await read(
      ({refresh = false}) async => refresh ? [mine] : [],
    );
    expect(context.embeddedSolanaWallet.address, mine);
  });

  test('a device that cannot answer shows no address', () async {
    await expectLater(
      read(({refresh = false}) async => throw StateError('no session')),
      throwsA(isA<AccountDataException>()),
    );
  });
}
