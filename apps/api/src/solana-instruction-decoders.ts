import { createHash } from 'node:crypto';
import { address, isOffCurveAddress } from '@solana/kit';
import type { Decoder, Encoder, ReadonlyUint8Array } from '@solana/kit';
import { identifySystemInstruction, SystemInstruction, getTransferSolInstructionDataDecoder,
  getTransferSolInstructionDataEncoder, getCreateAccountInstructionDataDecoder,
  getCreateAccountInstructionDataEncoder } from '@solana-program/system';
import { identifyComputeBudgetInstruction, ComputeBudgetInstruction,
  getSetComputeUnitLimitInstructionDataDecoder, getSetComputeUnitLimitInstructionDataEncoder,
  getSetComputeUnitPriceInstructionDataDecoder, getSetComputeUnitPriceInstructionDataEncoder,
  getRequestHeapFrameInstructionDataDecoder, getRequestHeapFrameInstructionDataEncoder,
  getSetLoadedAccountsDataSizeLimitInstructionDataDecoder,
  getSetLoadedAccountsDataSizeLimitInstructionDataEncoder } from '@solana-program/compute-budget';
import { identifyToken2022Instruction, Token2022Instruction, identifyAssociatedTokenInstruction,
  AssociatedTokenInstruction, getTransferInstructionDataDecoder, getTransferInstructionDataEncoder,
  getTransferCheckedInstructionDataDecoder, getTransferCheckedInstructionDataEncoder,
  getApproveInstructionDataDecoder, getApproveInstructionDataEncoder,
  getApproveCheckedInstructionDataDecoder, getApproveCheckedInstructionDataEncoder,
  getRevokeInstructionDataDecoder, getRevokeInstructionDataEncoder,
  getCloseAccountInstructionDataDecoder, getCloseAccountInstructionDataEncoder,
  getSyncNativeInstructionDataDecoder, getSyncNativeInstructionDataEncoder,
  getInitializeAccountInstructionDataDecoder, getInitializeAccountInstructionDataEncoder,
  getInitializeAccount2InstructionDataDecoder, getInitializeAccount2InstructionDataEncoder,
  getInitializeAccount3InstructionDataDecoder, getInitializeAccount3InstructionDataEncoder,
  getInitializeImmutableOwnerInstructionDataDecoder, getInitializeImmutableOwnerInstructionDataEncoder,
  getCreateAssociatedTokenInstructionDataDecoder, getCreateAssociatedTokenInstructionDataEncoder,
  getCreateAssociatedTokenIdempotentInstructionDataDecoder,
  getCreateAssociatedTokenIdempotentInstructionDataEncoder } from '@solana-program/token-2022';

/**
 * Deterministic decoder for the top-level compiled instructions of an unsigned
 * Solana v0 stock-swap transaction. It answers "what would this instruction
 * do", using the pinned official codecs for the four system-level programs, the
 * pinned Jupiter v6 `route_v2` layout and the JupiterZ order engine's `fill`.
 *
 * What this module does NOT verify: that the program addresses are executable
 * accounts owned by a loader, that any referenced account exists or holds the
 * state the instruction assumes, that the cluster is mainnet, that a transfer
 * hook or permanent delegate will not change the effect, or that a route plan's
 * inner instructions match its declared arguments. Those are the account-state
 * and simulation gates. Nothing here signs, sends or approves.
 */
export interface DecodableInstruction {
  readonly programAddress: string;
  readonly accountAddresses: readonly string[];
  readonly data: Uint8Array;
}

export type InstructionDecodeErrorCode = 'UNSUPPORTED_PROGRAM' | 'UNSUPPORTED_INSTRUCTION' | 'INSTRUCTION_INVALID';

export class InstructionDecodeError extends Error {
  constructor(readonly code: InstructionDecodeErrorCode) {
    super('The Solana instruction cannot be reviewed.');
    this.name = 'InstructionDecodeError';
  }
}
const fail = (code: InstructionDecodeErrorCode): never => { throw new InstructionDecodeError(code); };

export const KNOWN_PROGRAMS = Object.freeze({
  system: '11111111111111111111111111111111',
  token: 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA',
  token2022: 'TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb',
  associatedToken: 'ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL',
  computeBudget: 'ComputeBudget111111111111111111111111111111',
  jupiterV6: 'JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4',
  memo: 'MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr',
  /** Jupiter's RFQ (JupiterZ) order engine: a market maker fills a fixed quote. */
  orderEngine: '61DFfeTKM7trxYcPQCM78bJ794ddZprZpAwAnLiwTpYH',
  /** Jupiter Lend's flash loans: a market maker borrows and repays inside one order. */
  flashLoan: 'jupgfSgfuAXv4B6R2Uxu85Z1qdzgju79s6MfZekN6XS',
  /** Native signature check; it takes no accounts and moves nothing. */
  keccakSecp256k: 'KeccakSecp256k11111111111111111111111111111',
  /** Ondo Global Markets: a market maker mints or redeems shares inside one order. */
  ondoGlobalMarkets: 'XzTT4XB8m7sLD2xi6snefSasaswsKCxx5Tifjondogm',
} as const);

export type TokenProgramName = 'token' | 'token_2022';

export type DecodedInstruction =
  | {readonly program: 'system'; readonly kind: 'transfer'; readonly from: string; readonly to: string; readonly lamports: bigint}
  | {readonly program: 'system'; readonly kind: 'create_account'; readonly from: string; readonly newAccount: string;
      readonly lamports: bigint; readonly space: bigint; readonly owner: string}
  | {readonly program: TokenProgramName; readonly kind: 'transfer'; readonly source: string; readonly destination: string;
      readonly authority: string; readonly amount: bigint; readonly checked: boolean; readonly mint: string | null;
      readonly decimals: number | null; readonly extraAccounts: readonly string[]}
  | {readonly program: TokenProgramName; readonly kind: 'approve'; readonly source: string; readonly delegate: string;
      readonly authority: string; readonly amount: bigint; readonly checked: boolean; readonly mint: string | null;
      readonly decimals: number | null}
  | {readonly program: TokenProgramName; readonly kind: 'revoke'; readonly source: string; readonly authority: string}
  | {readonly program: TokenProgramName; readonly kind: 'close_account'; readonly account: string;
      readonly destination: string; readonly authority: string}
  | {readonly program: TokenProgramName; readonly kind: 'sync_native'; readonly account: string}
  | {readonly program: TokenProgramName; readonly kind: 'initialize_account'; readonly variant: 1 | 2 | 3;
      readonly account: string; readonly mint: string; readonly owner: string}
  | {readonly program: TokenProgramName; readonly kind: 'initialize_immutable_owner'; readonly account: string}
  | {readonly program: 'associated_token'; readonly kind: 'create' | 'create_idempotent'; readonly payer: string;
      readonly associatedAccount: string; readonly owner: string; readonly mint: string; readonly tokenProgram: string}
  | {readonly program: 'compute_budget'; readonly kind: 'set_compute_unit_limit'; readonly units: number}
  | {readonly program: 'compute_budget'; readonly kind: 'set_compute_unit_price'; readonly microLamports: bigint}
  | {readonly program: 'compute_budget'; readonly kind: 'request_heap_frame'; readonly bytes: number}
  | {readonly program: 'compute_budget'; readonly kind: 'set_loaded_accounts_data_size_limit'; readonly bytes: number}
  | {readonly program: 'jupiter_v6'; readonly kind: 'route_v2'; readonly tokenProgram: string;
      readonly destinationTokenProgram: string; readonly userTransferAuthority: string;
      readonly userSourceTokenAccount: string; readonly userDestinationTokenAccount: string;
      readonly sourceMint: string; readonly destinationMint: string; readonly platformFeeAccount: string | null;
      readonly eventAuthority: string; readonly routeAccounts: readonly string[];
      readonly inAmount: bigint; readonly quotedOutAmount: bigint; readonly slippageBps: number;
      readonly platformFeeBps: number; readonly routePlanStepCount: number}
  | {readonly program: 'order_engine'; readonly kind: 'fill'; readonly taker: string; readonly maker: string;
      readonly takerInputTokenAccount: string; readonly makerInputTokenAccount: string;
      readonly takerOutputTokenAccount: string; readonly makerOutputTokenAccount: string;
      readonly inputMint: string; readonly inputTokenProgram: string; readonly outputMint: string;
      readonly outputTokenProgram: string; readonly inputAmount: bigint; readonly outputAmount: bigint;
      /** Unix seconds; the program refuses to fill after it. */
      readonly expireAt: bigint; readonly feeBps: number; readonly referralFeeBps: number}
  | {readonly program: 'flash_loan'; readonly kind: 'borrow' | 'payback'; readonly borrower: string;
      readonly borrowerTokenAccount: string; readonly mint: string; readonly amount: bigint}
  | {readonly program: 'keccak_secp256k'; readonly kind: 'verify_signature'}
  | {readonly program: 'ondo_global_markets'; readonly kind: 'mint_with_usdc' | 'redeem_for_usdc'; readonly user: string;
      readonly mint: string; readonly userTokenAccount: string; readonly amount: bigint}
  | {readonly program: 'memo'; readonly kind: 'memo'; readonly byteLength: number};

const MAX_EXTRA_ACCOUNTS = 32;
const MAX_ROUTE_ACCOUNTS = 243; // Repeated references across hops, not unique transaction accounts.
const MAX_ROUTE_PLAN_STEPS = 64;
const MAX_MEMO_BYTES = 566;

/** Anchor discriminator: the first eight bytes of sha256("global:<snake_case name>"). */
function anchorDiscriminator(name: string): Uint8Array {
  return Uint8Array.from(createHash('sha256').update(`global:${name}`).digest().subarray(0, 8));
}
const JUPITER_ROUTE_V2 = anchorDiscriminator('route_v2');

const ORDER_ENGINE_FILL = anchorDiscriminator('fill');
/** Discriminator, input_amount u64, output_amount u64, expire_at i64, fee_bps u16, fee side u8 and referral_bps u16. */
const ORDER_ENGINE_FILL_BYTES = 37;

const FLASH_LOAN_BORROW = anchorDiscriminator('flashloan_borrow');
const FLASH_LOAN_PAYBACK = anchorDiscriminator('flashloan_payback');
/** Discriminator and amount u64. */
const FLASH_LOAN_BYTES = 16;
const ONDO_MINT_WITH_USDC = anchorDiscriminator('mint_with_usdc');
const ONDO_REDEEM_FOR_USDC = anchorDiscriminator('redeem_for_usdc');
/** Discriminator, attestation id [u8; 16], price u64, amount u64 and expiration i64. */
const ONDO_ATTESTED_BYTES = 48;
/** Count, one 11-byte offsets record, a 20-byte address, a 65-byte signature and a 32-byte message. */
const KECCAK_SINGLE_SIGNATURE_BYTES = 129;

function checkedAddress(value: unknown): string {
  try {
    if (typeof value !== 'string' || value.length < 32 || value.length > 44) return fail('INSTRUCTION_INVALID');
    const parsed = address(value);
    if (parsed !== value) return fail('INSTRUCTION_INVALID');
    return parsed;
  } catch (error) {
    if (error instanceof InstructionDecodeError) throw error;
    return fail('INSTRUCTION_INVALID');
  }
}

/** Only an on-curve, nonzero key can be a wallet-held signer or owner. */
function walletAddress(value: string): string {
  const parsed = checkedAddress(value);
  try {
    if (parsed === KNOWN_PROGRAMS.system || isOffCurveAddress(address(parsed))) return fail('INSTRUCTION_INVALID');
  } catch (error) {
    if (error instanceof InstructionDecodeError) throw error;
    return fail('INSTRUCTION_INVALID');
  }
  return parsed;
}

function validated(instruction: DecodableInstruction): DecodableInstruction {
  if (instruction === null || typeof instruction !== 'object' || !(instruction.data instanceof Uint8Array) ||
      !Array.isArray(instruction.accountAddresses) || instruction.accountAddresses.length > 256) {
    return fail('INSTRUCTION_INVALID');
  }
  const programAddress = checkedAddress(instruction.programAddress);
  const accountAddresses = instruction.accountAddresses.map(value => checkedAddress(value));
  return {programAddress, accountAddresses, data: instruction.data};
}

/**
 * Decodes fixed-size instruction data and rejects trailing or non-canonical
 * bytes by re-encoding the decoded value and comparing it with the input.
 */
function exact<T>(decoder: Decoder<T>, encoder: Encoder<T>, data: Uint8Array): T {
  let decoded: T;
  try {
    decoded = decoder.decode(data);
  } catch {
    return fail('INSTRUCTION_INVALID');
  }
  let reencoded: ReadonlyUint8Array;
  try {
    reencoded = encoder.encode(decoded);
  } catch {
    return fail('INSTRUCTION_INVALID');
  }
  if (reencoded.length !== data.length || data.some((byte, index) => byte !== reencoded[index])) {
    return fail('INSTRUCTION_INVALID');
  }
  return decoded;
}

function accounts(list: readonly string[], count: number): readonly string[] {
  if (list.length !== count) return fail('UNSUPPORTED_INSTRUCTION');
  return list;
}

function decodeSystem(instruction: DecodableInstruction): DecodedInstruction {
  let kind: SystemInstruction;
  try { kind = identifySystemInstruction(instruction.data); }
  catch { return fail('UNSUPPORTED_INSTRUCTION'); }
  const list = instruction.accountAddresses;
  switch (kind) {
    case SystemInstruction.TransferSol: {
      const data = exact(getTransferSolInstructionDataDecoder(), getTransferSolInstructionDataEncoder(), instruction.data);
      const [from, to] = accounts(list, 2);
      return Object.freeze({program: 'system', kind: 'transfer', from: walletAddress(from!),
        to: checkedAddress(to!), lamports: data.amount} as const);
    }
    case SystemInstruction.CreateAccount: {
      const data = exact(getCreateAccountInstructionDataDecoder(), getCreateAccountInstructionDataEncoder(), instruction.data);
      const [from, newAccount] = accounts(list, 2);
      return Object.freeze({program: 'system', kind: 'create_account', from: walletAddress(from!),
        newAccount: checkedAddress(newAccount!), lamports: data.lamports, space: data.space,
        owner: checkedAddress(data.programAddress)} as const);
    }
    default:
      // Nonce, assign, allocate and seeded variants change authorities or create
      // program-owned state; none belongs in a reviewed swap.
      return fail('UNSUPPORTED_INSTRUCTION');
  }
}

function decodeComputeBudget(instruction: DecodableInstruction): DecodedInstruction {
  let kind: ComputeBudgetInstruction;
  try { kind = identifyComputeBudgetInstruction(instruction.data); }
  catch { return fail('UNSUPPORTED_INSTRUCTION'); }
  if (instruction.accountAddresses.length !== 0) return fail('INSTRUCTION_INVALID');
  switch (kind) {
    case ComputeBudgetInstruction.SetComputeUnitLimit: {
      const data = exact(getSetComputeUnitLimitInstructionDataDecoder(), getSetComputeUnitLimitInstructionDataEncoder(), instruction.data);
      return Object.freeze({program: 'compute_budget', kind: 'set_compute_unit_limit', units: data.units} as const);
    }
    case ComputeBudgetInstruction.SetComputeUnitPrice: {
      const data = exact(getSetComputeUnitPriceInstructionDataDecoder(), getSetComputeUnitPriceInstructionDataEncoder(), instruction.data);
      return Object.freeze({program: 'compute_budget', kind: 'set_compute_unit_price', microLamports: data.microLamports} as const);
    }
    case ComputeBudgetInstruction.RequestHeapFrame: {
      const data = exact(getRequestHeapFrameInstructionDataDecoder(), getRequestHeapFrameInstructionDataEncoder(), instruction.data);
      return Object.freeze({program: 'compute_budget', kind: 'request_heap_frame', bytes: data.bytes} as const);
    }
    case ComputeBudgetInstruction.SetLoadedAccountsDataSizeLimit: {
      const data = exact(getSetLoadedAccountsDataSizeLimitInstructionDataDecoder(),
        getSetLoadedAccountsDataSizeLimitInstructionDataEncoder(), instruction.data);
      return Object.freeze({program: 'compute_budget', kind: 'set_loaded_accounts_data_size_limit',
        bytes: data.accountDataSizeLimit} as const);
    }
    default:
      // RequestUnits is the deprecated combined limit/fee instruction.
      return fail('UNSUPPORTED_INSTRUCTION');
  }
}

function decodeAssociatedToken(instruction: DecodableInstruction): DecodedInstruction {
  let kind: AssociatedTokenInstruction;
  try { kind = identifyAssociatedTokenInstruction(instruction.data); }
  catch { return fail('UNSUPPORTED_INSTRUCTION'); }
  if (kind === AssociatedTokenInstruction.RecoverNestedAssociatedToken) return fail('UNSUPPORTED_INSTRUCTION');
  const idempotent = kind === AssociatedTokenInstruction.CreateAssociatedTokenIdempotent;
  if (idempotent) {
    exact(getCreateAssociatedTokenIdempotentInstructionDataDecoder(),
      getCreateAssociatedTokenIdempotentInstructionDataEncoder(), instruction.data);
  } else {
    exact(getCreateAssociatedTokenInstructionDataDecoder(), getCreateAssociatedTokenInstructionDataEncoder(), instruction.data);
  }
  const [payer, associatedAccount, owner, mint, systemProgram, tokenProgram] = accounts(instruction.accountAddresses, 6);
  if (systemProgram !== KNOWN_PROGRAMS.system) return fail('INSTRUCTION_INVALID');
  if (tokenProgram !== KNOWN_PROGRAMS.token && tokenProgram !== KNOWN_PROGRAMS.token2022) return fail('INSTRUCTION_INVALID');
  return Object.freeze({program: 'associated_token', kind: idempotent ? 'create_idempotent' : 'create',
    payer: walletAddress(payer!), associatedAccount: checkedAddress(associatedAccount!), owner: checkedAddress(owner!),
    mint: checkedAddress(mint!), tokenProgram} as const);
}

function decodeTokenProgram(instruction: DecodableInstruction, program: TokenProgramName): DecodedInstruction {
  let kind: Token2022Instruction;
  // Token-2022 is a superset of the legacy layouts for every admitted instruction.
  try { kind = identifyToken2022Instruction(instruction.data); }
  catch { return fail('UNSUPPORTED_INSTRUCTION'); }
  const list = instruction.accountAddresses;
  switch (kind) {
    case Token2022Instruction.Transfer: {
      const data = exact(getTransferInstructionDataDecoder(), getTransferInstructionDataEncoder(), instruction.data);
      const [source, destination, authority] = accounts(list, 3);
      return Object.freeze({program, kind: 'transfer', source: checkedAddress(source!),
        destination: checkedAddress(destination!), authority: checkedAddress(authority!), amount: data.amount,
        checked: false, mint: null, decimals: null, extraAccounts: Object.freeze([])} as const);
    }
    case Token2022Instruction.TransferChecked: {
      const data = exact(getTransferCheckedInstructionDataDecoder(), getTransferCheckedInstructionDataEncoder(), instruction.data);
      if (list.length < 4) return fail('UNSUPPORTED_INSTRUCTION');
      // Extra accounts are transfer-hook accounts on Token-2022. On the legacy
      // program they can only be multisig signers, which this review rejects.
      const extras = list.slice(4);
      if (extras.length > 0 && (program === 'token' || extras.length > MAX_EXTRA_ACCOUNTS)) return fail('UNSUPPORTED_INSTRUCTION');
      const [source, mint, destination, authority] = list;
      return Object.freeze({program, kind: 'transfer', source: checkedAddress(source!),
        destination: checkedAddress(destination!), authority: checkedAddress(authority!), amount: data.amount,
        checked: true, mint: checkedAddress(mint!), decimals: data.decimals,
        extraAccounts: Object.freeze(extras.map(value => checkedAddress(value)))} as const);
    }
    case Token2022Instruction.Approve: {
      const data = exact(getApproveInstructionDataDecoder(), getApproveInstructionDataEncoder(), instruction.data);
      const [source, delegate, authority] = accounts(list, 3);
      return Object.freeze({program, kind: 'approve', source: checkedAddress(source!), delegate: checkedAddress(delegate!),
        authority: checkedAddress(authority!), amount: data.amount, checked: false, mint: null, decimals: null} as const);
    }
    case Token2022Instruction.ApproveChecked: {
      const data = exact(getApproveCheckedInstructionDataDecoder(), getApproveCheckedInstructionDataEncoder(), instruction.data);
      const [source, mint, delegate, authority] = accounts(list, 4);
      return Object.freeze({program, kind: 'approve', source: checkedAddress(source!), delegate: checkedAddress(delegate!),
        authority: checkedAddress(authority!), amount: data.amount, checked: true, mint: checkedAddress(mint!),
        decimals: data.decimals} as const);
    }
    case Token2022Instruction.Revoke: {
      exact(getRevokeInstructionDataDecoder(), getRevokeInstructionDataEncoder(), instruction.data);
      const [source, authority] = accounts(list, 2);
      return Object.freeze({program, kind: 'revoke', source: checkedAddress(source!),
        authority: checkedAddress(authority!)} as const);
    }
    case Token2022Instruction.CloseAccount: {
      exact(getCloseAccountInstructionDataDecoder(), getCloseAccountInstructionDataEncoder(), instruction.data);
      const [account, destination, authority] = accounts(list, 3);
      return Object.freeze({program, kind: 'close_account', account: checkedAddress(account!),
        destination: checkedAddress(destination!), authority: checkedAddress(authority!)} as const);
    }
    case Token2022Instruction.SyncNative: {
      exact(getSyncNativeInstructionDataDecoder(), getSyncNativeInstructionDataEncoder(), instruction.data);
      const [account] = accounts(list, 1);
      return Object.freeze({program, kind: 'sync_native', account: checkedAddress(account!)} as const);
    }
    case Token2022Instruction.InitializeAccount: {
      exact(getInitializeAccountInstructionDataDecoder(), getInitializeAccountInstructionDataEncoder(), instruction.data);
      const [account, mint, owner] = accounts(list, 4);
      return Object.freeze({program, kind: 'initialize_account', variant: 1, account: checkedAddress(account!),
        mint: checkedAddress(mint!), owner: checkedAddress(owner!)} as const);
    }
    case Token2022Instruction.InitializeAccount2: {
      const data = exact(getInitializeAccount2InstructionDataDecoder(), getInitializeAccount2InstructionDataEncoder(), instruction.data);
      const [account, mint] = accounts(list, 3);
      return Object.freeze({program, kind: 'initialize_account', variant: 2, account: checkedAddress(account!),
        mint: checkedAddress(mint!), owner: checkedAddress(data.owner)} as const);
    }
    case Token2022Instruction.InitializeAccount3: {
      const data = exact(getInitializeAccount3InstructionDataDecoder(), getInitializeAccount3InstructionDataEncoder(), instruction.data);
      const [account, mint] = accounts(list, 2);
      return Object.freeze({program, kind: 'initialize_account', variant: 3, account: checkedAddress(account!),
        mint: checkedAddress(mint!), owner: checkedAddress(data.owner)} as const);
    }
    case Token2022Instruction.InitializeImmutableOwner: {
      exact(getInitializeImmutableOwnerInstructionDataDecoder(), getInitializeImmutableOwnerInstructionDataEncoder(), instruction.data);
      const [account] = accounts(list, 1);
      return Object.freeze({program, kind: 'initialize_immutable_owner', account: checkedAddress(account!)} as const);
    }
    default:
      // Minting, burning, authority changes, freezing, fee withdrawal and every
      // confidential-transfer instruction stay outside a reviewable swap.
      return fail('UNSUPPORTED_INSTRUCTION');
  }
}

function sameBytes(left: Uint8Array, right: Uint8Array): boolean {
  return left.length === right.length && left.every((byte, index) => byte === right[index]);
}

function readU64(data: Uint8Array, offset: number): bigint {
  let value = 0n;
  for (let index = 7; index >= 0; index -= 1) value = (value << 8n) | BigInt(data[offset + index]!);
  return value;
}

/**
 * Jupiter's current ExactIn layout, verified against its mainnet Anchor IDL
 * C88XWfp26heEmDkmfSzeXP7Fd7GQJ2j9dDTUsyiZbUTa (2026-09-25).
 * V2 moves amounts ahead of the route vector and widens platform fees to u16.
 * Positive-slippage fees and redirected destinations remain unsupported.
 */
function decodeJupiterRouteV2(instruction: DecodableInstruction): DecodedInstruction {
  const {data, accountAddresses: list} = instruction;
  if (data.length < 39 || list.length < 10) return fail('INSTRUCTION_INVALID');
  const view = new DataView(data.buffer, data.byteOffset, data.byteLength);
  const inAmount = readU64(data, 8);
  const quotedOutAmount = readU64(data, 16);
  const slippageBps = view.getUint16(24, true);
  const platformFeeBps = view.getUint16(26, true);
  const positiveSlippageBps = view.getUint16(28, true);
  const routePlanStepCount = view.getUint32(30, true);
  if (inAmount <= 0n || quotedOutAmount <= 0n || slippageBps > 10_000 || platformFeeBps > 10_000 ||
      routePlanStepCount < 1 || routePlanStepCount > MAX_ROUTE_PLAN_STEPS ||
      data.length < 34 + routePlanStepCount * 5) return fail('INSTRUCTION_INVALID');
  if (positiveSlippageBps !== 0) return fail('UNSUPPORTED_INSTRUCTION');
  const [userTransferAuthority, userSourceTokenAccount, userDestinationTokenAccount, sourceMint,
    destinationMint, tokenProgram, destinationTokenProgram, alternateDestination, eventAuthority, programSlot] = list;
  if (programSlot !== KNOWN_PROGRAMS.jupiterV6 || eventAuthority !== 'D8cy77BBepLMngZx6ZukaTff5hCt1HrWyKk3Hnd9oitf' ||
      alternateDestination !== KNOWN_PROGRAMS.jupiterV6) return fail('INSTRUCTION_INVALID');
  // With a nonzero platform fee, the first remaining account is its recipient.
  const platformFeeAccount = platformFeeBps > 0 ? list[10] : null;
  if (platformFeeAccount === undefined || platformFeeAccount === KNOWN_PROGRAMS.jupiterV6) return fail('INSTRUCTION_INVALID');
  const routeAccounts = list.slice(platformFeeBps > 0 ? 11 : 10);
  if (routeAccounts.length < 1 || routeAccounts.length > MAX_ROUTE_ACCOUNTS) return fail('INSTRUCTION_INVALID');
  return Object.freeze({program: 'jupiter_v6', kind: 'route_v2',
    userTransferAuthority: walletAddress(userTransferAuthority!),
    userSourceTokenAccount: checkedAddress(userSourceTokenAccount!),
    userDestinationTokenAccount: checkedAddress(userDestinationTokenAccount!),
    sourceMint: checkedAddress(sourceMint!), destinationMint: checkedAddress(destinationMint!),
    tokenProgram: checkedAddress(tokenProgram!), destinationTokenProgram: checkedAddress(destinationTokenProgram!),
    eventAuthority: checkedAddress(eventAuthority!), platformFeeAccount,
    routeAccounts: Object.freeze(routeAccounts), inAmount, quotedOutAmount, slippageBps, platformFeeBps, routePlanStepCount});
}

/**
 * Only `route_v2` is admitted. Its amounts, slippage and fee sit at fixed
 * offsets ahead of the route plan, exactly where the program reads them.
 *
 * `route` and `shared_accounts_route` are refused: their amounts come after a
 * variable-length route plan, so they can only be located by parsing every
 * step of Jupiter's swap enum. Reading them from the end of the data instead
 * lets appended bytes show the review one set of terms while the program, which
 * deserializes from the front and ignores trailing bytes, executes another.
 * Jupiter's /swap/v2/order has returned `route_v2` for aggregator orders since
 * September 25 (captured vector in the decoder tests) and the order engine's
 * `fill` for market makers, so nothing Trimmy trades needs the older entry points.
 * Exact-out, token-ledger and every unknown entry point stay out of scope too.
 */
function decodeJupiter(instruction: DecodableInstruction): DecodedInstruction {
  const data = instruction.data;
  if (data.length < 8) return fail('INSTRUCTION_INVALID');
  if (sameBytes(data.subarray(0, 8), JUPITER_ROUTE_V2)) return decodeJupiterRouteV2(instruction);
  return fail('UNSUPPORTED_INSTRUCTION');
}

/**
 * JupiterZ fill, verified against the program's on-chain Anchor IDL
 * (ARpUTgSk6XR8aoHGxmQ7RnVvSTFw8mtW6j9Xuxwj9HW1, 2026-09-27) and live unsigned
 * orders: the taker's input moves to the maker and the maker's output to the
 * taker, for exactly these amounts. The deployed program appends a u16 fee,
 * then a side and a u16 rate that stay zero unless the order carries a referral
 * fee. That fee is its own transfer beside the fill; live orders (2026-12-22)
 * use side 0 when it comes off the input and 2 when it comes off the output.
 */
function decodeOrderEngine(instruction: DecodableInstruction): DecodedInstruction {
  const {data, accountAddresses: list} = instruction;
  if (data.length < 8) return fail('INSTRUCTION_INVALID');
  if (!sameBytes(data.subarray(0, 8), ORDER_ENGINE_FILL)) return fail('UNSUPPORTED_INSTRUCTION');
  if (data.length !== ORDER_ENGINE_FILL_BYTES) return fail('UNSUPPORTED_INSTRUCTION');
  const referralSide = data[34]!;
  const referralFeeBps = data[35]! | (data[36]! << 8);
  if (referralSide !== 0 && !(referralSide === 2 && referralFeeBps > 0)) return fail('UNSUPPORTED_INSTRUCTION');
  const inputAmount = readU64(data, 8);
  const outputAmount = readU64(data, 16);
  const expireAtBits = readU64(data, 24);
  // expire_at is an i64; a set sign bit is a negative (already expired) time.
  if (expireAtBits >= 1n << 63n) return fail('INSTRUCTION_INVALID');
  const feeBps = data[32]! | (data[33]! << 8);
  if (inputAmount <= 0n || outputAmount <= 0n || expireAtBits === 0n || feeBps > 10_000 || referralFeeBps > 10_000) return fail('INSTRUCTION_INVALID');
  const [taker, maker, takerInputTokenAccount, makerInputTokenAccount, takerOutputTokenAccount, makerOutputTokenAccount,
    inputMint, inputTokenProgram, outputMint, outputTokenProgram, systemProgram] = accounts(list, 11);
  const tokenPrograms: readonly string[] = [KNOWN_PROGRAMS.token, KNOWN_PROGRAMS.token2022];
  if (systemProgram !== KNOWN_PROGRAMS.system || !tokenPrograms.includes(inputTokenProgram!) ||
      !tokenPrograms.includes(outputTokenProgram!)) return fail('INSTRUCTION_INVALID');
  const takerWallet = walletAddress(taker!);
  const makerWallet = walletAddress(maker!);
  const tokenAccounts = [takerInputTokenAccount!, makerInputTokenAccount!, takerOutputTokenAccount!, makerOutputTokenAccount!];
  if (takerWallet === makerWallet || new Set(tokenAccounts).size !== 4 || inputMint === outputMint) return fail('INSTRUCTION_INVALID');
  return Object.freeze({program: 'order_engine', kind: 'fill', taker: takerWallet, maker: makerWallet,
    takerInputTokenAccount: checkedAddress(takerInputTokenAccount!), makerInputTokenAccount: checkedAddress(makerInputTokenAccount!),
    takerOutputTokenAccount: checkedAddress(takerOutputTokenAccount!), makerOutputTokenAccount: checkedAddress(makerOutputTokenAccount!),
    inputMint: checkedAddress(inputMint!), inputTokenProgram: inputTokenProgram!, outputMint: checkedAddress(outputMint!),
    outputTokenProgram: outputTokenProgram!, inputAmount, outputAmount, expireAt: expireAtBits, feeBps, referralFeeBps} as const);
}

/**
 * Jupiter Lend flash loan, as market makers use it to fund a just-in-time mint.
 * The program publishes no IDL; the layout comes from live unsigned orders and
 * their simulations (2026-12-22): the borrower signs, slot 2 is its token
 * account and slot 3 the borrowed mint. Reconciliation admits it only as the
 * market maker's own step, with none of the taker's accounts among its accounts.
 */
function decodeFlashLoan(instruction: DecodableInstruction): DecodedInstruction {
  const {data} = instruction;
  if (data.length < 8) return fail('INSTRUCTION_INVALID');
  const kind = sameBytes(data.subarray(0, 8), FLASH_LOAN_BORROW) ? 'borrow' as const
    : sameBytes(data.subarray(0, 8), FLASH_LOAN_PAYBACK) ? 'payback' as const : fail('UNSUPPORTED_INSTRUCTION');
  if (data.length !== FLASH_LOAN_BYTES) return fail('UNSUPPORTED_INSTRUCTION');
  const list = accounts(instruction.accountAddresses, 14);
  const amount = readU64(data, 8);
  if (amount <= 0n) return fail('INSTRUCTION_INVALID');
  return Object.freeze({program: 'flash_loan', kind, borrower: walletAddress(list[0]!),
    borrowerTokenAccount: checkedAddress(list[2]!), mint: checkedAddress(list[3]!), amount} as const);
}

/**
 * Ondo Global Markets' attested mint and redemption, verified against the
 * program's on-chain Anchor IDL (BiRZrRq2YfYC5gwyWWw8JxAwji2fBkrw9tv8vVMt3Zht,
 * 2026-12-22). Every other entry point, including its admin ones, is refused.
 */
function decodeOndoGlobalMarkets(instruction: DecodableInstruction): DecodedInstruction {
  const {data} = instruction;
  if (data.length < 8) return fail('INSTRUCTION_INVALID');
  const kind = sameBytes(data.subarray(0, 8), ONDO_MINT_WITH_USDC) ? 'mint_with_usdc' as const
    : sameBytes(data.subarray(0, 8), ONDO_REDEEM_FOR_USDC) ? 'redeem_for_usdc' as const : fail('UNSUPPORTED_INSTRUCTION');
  if (data.length !== ONDO_ATTESTED_BYTES) return fail('UNSUPPORTED_INSTRUCTION');
  const list = accounts(instruction.accountAddresses, 25);
  const amount = readU64(data, 32);
  if (amount <= 0n || list[24] !== KNOWN_PROGRAMS.ondoGlobalMarkets) return fail('INSTRUCTION_INVALID');
  return Object.freeze({program: 'ondo_global_markets', kind, user: walletAddress(list[0]!), mint: checkedAddress(list[1]!),
    userTokenAccount: checkedAddress(list[6]!), amount} as const);
}

/** The native secp256k1 check of one 32-byte message. It reads instruction data only. */
function decodeKeccakSecp256k(instruction: DecodableInstruction): DecodedInstruction {
  accounts(instruction.accountAddresses, 0);
  if (instruction.data.length !== KECCAK_SINGLE_SIGNATURE_BYTES || instruction.data[0] !== 1) return fail('UNSUPPORTED_INSTRUCTION');
  return Object.freeze({program: 'keccak_secp256k', kind: 'verify_signature'} as const);
}

export function decodeInstruction(instruction: DecodableInstruction): DecodedInstruction {
  const checked = validated(instruction);
  switch (checked.programAddress) {
    case KNOWN_PROGRAMS.system: return decodeSystem(checked);
    case KNOWN_PROGRAMS.computeBudget: return decodeComputeBudget(checked);
    case KNOWN_PROGRAMS.associatedToken: return decodeAssociatedToken(checked);
    case KNOWN_PROGRAMS.token: return decodeTokenProgram(checked, 'token');
    case KNOWN_PROGRAMS.token2022: return decodeTokenProgram(checked, 'token_2022');
    case KNOWN_PROGRAMS.jupiterV6: return decodeJupiter(checked);
    case KNOWN_PROGRAMS.orderEngine: return decodeOrderEngine(checked);
    case KNOWN_PROGRAMS.flashLoan: return decodeFlashLoan(checked);
    case KNOWN_PROGRAMS.keccakSecp256k: return decodeKeccakSecp256k(checked);
    case KNOWN_PROGRAMS.ondoGlobalMarkets: return decodeOndoGlobalMarkets(checked);
    case KNOWN_PROGRAMS.memo: {
      if (checked.data.length < 1 || checked.data.length > MAX_MEMO_BYTES) return fail('INSTRUCTION_INVALID');
      return Object.freeze({program: 'memo', kind: 'memo', byteLength: checked.data.length} as const);
    }
    default: return fail('UNSUPPORTED_PROGRAM');
  }
}
