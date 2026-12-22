/// Account-bound creation of one embedded Solana wallet. This capability never
/// requests a signature, a payment, or an additional wallet.
abstract interface class WalletSetup {
  Future<String> ensureSolanaWallet({required String expectedSubject});
}

/// The embedded Solana wallets the provider's SDK holds on this device for this
/// user. [refresh] asks the provider first, for one created on another device.
abstract interface class DeviceWallets {
  Future<List<String>> solanaWallets({
    required String expectedSubject,
    bool refresh = false,
  });
}

enum WalletSetupFailure {
  unavailable,
  busy,
  accountChanged,
  multipleWallets,
  invalidWallet,
}

class WalletSetupException implements Exception {
  const WalletSetupException(this.failure);
  final WalletSetupFailure failure;
  @override
  String toString() => 'WalletSetupException(${failure.name})';
}

enum WalletSetupOutcome { ready, awaitingServer, unavailable, accountChanged }
