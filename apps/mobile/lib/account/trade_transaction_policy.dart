import 'package:solana/solana.dart' show Ed25519HDPublicKey;

import 'reviewed_transaction.dart';
import 'wallet_trade_signer.dart';

/// What the wallet is about to sign for a buy or a sell, read on this phone.
///
/// The API builds and reviews every order. This is the second lock: it does not
/// take the API's word for what the transaction does. It reads the bytes and
/// accepts only a swap of the amount the person typed, between their own token
/// accounts for the two tokens they chose, that the chain itself holds to at
/// least the minimum shown on screen. Anything else that would use the wallet's
/// signature is refused: a transfer to someone else, an approval, a change of
/// authority, an unknown program.
///
/// Offline only. Accounts loaded through lookup tables cannot be named here, so
/// the wallet's part in each instruction is pinned by position and by the
/// wallet's own token account addresses, which are derived on this phone. What
/// a route does inside Jupiter, and whether the price is fair, remain the API's
/// checks. The web app applies the same rules (trade-transaction-policy.ts) and
/// both run the cases in tool/testing/fixtures/client-trade-policy.json.
const _compute = 'ComputeBudget111111111111111111111111111111';
const _ata = 'ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL';
const _token = 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA';
const _token2022 = 'TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb';
const _jupiter = 'JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4';
const _orderEngine = '61DFfeTKM7trxYcPQCM78bJ794ddZprZpAwAnLiwTpYH';
const _memo = 'MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr';
const _usdc = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';
const _wrappedSol = 'So11111111111111111111111111111111111111112';

/// A market maker's own funding of an RFQ fill. They may never name the wallet.
const _makerSteps = {
  'jupgfSgfuAXv4B6R2Uxu85Z1qdzgju79s6MfZekN6XS',
  'KeccakSecp256k11111111111111111111111111111',
  'XzTT4XB8m7sLD2xi6snefSasaswsKCxx5Tifjondogm',
};

/// Anchor discriminators: the first eight bytes of sha256("global:route_v2")
/// and sha256("global:fill").
const _routeV2 = [0xbb, 0x64, 0xfa, 0xcc, 0x31, 0xc4, 0xaf, 0x14];
const _fill = [0xa8, 0x60, 0xb7, 0xa3, 0x5c, 0x0a, 0x28, 0xa0];
const _maxSlippageBps = 1000, _maxAccountOpenings = 4;
final _maxFeeBps = BigInt.from(100);
final _maxPriorityLamports = BigInt.from(5000000);
final _maxRfqExpirySeconds = BigInt.from(600);
final _bps = BigInt.from(10000);
final _u64Max = BigInt.parse('18446744073709551615');

Never _reject() => throw const WalletTradeException('INVALID_TRANSACTION');

BigInt _raw(String value) {
  if (!RegExp(r'^(?:0|[1-9][0-9]{0,19})$').hasMatch(value)) _reject();
  final number = BigInt.parse(value);
  if (number > _u64Max) _reject();
  return number;
}

BigInt _little(List<int> bytes, int start, int size) {
  if (start + size > bytes.length) _reject();
  var out = BigInt.zero;
  for (var i = size - 1; i >= 0; i--) {
    out = (out << 8) + BigInt.from(bytes[start + i]);
  }
  return out;
}

bool _starts(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

Future<String> _associated(String owner, String mint, String program) async =>
    (await Ed25519HDPublicKey.findProgramAddress(
      programId: Ed25519HDPublicKey.fromBase58(_ata),
      seeds: [
        owner,
        program,
        mint,
      ].map((key) => Ed25519HDPublicKey.fromBase58(key).bytes),
    )).toBase58();

/// [inputAmountRaw] is what the person typed and [minimumOutputAmountRaw] the
/// least they were shown they would receive, each in raw units of its token.
/// [route] is what the API called the order, or null when it did not say.
Future<void> checkTradeTransaction({
  required String transaction,
  required String wallet,
  required String? route,
  required String side,
  required String inputMint,
  required String outputMint,
  required String inputAmountRaw,
  required String minimumOutputAmountRaw,
  DateTime Function() now = DateTime.now,
}) async {
  try {
    final tx = ReviewedTransaction.parse(transaction, wallet);
    final rfq = tx.signatures.length == 2;
    if (route != null && route != (rfq ? 'rfq' : 'aggregator')) _reject();
    // Every signer pays or trades; a read-only signer has no place in an order.
    if (!tx.versioned ||
        !tx.writable.take(tx.signatures.length).every((value) => value)) {
      _reject();
    }
    final typed = _raw(inputAmountRaw), minimum = _raw(minimumOutputAmountRaw);
    final buying = side == 'buy';
    if (!buying && side != 'sell' ||
        typed == BigInt.zero ||
        minimum == BigInt.zero ||
        inputMint == outputMint ||
        (buying ? inputMint : outputMint) != _usdc) {
      _reject();
    }
    final stock = buying ? outputMint : inputMint;
    if (stock == _usdc || stock == _wrappedSol) _reject();
    // The wallet's own accounts for the pair, derived here and never taken
    // from the API.
    final usdcAccount = await _associated(wallet, _usdc, _token);
    final stockAccounts = {
      await _associated(wallet, stock, _token2022),
      await _associated(wallet, stock, _token),
    };
    final wrappedSolAccount = await _associated(wallet, _wrappedSol, _token);
    final sources = buying ? {usdcAccount} : stockAccounts;
    final destinations = buying ? stockAccounts : {usdcAccount};
    final own = {usdcAccount, ...stockAccounts, wrappedSolAccount};

    final walletIndex = tx.signerSlot;
    // A static account's address; null for one loaded through a lookup table.
    String? key(int index) =>
        index < tx.accounts.length ? tx.accounts[index] : null;

    BigInt? units, price;
    var heap = false, loaded = false;
    var openings = 0, routes = 0, fills = 0, fillIndex = -1, feeIndex = -1;
    var fillInput = BigInt.zero, fillOutput = BigInt.zero;
    var fee = BigInt.zero, routeMinimum = BigInt.zero;

    for (var position = 0; position < tx.instructions.length; position++) {
      final ix = tx.instructions[position];
      final program = tx.accounts[ix.programIndex];
      final accounts = ix.accounts, data = ix.data;
      if (tx.writable[ix.programIndex]) _reject();
      if (program == _compute) {
        if (accounts.isNotEmpty) _reject();
        if (data.length == 5 && data[0] == 2 && units == null) {
          units = _little(data, 1, 4);
        } else if (data.length == 9 && data[0] == 3 && price == null) {
          price = _little(data, 1, 8);
        } else if (data.length == 5 && data[0] == 1 && !heap) {
          heap = true;
        } else if (data.length == 5 && data[0] == 4 && !loaded) {
          loaded = true;
        } else {
          _reject();
        }
      } else if (program == _ata) {
        // Opening one of the wallet's own token accounts: the wallet pays and
        // owns it. The program derives the address from the owner, so it
        // cannot be anyone else's.
        if (++openings > _maxAccountOpenings ||
            accounts.length != 6 ||
            accounts[0] != walletIndex ||
            accounts[2] != walletIndex ||
            !(data.isEmpty || data.length == 1 && data[0] <= 1) ||
            key(accounts[1]) == null ||
            accounts[1] == walletIndex) {
          _reject();
        }
      } else if (program == _jupiter) {
        if (rfq ||
            ++routes != 1 ||
            !_starts(data, _routeV2) ||
            data.length < 39 ||
            accounts.length < 11) {
          _reject();
        }
        final quoted = _little(data, 16, 8);
        final slippage = _little(data, 24, 2);
        final platformFee = _little(data, 26, 2);
        if (accounts[0] != walletIndex ||
            !sources.contains(key(accounts[1])) ||
            !destinations.contains(key(accounts[2])) ||
            // No redirected destination: both program slots hold the program.
            accounts[7] != ix.programIndex ||
            accounts[9] != ix.programIndex ||
            _little(data, 8, 8) != typed ||
            slippage > BigInt.from(_maxSlippageBps) ||
            platformFee > _maxFeeBps ||
            _little(data, 28, 2) != BigInt.zero) {
          _reject();
        }
        // A platform fee goes to its own account, never to the wallet's.
        if (platformFee > BigInt.zero &&
            (accounts[10] == walletIndex || own.contains(key(accounts[10])))) {
          _reject();
        }
        routeMinimum = quoted - quoted * slippage ~/ _bps;
      } else if (program == _orderEngine) {
        if (!rfq ||
            ++fills != 1 ||
            !_starts(data, _fill) ||
            data.length != 37 ||
            accounts.length != 11) {
          _reject();
        }
        final expires = _little(data, 24, 8);
        final seconds = BigInt.from(now().millisecondsSinceEpoch ~/ 1000);
        if (accounts[0] != walletIndex ||
            accounts[1] != 0 ||
            !sources.contains(key(accounts[2])) ||
            !destinations.contains(key(accounts[4])) ||
            expires <= seconds ||
            expires - seconds > _maxRfqExpirySeconds ||
            _little(data, 32, 2) + _little(data, 35, 2) > _maxFeeBps) {
          _reject();
        }
        fillInput = _little(data, 8, 8);
        fillOutput = _little(data, 16, 8);
        fillIndex = position;
      } else if (program == _token) {
        if (data.length == 1 && data[0] == 9) {
          // Closing the wallet's own wrapped SOL account, back to the wallet.
          if (accounts.length != 3 ||
              accounts[1] != walletIndex ||
              accounts[2] != walletIndex ||
              key(accounts[0]) != wrappedSolAccount) {
            _reject();
          }
        } else if (data.length == 10 && data[0] == 12) {
          // The one fee beside an RFQ fill: USDC, from the wallet's own USDC
          // account.
          if (!rfq ||
              feeIndex != -1 ||
              accounts.length != 4 ||
              accounts[3] != walletIndex ||
              key(accounts[0]) != usdcAccount ||
              accounts[2] == walletIndex ||
              own.contains(key(accounts[2])) ||
              data[9] != 6) {
            _reject();
          }
          fee = _little(data, 1, 8);
          feeIndex = position;
        } else {
          _reject();
        }
      } else if (rfq && _makerSteps.contains(program)) {
        // The market maker funds its side with its own accounts. It may not
        // name the wallet or any of the wallet's accounts, so nothing here can
        // use the signature.
        if (accounts.any(
          (index) => index == walletIndex || own.contains(key(index)),
        )) {
          _reject();
        }
      } else if (program == _memo) {
        // A memo moves nothing.
      } else {
        _reject();
      }
    }

    if (rfq) {
      if (fills != 1 || routes != 0 || feeIndex != -1 && feeIndex < fillIndex) {
        _reject();
      }
      // The fee comes off the USDC side: the amount paid on a buy, the proceeds
      // on a sale.
      final gross = buying ? typed : fillOutput;
      if (fee > (gross * _maxFeeBps + _bps - BigInt.one) ~/ _bps) _reject();
      if (buying
          ? fillInput + fee != typed || fillOutput < minimum
          : fillInput != typed ||
                fillOutput < fee ||
                fillOutput - fee < minimum) {
        _reject();
      }
    } else if (routes != 1 ||
        fills != 0 ||
        feeIndex != -1 ||
        routeMinimum < minimum) {
      _reject();
    }
    final most = BigInt.from(1400000), million = BigInt.from(1000000);
    final limit = units ?? most;
    if (limit < BigInt.one ||
        limit > most ||
        (limit * (price ?? BigInt.zero) + million - BigInt.one) ~/ million >
            _maxPriorityLamports) {
      _reject();
    }
  } on WalletTradeException {
    rethrow;
  } catch (_) {
    _reject();
  }
}
