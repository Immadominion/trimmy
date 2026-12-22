import 'dart:convert';

import 'package:solana/base58.dart';
import 'package:solana/solana.dart' show Ed25519HDPublicKey;

const _usdc = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';
const _token = 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA';
const _token2022 = 'TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb';
const _compute = 'ComputeBudget111111111111111111111111111111';
const _jupiter = 'JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4';

/// An unsigned buy or sell in the shape Jupiter really returns: one route that
/// only [wallet] signs, between its own token accounts, derived as on chain.
Future<String> tradeTransaction({
  required String wallet,
  required String mint,
  String side = 'buy',
  String amountRaw = '5000000',
  required String outputRaw,
}) async {
  Future<String> own(String mint, String program) async =>
      (await Ed25519HDPublicKey.findProgramAddress(
        programId: Ed25519HDPublicKey.fromBase58(
          'ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL',
        ),
        seeds: [
          wallet,
          program,
          mint,
        ].map((key) => Ed25519HDPublicKey.fromBase58(key).bytes),
      )).toBase58();
  List<int> little(BigInt value, int size) => [
    for (var i = 0; i < size; i++)
      ((value >> (8 * i)) & BigInt.from(255)).toInt(),
  ];
  final usdc = await own(_usdc, _token), stock = await own(mint, _token2022);
  final buying = side == 'buy';
  final keys = [
    wallet,
    buying ? usdc : stock,
    buying ? stock : usdc,
    'SysvarRent111111111111111111111111111111111', // stands in for the fee account
    _compute,
    _jupiter,
  ];
  int at(String key) => keys.indexOf(key);
  final loaded = keys.length;
  final route = [
    0xbb, 0x64, 0xfa, 0xcc, 0x31, 0xc4, 0xaf, 0x14, // route_v2
    ...little(BigInt.parse(amountRaw), 8),
    ...little(BigInt.parse(outputRaw), 8),
    ...little(BigInt.from(50), 2), // slippage
    ...little(BigInt.from(20), 2), // platform fee
    ...little(BigInt.zero, 2),
    ...little(BigInt.one, 4),
    0, 16, 39, 0, 1,
  ];
  final routeAccounts = [
    0, 1, 2, loaded, loaded + 1, loaded + 2, loaded + 3, //
    at(_jupiter), loaded + 1, at(_jupiter), 3,
  ];
  final bytes = [
    1, ...List.filled(64, 0), // one empty signature
    0x80, 1, 0, 2, // version 0, one signer, two read-only programs
    keys.length, for (final key in keys) ...base58decode(key),
    ...List.filled(32, 9), // recent blockhash
    2,
    at(_compute), 0, 5, 2, ...little(BigInt.from(120000), 4),
    at(_jupiter), routeAccounts.length, ...routeAccounts, //
    route.length, ...route,
    1, ...List.filled(32, 8), 1, 0, 3, 1, 2, 3, // one lookup table
  ];
  return base64Encode(bytes);
}
