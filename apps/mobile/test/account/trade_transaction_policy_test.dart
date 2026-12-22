import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:trimmy/account/trade_transaction_policy.dart';
import 'package:trimmy/account/wallet_trade_signer.dart';

void main() {
  // The same cases the web app runs (tool/testing/client-trade-fixtures.mjs):
  // both must sign exactly the same orders and refuse exactly the same ones.
  final fixtures =
      (jsonDecode(
                File(
                  '../../tool/testing/fixtures/client-trade-policy.json',
                ).readAsStringSync(),
              )
              as List)
          .cast<Map<String, dynamic>>();
  for (final fixture in fixtures) {
    test('offline trade policy: ${fixture['name']}', () async {
      final intent = fixture['intent'] as Map<String, dynamic>;
      final work = checkTradeTransaction(
        transaction: fixture['transaction'] as String,
        wallet: intent['wallet'] as String,
        route: intent['route'] as String?,
        side: intent['side'] as String,
        inputMint: intent['inputMint'] as String,
        outputMint: intent['outputMint'] as String,
        inputAmountRaw: intent['inputAmountRaw'] as String,
        minimumOutputAmountRaw: intent['minimumOutputAmountRaw'] as String,
        now: () => DateTime.fromMillisecondsSinceEpoch(
          (fixture['nowSeconds'] as int) * 1000,
        ),
      );
      if (fixture['accepted'] == true) {
        await work;
      } else {
        await expectLater(work, throwsA(isA<WalletTradeException>()));
      }
    });
  }

  test('offline trade policy has both kinds of case', () {
    final accepted = fixtures.where((fixture) => fixture['accepted'] == true);
    expect(accepted.length, greaterThanOrEqualTo(10));
    expect(fixtures.length - accepted.length, greaterThanOrEqualTo(60));
  });
}
