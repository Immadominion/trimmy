import {address, getAddressEncoder, getProgramDerivedAddress} from '@solana/addresses';
import {planSigning, TransactionCheckError} from './solana-wire.js';
import {USDC_MINT} from './amounts.js';

/**
 * What the wallet is about to sign for a buy or a sell, read on this device.
 *
 * The API builds and reviews every order. This is the second lock: it does not take
 * the API's word for what the transaction does. It reads the bytes and signs only a
 * swap of the amount the person typed, between their own token accounts for the two
 * tokens they chose, that the chain itself holds to at least the minimum shown on
 * screen. Anything else that would use the wallet's signature is refused: a transfer
 * to someone else, an approval, a change of authority, an unknown program.
 *
 * Offline only. Accounts loaded through lookup tables cannot be named here, so the
 * wallet's part in each instruction is pinned by position and by the wallet's own
 * token account addresses, which are derived on this device. What a route does
 * inside Jupiter, and whether the price is fair, remain the API's checks.
 */
const COMPUTE = 'ComputeBudget111111111111111111111111111111';
const ATA = 'ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL';
const TOKEN = 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA';
const TOKEN_2022 = 'TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb';
const JUPITER = 'JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4';
const ORDER_ENGINE = '61DFfeTKM7trxYcPQCM78bJ794ddZprZpAwAnLiwTpYH';
const MEMO = 'MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr';
/** A market maker's own funding of an RFQ fill. They may never name the wallet. */
const MAKER_STEPS: readonly string[] = ['jupgfSgfuAXv4B6R2Uxu85Z1qdzgju79s6MfZekN6XS',
  'KeccakSecp256k11111111111111111111111111111', 'XzTT4XB8m7sLD2xi6snefSasaswsKCxx5Tifjondogm'];
const WRAPPED_SOL = 'So11111111111111111111111111111111111111112';
/** Anchor discriminators: sha256("global:route_v2") and sha256("global:fill"), first eight bytes. */
const ROUTE_V2 = [0xbb, 0x64, 0xfa, 0xcc, 0x31, 0xc4, 0xaf, 0x14];
const FILL = [0xa8, 0x60, 0xb7, 0xa3, 0x5c, 0x0a, 0x28, 0xa0];
const MAX_FEE_BPS = 100n;
const MAX_SLIPPAGE_BPS = 1_000;
const MAX_PRIORITY_LAMPORTS = 5_000_000n;
const MAX_ACCOUNT_OPENINGS = 4;
const MAX_RFQ_EXPIRY_SECONDS = 600n;
const U64_MAX = 18_446_744_073_709_551_615n;

export interface TradeIntent {
  readonly wallet: string;
  readonly transaction: string;
  readonly route: 'aggregator' | 'rfq' | null;
  readonly side: 'buy' | 'sell';
  readonly inputMint: string;
  readonly outputMint: string;
  /** What the person typed, in raw units of the input token. */
  readonly inputAmountRaw: string;
  /** The least they were shown they would receive, in raw units of the output token. */
  readonly minimumOutputAmountRaw: string;
}

const reject = (): never => {throw new TransactionCheckError('INVALID_TRANSACTION');};
const raw = (value: string): bigint => {
  if (typeof value !== 'string' || !/^(?:0|[1-9][0-9]{0,19})$/.test(value) || BigInt(value) > U64_MAX) return reject();
  return BigInt(value);
};
const little = (bytes: Uint8Array, start: number, size: number): bigint => {
  if (start + size > bytes.length) return reject();
  let out = 0n; for (let i = size - 1; i >= 0; i--) out = out * 256n + BigInt(bytes[start + i]!);
  return out;
};
const starts = (bytes: Uint8Array, prefix: readonly number[]) => bytes.length >= prefix.length && prefix.every((byte, index) => bytes[index] === byte);
async function associated(owner: string, mint: string, program: string): Promise<string> {
  const encode = getAddressEncoder();
  const [key] = await getProgramDerivedAddress({programAddress: address(ATA),
    seeds: [encode.encode(address(owner)), encode.encode(address(program)), encode.encode(address(mint))]});
  return key;
}

export async function checkTradeTransaction(input: TradeIntent, now: () => number = Date.now): Promise<void> {
  const intent = {...input}; // Capture the approved intent before any async derivation.
  const plan = planSigning(intent.transaction, intent.wallet, intent.route), tx = plan.parsed;
  const rfq = plan.route === 'rfq';
  // Every signer pays or trades; a read-only signer has no place in an order.
  if (tx.version !== 0 || tx.signers.some((_, index) => !tx.writable[index])) return reject();
  const typed = raw(intent.inputAmountRaw), minimum = raw(intent.minimumOutputAmountRaw);
  const buying = intent.side === 'buy';
  if (typed === 0n || minimum === 0n || intent.inputMint === intent.outputMint ||
      (buying ? intent.inputMint !== USDC_MINT : intent.outputMint !== USDC_MINT) ||
      intent.side !== 'buy' && intent.side !== 'sell') return reject();
  const stock = buying ? intent.outputMint : intent.inputMint;
  if (stock === USDC_MINT || stock === WRAPPED_SOL) return reject();
  // The wallet's own accounts for the pair, derived here and never taken from the API.
  const usdcAccount = await associated(intent.wallet, USDC_MINT, TOKEN);
  const stockAccounts = [await associated(intent.wallet, stock, TOKEN_2022), await associated(intent.wallet, stock, TOKEN)];
  const wrappedSolAccount = await associated(intent.wallet, WRAPPED_SOL, TOKEN);
  const sources = buying ? [usdcAccount] : stockAccounts, destinations = buying ? stockAccounts : [usdcAccount];
  const own = new Set([usdcAccount, ...stockAccounts, wrappedSolAccount]);

  const walletIndex = plan.slot;
  /** A static account's address; null for one loaded through a lookup table. */
  const key = (index: number | undefined): string | null => index !== undefined && index < tx.accounts.length ? tx.accounts[index]! : null;
  let units: bigint | null = null, price: bigint | null = null, heap = false, loaded = false;
  let openings = 0, route = 0, fills = 0, fillIndex = -1, feeIndex = -1;
  let fillInput = 0n, fillOutput = 0n, fee = 0n, routeMinimum = 0n;

  for (const [position, ix] of tx.instructions.entries()) {
    const program = tx.accounts[ix.programIndex]!;
    if (tx.writable[ix.programIndex]) return reject();
    const named = ix.accounts.includes(walletIndex);
    if (program === COMPUTE) {
      if (ix.accounts.length !== 0) return reject();
      if (ix.data.length === 5 && ix.data[0] === 2 && units === null) units = little(ix.data, 1, 4);
      else if (ix.data.length === 9 && ix.data[0] === 3 && price === null) price = little(ix.data, 1, 8);
      else if (ix.data.length === 5 && ix.data[0] === 1 && !heap) heap = true;
      else if (ix.data.length === 5 && ix.data[0] === 4 && !loaded) loaded = true;
      else return reject();
    } else if (program === ATA) {
      // Opening one of the wallet's own token accounts: the wallet pays and owns it.
      // The program derives the address from the owner, so it cannot be anyone else's.
      if (++openings > MAX_ACCOUNT_OPENINGS || ix.accounts.length !== 6 || ix.accounts[0] !== walletIndex || ix.accounts[2] !== walletIndex ||
          !(ix.data.length === 0 || ix.data.length === 1 && (ix.data[0] === 0 || ix.data[0] === 1)) ||
          key(ix.accounts[1]) === null || ix.accounts[1] === walletIndex) return reject();
    } else if (program === JUPITER) {
      if (rfq || ++route !== 1 || !starts(ix.data, ROUTE_V2) || ix.data.length < 39 || ix.accounts.length < 11) return reject();
      const source = key(ix.accounts[1]), destination = key(ix.accounts[2]);
      const quoted = little(ix.data, 16, 8), slippage = Number(little(ix.data, 24, 2)), platformFee = little(ix.data, 26, 2);
      if (ix.accounts[0] !== walletIndex || source === null || destination === null ||
          !sources.includes(source) || !destinations.includes(destination) ||
          // No redirected destination: both program slots hold the program itself.
          ix.accounts[7] !== ix.programIndex || ix.accounts[9] !== ix.programIndex ||
          little(ix.data, 8, 8) !== typed || slippage > MAX_SLIPPAGE_BPS || platformFee > MAX_FEE_BPS ||
          little(ix.data, 28, 2) !== 0n) return reject();
      // A platform fee goes to its own account, never to one of the wallet's.
      if (platformFee > 0n && (ix.accounts[10] === walletIndex || own.has(key(ix.accounts[10]) ?? ''))) return reject();
      routeMinimum = quoted - quoted * BigInt(slippage) / 10_000n;
    } else if (program === ORDER_ENGINE) {
      if (!rfq || ++fills !== 1 || !starts(ix.data, FILL) || ix.data.length !== 37 || ix.accounts.length !== 11) return reject();
      const source = key(ix.accounts[2]), destination = key(ix.accounts[4]);
      const expires = little(ix.data, 24, 8), seconds = BigInt(Math.floor(now() / 1000));
      if (ix.accounts[0] !== walletIndex || ix.accounts[1] !== 0 || source === null || destination === null ||
          !sources.includes(source) || !destinations.includes(destination) ||
          expires <= seconds || expires - seconds > MAX_RFQ_EXPIRY_SECONDS ||
          little(ix.data, 32, 2) + little(ix.data, 35, 2) > MAX_FEE_BPS) return reject();
      fillInput = little(ix.data, 8, 8); fillOutput = little(ix.data, 16, 8); fillIndex = position;
    } else if (program === TOKEN) {
      if (ix.data.length === 1 && ix.data[0] === 9) {
        // Closing the wallet's own wrapped SOL account, back to the wallet.
        if (ix.accounts.length !== 3 || ix.accounts[1] !== walletIndex || ix.accounts[2] !== walletIndex ||
            key(ix.accounts[0]) !== wrappedSolAccount) return reject();
      } else if (ix.data.length === 10 && ix.data[0] === 12) {
        // The one fee beside an RFQ fill: USDC, from the wallet's own USDC account.
        if (!rfq || feeIndex !== -1 || ix.accounts.length !== 4 || ix.accounts[3] !== walletIndex ||
            key(ix.accounts[0]) !== usdcAccount || ix.accounts[2] === walletIndex || own.has(key(ix.accounts[2]) ?? '') ||
            ix.data[9] !== 6) return reject();
        fee = little(ix.data, 1, 8); feeIndex = position;
      } else return reject();
    } else if (rfq && MAKER_STEPS.includes(program)) {
      // The market maker funds its side with its own accounts. It may not name the
      // wallet or any of the wallet's accounts, so nothing here can use the signature.
      if (named || ix.accounts.some(index => own.has(key(index) ?? ''))) return reject();
    } else if (program === MEMO) {
      // A memo moves nothing.
    } else return reject();
  }

  if (rfq) {
    if (fills !== 1 || route !== 0 || feeIndex !== -1 && feeIndex < fillIndex) return reject();
    // The fee comes off the USDC side: the amount paid on a buy, the proceeds on a sale.
    const gross = buying ? typed : fillOutput;
    if (fee > (gross * MAX_FEE_BPS + 9_999n) / 10_000n) return reject();
    if (buying ? fillInput + fee !== typed || fillOutput < minimum
      : fillInput !== typed || fillOutput < fee || fillOutput - fee < minimum) return reject();
  } else {
    if (route !== 1 || fills !== 0 || feeIndex !== -1 || routeMinimum < minimum) return reject();
  }
  const limit = units ?? 1_400_000n;
  if (limit < 1n || limit > 1_400_000n || (limit * (price ?? 0n) + 999_999n) / 1_000_000n > MAX_PRIORITY_LAMPORTS) return reject();
}
