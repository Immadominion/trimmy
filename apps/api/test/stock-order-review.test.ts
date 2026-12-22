import assert from 'node:assert/strict';
import { createHash, createPrivateKey, createPublicKey } from 'node:crypto';
import { describe, it } from 'node:test';
import { address, getAddressDecoder, getCompiledTransactionMessageEncoder, getTransactionEncoder } from '@solana/kit';
import type { Address, CompiledTransactionMessage, TransactionMessageBytes } from '@solana/kit';
import { AccountState, getMintEncoder, getTokenEncoder,
  getCreateAssociatedTokenIdempotentInstructionDataEncoder } from '@solana-program/token-2022';
import type { ExtensionArgs } from '@solana-program/token-2022';
import { getMintEncoder as getLegacyMintEncoder, getTokenEncoder as getLegacyTokenEncoder,
  AccountState as LegacyAccountState } from '@solana-program/token';
import { getSetComputeUnitLimitInstructionDataEncoder,
  getSetComputeUnitPriceInstructionDataEncoder } from '@solana-program/compute-budget';
import { JUPITER_QUOTE_ASSETS } from '../src/jupiter-quote-reader.js';
import { STOCK_TRADING_ASSETS } from '../src/stock-trading-catalog.js';
import { STOCK_ESTIMATE_ASSET } from '../src/stock-estimates.js';
import type { StockEstimate } from '../src/stock-estimates.js';
import { KNOWN_PROGRAMS } from '../src/solana-instruction-decoders.js';
import { deriveAssociatedTokenAddress } from '../src/solana-account-state.js';
import { bindStockOrderDraft, inspectStockDraftStructure, admitStockDraftForSimulation,
  assertStockDraftReadyForSimulation, StockOrderDraftError, STOCK_DRAFT_MAINNET_GENESIS } from '../src/stock-order-draft.js';
import type { StockDraftBinding, StockOrderDraft, StockOrderDraftContext,
  StockDraftStructuralInspection } from '../src/stock-order-draft.js';
import type { ResolvedStockTransactionAccounts } from '../src/stock-order-lookup-resolver.js';
import type { VerifiedStockOrderLifetime } from '../src/stock-order-lifetime-verifier.js';
import { SolanaMainnetStockOrderSemanticsReader, StockOrderSemanticsError } from '../src/stock-order-semantics.js';
import { reconcileStockOrderTerms, reconciliationDigest,
  StockOrderReconciliationError } from '../src/stock-order-terms-reconciliation.js';
import { SolanaMainnetStockOrderSimulator, StockOrderSimulationError } from '../src/stock-order-simulation.js';
import { reviewStockOrder, reviewedIntentUsable, REVIEW_VALIDITY_MS,
  StockOrderReviewError } from '../src/stock-order-review.js';

// Deterministic on-curve keys. No private key is used to sign a transaction.
function key(label: string): Address {
  const seed = createHash('sha256').update(`trimmy-review-${label}`).digest();
  const pkcs8 = Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), seed]);
  const spki = createPublicKey(createPrivateKey({key: pkcs8, format: 'der', type: 'pkcs8'}))
    .export({format: 'der', type: 'spki'});
  return getAddressDecoder().decode(Uint8Array.from(spki.subarray(spki.length - 32)));
}
const taker = key('taker');
const eventAuthority = address('D8cy77BBepLMngZx6ZukaTff5hCt1HrWyKk3Hnd9oitf');
const poolAccount = key('pool');
const usdcMint = address(JUPITER_QUOTE_ASSETS.USDC.mint);
const aaplxMint = address(STOCK_ESTIMATE_ASSET.variantMint);
// The reviewed swap must use the taker's own canonical associated accounts, so
// the fixtures derive them exactly as the review gates do.
const sourceAta = await deriveAssociatedTokenAddress(taker, JUPITER_QUOTE_ASSETS.USDC.mint, 'token');
const destinationAta = await deriveAssociatedTokenAddress(taker, STOCK_ESTIMATE_ASSET.variantMint, 'token_2022');
const userId = '12345678-1234-4567-8123-123456789abc';
const at = (seconds: number) => `2026-09-15T09:00:${String(seconds).padStart(2, '0')}.000Z`;
const INPUT_RAW = 10_000_000n;
const QUOTED_OUT = 2_972_350n;
const SLIPPAGE_BPS = 50;
const MINIMUM_OUT = QUOTED_OUT - (QUOTED_OUT * BigInt(SLIPPAGE_BPS)) / 10_000n;
const sha256 = (value: Uint8Array | string) => createHash('sha256').update(value).digest('hex');

function u32(value: number): number[] { return [value & 0xff, (value >> 8) & 0xff, (value >> 16) & 0xff, (value >>> 24) & 0xff]; }
function u64(value: bigint): number[] {
  const out: number[] = [];
  let rest = value;
  for (let index = 0; index < 8; index += 1) { out.push(Number(rest & 0xffn)); rest >>= 8n; }
  return out;
}
function anchor(name: string): number[] {
  return [...createHash('sha256').update(`global:${name}`).digest().subarray(0, 8)];
}
/** Jupiter route_v2: amounts, slippage, fee and positive-slippage fee, then a one-step plan. */
function routeData(options: {inAmount?: bigint; quotedOut?: bigint; slippageBps?: number; feeBps?: number} = {}): Uint8Array {
  const slippage = options.slippageBps ?? SLIPPAGE_BPS, fee = options.feeBps ?? 0;
  return Uint8Array.from([
    ...anchor('route_v2'), ...u64(options.inAmount ?? INPUT_RAW), ...u64(options.quotedOut ?? QUOTED_OUT),
    slippage & 0xff, (slippage >> 8) & 0xff, fee & 0xff, (fee >> 8) & 0xff, 0, 0, ...u32(1), 0, 16, 39, 0, 1,
  ]);
}
/** route_v2 accounts: authority, source, destination, both mints, both token programs, the
 * unused alternate destination and program slots (Jupiter itself), the event authority, the pool. */
const ROUTE_ACCOUNTS = (destination = 2) => [0, 1, destination, 9, 10, 7, 12, 6, 11, 6];

/**
 * A realistic unsigned v0 Jupiter swap: compute budget limit and price, an
 * idempotent associated-account create for the output mint, then the route.
 */
const STATIC_ACCOUNTS: readonly Address[] = [
  taker,                                    // 0 fee payer and signer
  address(sourceAta),                       // 1 taker USDC associated account
  address(destinationAta),                  // 2 taker AAPLx associated account
  poolAccount,                              // 3
  address(KNOWN_PROGRAMS.computeBudget),    // 4
  address(KNOWN_PROGRAMS.associatedToken),  // 5
  address(KNOWN_PROGRAMS.jupiterV6),        // 6
  address(KNOWN_PROGRAMS.token),            // 7
  address(KNOWN_PROGRAMS.system),           // 8
  usdcMint,                                 // 9
  aaplxMint,                                // 10
  eventAuthority,                           // 11
  address(KNOWN_PROGRAMS.token2022),        // 12
];
const COMPUTE_LIMIT = 420_000;
// A liquidity pool account owned by some other program decodes as unclassified state.
const POOL_PROGRAM = 'whirLbMiicVdio4qvUfM5KAg6Ct8VwpYzGff3uctyCc';

function swapMessage(overrides: {instructions?: CompiledTransactionMessage['instructions']; staticAccounts?: readonly Address[]} = {}):
CompiledTransactionMessage & {lifetimeToken: string} {
  const instructions = overrides.instructions ?? [
    {programAddressIndex: 4, accountIndices: [], data: Uint8Array.from(
      getSetComputeUnitLimitInstructionDataEncoder().encode({units: COMPUTE_LIMIT}))},
    {programAddressIndex: 4, accountIndices: [], data: Uint8Array.from(
      getSetComputeUnitPriceInstructionDataEncoder().encode({microLamports: 1_000n}))},
    {programAddressIndex: 5, accountIndices: [0, 2, 0, 10, 8, 12], data: Uint8Array.from(
      getCreateAssociatedTokenIdempotentInstructionDataEncoder().encode({}))},
    {programAddressIndex: 6, accountIndices: [...ROUTE_ACCOUNTS(), 3], data: routeData()},
  ];
  const staticAccounts = overrides.staticAccounts ?? STATIC_ACCOUNTS;
  return {
    version: 0,
    header: {numSignerAccounts: 1, numReadonlySignerAccounts: 0, numReadonlyNonSignerAccounts: staticAccounts.length - 4},
    staticAccounts: [...staticAccounts],
    lifetimeToken: getAddressDecoder().decode(new Uint8Array(32).fill(9)),
    instructions, addressTableLookups: [],
  } as unknown as CompiledTransactionMessage & {lifetimeToken: string};
}

function wire(message = swapMessage()): Buffer {
  const messageBytes = getCompiledTransactionMessageEncoder().encode(message) as TransactionMessageBytes;
  return Buffer.from(getTransactionEncoder().encode({messageBytes, signatures: {[taker]: null}}));
}

function estimate(): StockEstimate {
  return {
    schemaVersion: 1, kind: 'indicative', network: 'solana:mainnet-beta', provider: 'jupiter-swap-v2',
    executable: false, walletChecked: false, networkFees: null,
    input: {symbol: 'USDC', mint: JUPITER_QUOTE_ASSETS.USDC.mint, decimals: 6, amountRaw: INPUT_RAW.toString()},
    output: {symbol: 'AAPLx', mint: STOCK_ESTIMATE_ASSET.variantMint, decimals: 8,
      estimatedAmountRaw: QUOTED_OUT.toString(), quotedMinimumAmountRaw: MINIMUM_OUT.toString()},
    slippageBps: SLIPPAGE_BPS, swapFee: {basisPoints: 10, mint: JUPITER_QUOTE_ASSETS.USDC.mint}, router: 'metis',
    requestedAt: at(0), receivedAt: at(1), refreshAfter: at(10), providerExpiresAt: null,
    assetId: 'apple', variantMint: STOCK_ESTIMATE_ASSET.variantMint, side: 'buy', executionEnabled: false,
    eligibility: 'unverified', amountUnits: 'raw_token_units',
  };
}

function context(clock: {now: number}): StockOrderDraftContext {
  const observation = {genesisHash: STOCK_DRAFT_MAINNET_GENESIS, blockHeight: '1000', observedAt: at(3)} as const;
  return {
    authenticatedUserId: userId, verifiedTaker: taker, expected: estimate(), requestStartedAt: at(2),
    chainObservation: observation,
    validityAuthority: {
      now: () => clock.now,
      readChainObservation: async () => ({...observation, blockHeight: '1001',
        observedAt: new Date(clock.now).toISOString()}),
    },
  };
}

function payload(changes: Record<string, unknown> = {}, message = swapMessage()): Record<string, unknown> {
  const quote = estimate();
  return {
    inputMint: quote.input.mint, outputMint: quote.output.mint, inAmount: quote.input.amountRaw,
    outAmount: quote.output.estimatedAmountRaw, otherAmountThreshold: quote.output.quotedMinimumAmountRaw,
    swapMode: 'ExactIn', slippageBps: quote.slippageBps, feeBps: quote.swapFee.basisPoints,
    feeMint: quote.swapFee.mint, router: quote.router, mode: 'manual', taker,
    transaction: wire(message).toString('base64'), requestId: 'order-review-1',
    lastValidBlockHeight: '1150', ...changes,
  };
}

function binding(draft: StockOrderDraft, changes: Partial<StockDraftBinding> = {}): StockDraftBinding {
  return {
    authenticatedUserId: userId, verifiedTaker: taker, requestId: draft.summary.requestId,
    transactionMessageHash: draft.summary.transactionMessageHash, bindingHash: draft.summary.bindingHash, ...changes,
  };
}

/** Static-only account map, exactly what the lookup resolver returns for this message. */
function resolvedAccounts(structure: StockDraftStructuralInspection, staticAccounts = STATIC_ACCOUNTS): ResolvedStockTransactionAccounts {
  const accountIndexMap = staticAccounts.map((value, accountIndex) => Object.freeze({
    accountIndex, address: value as string, signer: accountIndex === 0,
    writable: accountIndex <= 3, source: 'static' as const, staticAccountIndex: accountIndex,
  }));
  return Object.freeze({
    schemaVersion: 1, kind: 'solana_v0_resolved_account_indexes', network: 'solana:mainnet-beta',
    genesisHash: STOCK_DRAFT_MAINNET_GENESIS, commitment: 'finalized',
    transactionHash: structure.transactionHash, transactionMessageHash: structure.transactionMessageHash,
    resolutionStartedAt: at(3), observedAt: at(3), firstObservationSlot: null, secondObservationSlot: null,
    accountIndexMap: Object.freeze(accountIndexMap), lookupTables: Object.freeze([]),
    provenance: Object.freeze({
      rpcMethods: Object.freeze(['getGenesisHash'] as const), tableAddressesRequested: Object.freeze([]),
      tableReadCount: 0 as const, rpcApiVersion: '3.1.10', retries: 0 as const, cacheUsed: false as const,
      observationsStable: true as const, digestSha256: sha256('resolved'),
    }),
    assessment: Object.freeze({
      status: 'account_indexes_resolved_but_incomplete', clusterGenesis: 'verified',
      lookupTableAccounts: 'not_applicable', lookupTableFreshness: 'point_in_time_only', revalidationRequired: true,
      accountIndexResolution: 'complete', recentBlockhash: 'unverified', programOwnership: 'unverified',
      instructionSemantics: 'unverified', accountState: 'unverified', transactionTerms: 'unverified',
      simulation: 'not_run', approvable: false, readyForSimulation: false, signingEnabled: false,
      broadcastEnabled: false, financialOperationsEnabled: false,
    }),
  }) as ResolvedStockTransactionAccounts;
}

function lifetimeEvidence(structure: StockDraftStructuralInspection): VerifiedStockOrderLifetime {
  return Object.freeze({
    schemaVersion: 1, kind: 'solana_recent_blockhash_lifetime_evidence', network: 'solana:mainnet-beta',
    genesisHash: STOCK_DRAFT_MAINNET_GENESIS, commitment: 'finalized',
    transactionHash: structure.transactionHash, transactionMessageHash: structure.transactionMessageHash,
    draftBindingHash: structure.draftBindingHash, candidateTermsHash: structure.candidateTermsHash,
    verificationStartedAt: at(3), observedAt: at(3),
    lifetime: Object.freeze({
      token: structure.lifetimeToken.value, tokenSha256: sha256(structure.lifetimeToken.value),
      semanticKind: 'verified_recent_blockhash', mainnetRecency: 'verified_stable_finalized',
      admittedAtBlockHeight: '1000', providerLastValidBlockHeight: '1150', firstObservedBlockHeight: '1001',
      secondObservedBlockHeight: '1001', remainingBlocksAtSecondObservation: '149',
      providerHeightAssociation: 'bound_not_rpc_derived',
    }),
  }) as unknown as VerifiedStockOrderLifetime;
}

// Account fixtures for the three reviewed accounts plus both mints.
function rpcAccount(data: Uint8Array, owner: string, lamports: number, executable = false) {
  return {data: [Buffer.from(data).toString('base64'), 'base64'], executable, lamports, owner,
    rentEpoch: 0, space: data.byteLength};
}
const AAPLX_EXTENSIONS: ExtensionArgs[] = [
  {__kind: 'PausableConfig', authority: key('pause-authority'), paused: false},
  {__kind: 'DefaultAccountState', state: AccountState.Initialized},
  {__kind: 'TransferHook', authority: key('hook-authority'), programId: address(KNOWN_PROGRAMS.system)},
  {__kind: 'PermanentDelegate', delegate: key('permanent-delegate')},
];
function accountValues(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  const base: Record<string, unknown> = {
    [taker]: rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 40_000_000),
    [sourceAta]: rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({
      mint: usdcMint, owner: taker, amount: 25_000_000n, delegate: null, state: LegacyAccountState.Initialized,
      isNative: null, delegatedAmount: 0n, closeAuthority: null,
    })), KNOWN_PROGRAMS.token, 2_039_280),
    [destinationAta]: rpcAccount(Uint8Array.from(getTokenEncoder().encode({
      mint: aaplxMint, owner: taker, amount: 0n, delegate: null, state: AccountState.Initialized,
      isNative: null, delegatedAmount: 0n, closeAuthority: null, extensions: [{__kind: 'ImmutableOwner'}],
    })), KNOWN_PROGRAMS.token2022, 2_157_600),
    [usdcMint]: rpcAccount(Uint8Array.from(getLegacyMintEncoder().encode({
      mintAuthority: key('usdc-authority'), supply: 5_000_000_000n, decimals: 6, isInitialized: true,
      freezeAuthority: key('usdc-freeze'),
    })), KNOWN_PROGRAMS.token, 1_461_600),
    [aaplxMint]: rpcAccount(Uint8Array.from(getMintEncoder().encode({
      mintAuthority: key('aaplx-authority'), supply: 15_376_355_897_326n, decimals: 8, isInitialized: true,
      freezeAuthority: key('aaplx-freeze'), extensions: AAPLX_EXTENSIONS,
    })), KNOWN_PROGRAMS.token2022, 4_000_000),
    [poolAccount]: rpcAccount(new Uint8Array(64), POOL_PROGRAM, 5_000_000),
    [eventAuthority]: rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 0),
  };
  for (const program of [KNOWN_PROGRAMS.computeBudget, KNOWN_PROGRAMS.associatedToken, KNOWN_PROGRAMS.jupiterV6,
    KNOWN_PROGRAMS.token, KNOWN_PROGRAMS.system]) {
    base[program] = rpcAccount(new Uint8Array(36), 'BPFLoaderUpgradeab1e11111111111111111111111', 1_000_000, true);
  }
  base[KNOWN_PROGRAMS.token2022] = rpcAccount(new Uint8Array(36),
    'BPFLoaderUpgradeab1e11111111111111111111111', 1_000_000, true);
  return {...base, ...overrides};
}

interface RpcCall { readonly method: string; readonly params: readonly unknown[] }

function semanticsFetch(options: {values?: Record<string, unknown>; walletValues?: Record<string, unknown>;
  slot?: number; walletSlot?: number; genesis?: string;
  calls?: RpcCall[]} = {}): typeof globalThis.fetch {
  const values = options.values ?? accountValues();
  return (async (_url: string | URL, init?: {body?: string}) => {
    const request = JSON.parse(String(init?.body)) as {id: string; method: string; params: unknown[]};
    options.calls?.push({method: request.method, params: request.params});
    const confirmed = (request.params[1] as {commitment?: string} | undefined)?.commitment === 'confirmed';
    const observedValues = confirmed ? options.walletValues ?? values : values;
    const body = request.method === 'getGenesisHash'
      ? {jsonrpc: '2.0', id: request.id, result: options.genesis ?? STOCK_DRAFT_MAINNET_GENESIS}
      : {jsonrpc: '2.0', id: request.id, result: {
        context: {slot: (confirmed ? options.walletSlot : undefined) ?? options.slot ?? 447_100_000, apiVersion: '3.1.10'},
        value: (request.params[0] as string[]).map(item => observedValues[item] ?? null),
      }};
    return new Response(JSON.stringify(body), {status: 200, headers: {'content-type': 'application/json'}});
  }) as unknown as typeof globalThis.fetch;
}

interface SimulatedAuthorities { readonly delegate?: Address; readonly delegatedAmount?: bigint; readonly closeAuthority?: Address }
function simulationFetch(options: {postTaker?: number; postSource?: bigint; postDestination?: bigint;
  source?: SimulatedAuthorities; destination?: SimulatedAuthorities;
  err?: unknown; omitErr?: boolean; unitsConsumed?: number; slot?: number; genesis?: string; calls?: RpcCall[]; stockMint?: Address} = {}): typeof globalThis.fetch {
  return (async (_url: string | URL, init?: {body?: string}) => {
    const request = JSON.parse(String(init?.body)) as {id: string; method: string; params: unknown[]};
    options.calls?.push({method: request.method, params: request.params});
    if (request.method === 'getGenesisHash') {
      return new Response(JSON.stringify({jsonrpc: '2.0', id: request.id,
        result: options.genesis ?? STOCK_DRAFT_MAINNET_GENESIS}),
      {status: 200, headers: {'content-type': 'application/json'}});
    }
    const accounts = [
      rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, options.postTaker ?? 39_995_000),
      rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({
        mint: usdcMint, owner: taker, amount: options.postSource ?? 15_000_000n, delegate: options.source?.delegate ?? null,
        state: LegacyAccountState.Initialized, isNative: null, delegatedAmount: options.source?.delegatedAmount ?? 0n,
        closeAuthority: options.source?.closeAuthority ?? null,
      })), KNOWN_PROGRAMS.token, 2_039_280),
      rpcAccount(Uint8Array.from(getTokenEncoder().encode({
        mint: options.stockMint ?? aaplxMint, owner: taker, amount: options.postDestination ?? QUOTED_OUT,
        delegate: options.destination?.delegate ?? null,
        state: AccountState.Initialized, isNative: null, delegatedAmount: options.destination?.delegatedAmount ?? 0n,
        closeAuthority: options.destination?.closeAuthority ?? null,
        extensions: [{__kind: 'ImmutableOwner'}],
      })), KNOWN_PROGRAMS.token2022, 2_157_600),
    ];
    return new Response(JSON.stringify({jsonrpc: '2.0', id: request.id, result: {
      context: {slot: options.slot ?? 447_100_005, apiVersion: '3.1.10'},
      value: {...(options.omitErr ? {} : {err: options.err ?? null}), logs: ['Program log: ok'], unitsConsumed: options.unitsConsumed ?? 180_000,
        accounts, returnData: null},
    }}), {status: 200, headers: {'content-type': 'application/json'}});
  }) as unknown as typeof globalThis.fetch;
}

function prepared(overrides: {message?: CompiledTransactionMessage & {lifetimeToken: string}} = {}) {
  const clock = {now: Date.parse(at(3))};
  const draft = bindStockOrderDraft(payload({}, overrides.message ?? swapMessage()), context(clock));
  const bound = binding(draft);
  const structure = inspectStockDraftStructure(draft, bound);
  return {clock, draft, binding: bound, structure,
    resolved: resolvedAccounts(structure, (overrides.message?.staticAccounts ?? STATIC_ACCOUNTS) as readonly Address[])};
}

const semanticsReader = (fetch: typeof globalThis.fetch, clock: {now: number}) =>
  new SolanaMainnetStockOrderSemanticsReader({rpcUrl: 'https://rpc.example', fetch, now: () => clock.now});
const simulator = (fetch: typeof globalThis.fetch, clock: {now: number}) =>
  new SolanaMainnetStockOrderSimulator({rpcUrl: 'https://rpc.example', fetch, now: () => clock.now});

describe('gate 5: semantics', () => {
  it('decodes every instruction, observes every account and bounds the fee', async () => {
    const calls: RpcCall[] = [];
    const base = prepared();
    const semantics = await semanticsReader(semanticsFetch({calls}), base.clock)
      .read({draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved});
    assert.equal(semantics.kind, 'solana_stock_order_semantics');
    assert.equal(semantics.transactionMessageHash, base.draft.summary.transactionMessageHash);
    assert.equal(semantics.observationSlot, '447100000');
    assert.equal(semantics.rpcApiVersion, '3.1.10');
    assert.deepEqual(calls.map(call => call.method), ['getGenesisHash', 'getMultipleAccounts', 'getMultipleAccounts']);
    // The reader cannot express a simulation or a send.
    assert.deepEqual(semantics.provenance.rpcMethods, ['getGenesisHash', 'getMultipleAccounts', 'getMultipleAccounts']);
    assert.equal(semantics.commitment, 'confirmed');
    assert.equal(semantics.identityCommitment, 'finalized');
    assert.equal(semantics.identityObservationSlot, '447100000');

    assert.deepEqual(semantics.instructions.map(item => item.programName),
      ['computeBudget', 'computeBudget', 'associatedToken', 'jupiterV6']);
    const route = semantics.instructions[3]!.decoded;
    assert.equal(route.program, 'jupiter_v6');
    assert.equal(route.program === 'jupiter_v6' ? route.userTransferAuthority : null, taker);
    assert.equal(route.program === 'jupiter_v6' ? route.inAmount : null, INPUT_RAW.toString());
    assert.equal(route.program === 'jupiter_v6' ? route.destinationMint : null, aaplxMint);
    assert.equal(semantics.computeBudget.unitLimit, COMPUTE_LIMIT);
    assert.equal(semantics.computeBudget.unitPriceMicroLamports, '1000');
    assert.equal(semantics.feeEstimate.baseLamports, '5000');
    assert.equal(semantics.feeEstimate.priorityLamportsUpperBound, '420');
    assert.equal(semantics.feeEstimate.totalLamportsUpperBound, '5420');

    assert.equal(semantics.candidate.takerInputAssociatedAccount.length > 0, true);
    assert.equal(semantics.programs.length, 3);
    for (const program of semantics.programs) assert.equal(program.owner, 'BPFLoaderUpgradeab1e11111111111111111111111');
    const destination = semantics.accounts.find(item => item.address === destinationAta);
    assert.equal(destination?.state.kind, 'token_account');
    assert.equal(semantics.assessment.status, 'semantics_decoded_but_unreconciled');
    assert.equal(semantics.assessment.readyForSimulation, false);
    assert.equal(semantics.assessment.signingEnabled, false);
    assert.equal(semantics.assessment.transactionTerms, 'unverified');
    assert.ok(Object.isFrozen(semantics) && Object.isFrozen(semantics.instructions));
    // No instruction bytes leave the reader.
    const serialized = JSON.stringify(semantics);
    assert.ok(!serialized.includes(Buffer.from(routeData()).toString('base64')));
  });

  it('refuses a mismatched report, the wrong cluster and an unsupported program', async () => {
    const base = prepared();
    const reader = semanticsReader(semanticsFetch(), base.clock);
    await assert.rejects(reader.read({draft: base.draft, binding: base.binding, structure: base.structure,
      resolvedAccounts: {...base.resolved, transactionMessageHash: '0'.repeat(64)} as ResolvedStockTransactionAccounts}),
    (error: unknown) => error instanceof StockOrderSemanticsError && error.code === 'SEMANTICS_STRUCTURE_MISMATCH');
    const wrongCluster = semanticsReader(semanticsFetch({genesis: 'EtWTRABZaYq6iMfeYKouRu166VU2xqa1wcaWoxPkrZBG'}), base.clock);
    await assert.rejects(wrongCluster.read({draft: base.draft, binding: base.binding, structure: base.structure,
      resolvedAccounts: base.resolved}),
    (error: unknown) => error instanceof StockOrderSemanticsError && error.code === 'SEMANTICS_WRONG_NETWORK');

    // A memo-free but unknown program in the message is refused by name.
    const unknownProgram = prepared({message: swapMessage({instructions: [
      {programAddressIndex: 3, accountIndices: [], data: Uint8Array.from([1])},
    ]})});
    await assert.rejects(semanticsReader(semanticsFetch(), unknownProgram.clock).read({
      draft: unknownProgram.draft, binding: unknownProgram.binding, structure: unknownProgram.structure,
      resolvedAccounts: resolvedAccounts(unknownProgram.structure),
    }), (error: unknown) => error instanceof StockOrderSemanticsError && error.code === 'SEMANTICS_PROGRAM_UNSUPPORTED');
  });

  it('refuses a program account that is not executable and an expired draft', async () => {
    const base = prepared();
    const values = accountValues({[KNOWN_PROGRAMS.jupiterV6]:
      rpcAccount(new Uint8Array(36), 'BPFLoaderUpgradeab1e11111111111111111111111', 1_000_000, false)});
    await assert.rejects(semanticsReader(semanticsFetch({values}), base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved,
    }), (error: unknown) => error instanceof StockOrderSemanticsError && error.code === 'SEMANTICS_PROGRAM_NOT_EXECUTABLE');

    const expired = prepared();
    expired.clock.now = Date.parse(expired.draft.summary.notAfter);
    await assert.rejects(semanticsReader(semanticsFetch(), expired.clock).read({
      draft: expired.draft, binding: expired.binding, structure: expired.structure,
      resolvedAccounts: expired.resolved,
    }), (error: unknown) => error instanceof StockOrderSemanticsError && error.code === 'SEMANTICS_DRAFT_EXPIRED');
  });
});

describe('gate 6: terms reconciliation', () => {
  async function semanticsFor(base = prepared(), fetch = semanticsFetch()) {
    return {base, semantics: await semanticsReader(fetch, base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved})};
  }

  it('proves the decoded swap preserves the approved candidate', async () => {
    const {base, semantics} = await semanticsFor();
    const report = reconcileStockOrderTerms({summary: base.draft.summary, semantics, now: base.clock.now});
    assert.equal(report.kind, 'stock_order_terms_reconciliation');
    assert.equal(report.swap.variant, 'route_v2');
    assert.equal(report.swap.taker, taker);
    assert.equal(report.swap.inputAmountRaw, INPUT_RAW.toString());
    assert.equal(report.swap.minimumOutputAmountRaw, MINIMUM_OUT.toString());
    assert.equal(report.swap.slippageBps, SLIPPAGE_BPS);
    assert.equal(report.swap.platformFeeBps, 0);
    assert.equal(report.candidate.minimumOutputFloorRaw, MINIMUM_OUT.toString());
    assert.equal(report.accountState.source.amountRaw, '25000000');
    assert.equal(report.accountState.destination.exists, true);
    assert.equal(report.accountState.outputMint.decimals, 8);
    assert.equal(report.accountState.outputMint.paused, false);
    assert.deepEqual(report.effects.createdAccounts, []);
    assert.equal(report.cost.feeLamportsUpperBound, '5420');
    assert.equal(report.cost.rentLamportsUpperBound, '0');
    // The issuer's extensions stay visible as explicit review flags.
    assert.deepEqual([...report.reviewFlags].sort(), ['output_mint_pausable', 'output_mint_permanent_delegate',
      'output_mint_transfer_hook_extension'].sort());
    assert.ok(report.checks.length >= 8);
    assert.ok(report.checks.every(check => check.passed));
    assert.equal(report.assessment.status, 'terms_reconciled_but_unsimulated');
    assert.equal(report.assessment.readyForSimulation, true);
    assert.equal(report.assessment.approvable, false);
    assert.equal(report.assessment.signingEnabled, false);
    assert.equal(report.assessment.simulation, 'not_run');
    assert.match(reconciliationDigest(report), /^[0-9a-f]{64}$/);
  });

  it('refuses an insufficient balance, an insufficient SOL reserve and a frozen source', async () => {
    const short = await semanticsFor(prepared(), semanticsFetch({values: accountValues({
      [sourceAta]: rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({
        mint: usdcMint, owner: taker, amount: 1n, delegate: null, state: LegacyAccountState.Initialized,
        isNative: null, delegatedAmount: 0n, closeAuthority: null,
      })), KNOWN_PROGRAMS.token, 2_039_280),
    })}));
    assert.throws(() => reconcileStockOrderTerms({summary: short.base.draft.summary, semantics: short.semantics,
      now: short.base.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_SOURCE_BALANCE_INSUFFICIENT');

    const poor = await semanticsFor(prepared(), semanticsFetch({values: accountValues({
      [taker]: rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 100),
    })}));
    assert.throws(() => reconcileStockOrderTerms({summary: poor.base.draft.summary, semantics: poor.semantics,
      now: poor.base.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_TAKER_SOL_INSUFFICIENT');

    const frozen = await semanticsFor(prepared(), semanticsFetch({values: accountValues({
      [sourceAta]: rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({
        mint: usdcMint, owner: taker, amount: 25_000_000n, delegate: null, state: LegacyAccountState.Frozen,
        isNative: null, delegatedAmount: 0n, closeAuthority: null,
      })), KNOWN_PROGRAMS.token, 2_039_280),
    })}));
    assert.throws(() => reconcileStockOrderTerms({summary: frozen.base.draft.summary, semantics: frozen.semantics,
      now: frozen.base.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_SOURCE_ACCOUNT_STATE_INVALID');
  });

  it('refuses a paused output mint and a swap that pays a stranger', async () => {
    const paused = await semanticsFor(prepared(), semanticsFetch({values: accountValues({
      [aaplxMint]: rpcAccount(Uint8Array.from(getMintEncoder().encode({
        mintAuthority: key('aaplx-authority'), supply: 1n, decimals: 8, isInitialized: true,
        freezeAuthority: key('aaplx-freeze'),
        extensions: [{__kind: 'PausableConfig', authority: key('pause-authority'), paused: true}],
      })), KNOWN_PROGRAMS.token2022, 4_000_000),
    })}));
    assert.throws(() => reconcileStockOrderTerms({summary: paused.base.draft.summary, semantics: paused.semantics,
      now: paused.base.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_MINT_STATE_INVALID');

    // The route pays a destination account that is not the taker's own.
    const stranger = prepared({message: swapMessage({instructions: [
      {programAddressIndex: 6, accountIndices: [...ROUTE_ACCOUNTS(3), 3], data: routeData()},
    ]})});
    const strangerSemantics = await semanticsFor(stranger);
    assert.throws(() => reconcileStockOrderTerms({summary: stranger.draft.summary,
      semantics: strangerSemantics.semantics, now: stranger.clock.now}),
    (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_DESTINATION_ACCOUNT_MISMATCH');
  });

  it('refuses a widened slippage, a raised fee and an unexpected token movement', async () => {
    for (const [changes, code] of [
      [{slippageBps: 900}, 'RECONCILIATION_SLIPPAGE_EXCEEDED'],
      [{feeBps: 200}, 'RECONCILIATION_FEE_CAP_EXCEEDED'],
      [{inAmount: 9_000_000n}, 'RECONCILIATION_INPUT_AMOUNT_MISMATCH'],
      [{quotedOut: 100n}, 'RECONCILIATION_OUTPUT_FLOOR_VIOLATED'],
    ] as const) {
      // A fee names its recipient first among the remaining accounts.
      const accounts = 'feeBps' in changes ? [...ROUTE_ACCOUNTS(), 3, 3] : [...ROUTE_ACCOUNTS(), 3];
      const base = prepared({message: swapMessage({instructions: [
        {programAddressIndex: 6, accountIndices: accounts, data: routeData(changes)},
      ]})});
      const semantics = await semanticsFor(base);
      assert.throws(() => reconcileStockOrderTerms({summary: base.draft.summary, semantics: semantics.semantics,
        now: base.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
        error.code === code, Object.keys(changes).join());
    }
    // A top-level token transfer beside the swap is never admitted.
    const withTransfer = prepared({message: swapMessage({instructions: [
      {programAddressIndex: 7, accountIndices: [1, 3, 0], data: Uint8Array.from([3, ...u64(1n)])},
      {programAddressIndex: 6, accountIndices: [...ROUTE_ACCOUNTS(), 3], data: routeData()},
    ]})});
    const semantics = await semanticsFor(withTransfer);
    assert.throws(() => reconcileStockOrderTerms({summary: withTransfer.draft.summary,
      semantics: semantics.semantics, now: withTransfer.clock.now}),
    (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_UNEXPECTED_MOVEMENT');
  });

  it('refuses a missing swap, two swaps and an expired candidate', async () => {
    const none = prepared({message: swapMessage({instructions: [
      {programAddressIndex: 4, accountIndices: [], data: Uint8Array.from(
        getSetComputeUnitLimitInstructionDataEncoder().encode({units: 1_000}))},
    ]})});
    const noneSemantics = await semanticsFor(none);
    assert.throws(() => reconcileStockOrderTerms({summary: none.draft.summary, semantics: noneSemantics.semantics,
      now: none.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_SWAP_INSTRUCTION_MISSING');

    const two = prepared({message: swapMessage({instructions: [
      {programAddressIndex: 6, accountIndices: [...ROUTE_ACCOUNTS(), 3], data: routeData()},
      {programAddressIndex: 6, accountIndices: [...ROUTE_ACCOUNTS(), 3], data: routeData()},
    ]})});
    const twoSemantics = await semanticsFor(two);
    assert.throws(() => reconcileStockOrderTerms({summary: two.draft.summary, semantics: twoSemantics.semantics,
      now: two.clock.now}), (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_MULTIPLE_SWAPS');

    const base = prepared();
    const semantics = await semanticsFor(base);
    assert.throws(() => reconcileStockOrderTerms({summary: base.draft.summary, semantics: semantics.semantics,
      now: Date.parse(base.draft.summary.notAfter)}),
    (error: unknown) => error instanceof StockOrderReconciliationError && error.code === 'RECONCILIATION_EXPIRED');
  });

  it('pins a platform fee to an initialized account for the stated fee mint that is not the taker\'s', async () => {
    const feeAccount = key('jupiter-fee');
    const withFee = (index: number) => prepared({message: swapMessage({staticAccounts: [...STATIC_ACCOUNTS, feeAccount],
      instructions: [{programAddressIndex: 6, accountIndices: [...ROUTE_ACCOUNTS(), index, 3], data: routeData({feeBps: 10})}]})});
    const usdcAccount = (owner: Address, mint: Address = usdcMint) => rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({
      mint, owner, amount: 7n, delegate: null, state: LegacyAccountState.Initialized, isNative: null,
      delegatedAmount: 0n, closeAuthority: null,
    })), KNOWN_PROGRAMS.token, 2_039_280);
    const run = async (index: number, fee: unknown) => {
      const {base, semantics} = await semanticsFor(withFee(index), semanticsFetch({values: accountValues({[feeAccount]: fee})}));
      return () => reconcileStockOrderTerms({summary: base.draft.summary, semantics, now: base.clock.now});
    };
    const report = (await run(13, usdcAccount(key('jupiter-fee-owner'))))();
    assert.equal(report.swap.platformFeeBps, 10);
    assert.equal(report.swap.platformFeeAccount, feeAccount);
    assert.ok(report.checks.some(check => check.name === 'platform fee account'));
    assert.ok(report.reviewFlags.includes('platform_fee_account_present'));
    const mismatch = (error: unknown) => error instanceof StockOrderReconciliationError &&
      error.code === 'RECONCILIATION_FEE_ACCOUNT_MISMATCH';
    // Another mint, no account at all, an account the taker owns, or the taker's own source.
    for (const [index, fee] of [[13, usdcAccount(key('jupiter-fee-owner'), aaplxMint)], [13, null],
      [13, usdcAccount(taker)], [1, usdcAccount(key('jupiter-fee-owner'))]] as const) {
      assert.throws(await run(index, fee), mismatch, String(index));
    }
  });
});

describe('gate 7: isolated simulation', () => {
  async function reconciled() {
    const base = prepared();
    const semantics = await semanticsReader(semanticsFetch(), base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved});
    const reconciliation = reconcileStockOrderTerms({summary: base.draft.summary, semantics, now: base.clock.now});
    return {base, semantics, reconciliation};
  }

  it('never signs or sends, and requires the reconciliation to admit the draft', async () => {
    const {base, semantics, reconciliation} = await reconciled();
    // Without evidence the draft still refuses to become simulation ready.
    assert.throws(() => assertStockDraftReadyForSimulation(base.draft),
      (error: unknown) => error instanceof StockOrderDraftError && error.code === 'STOCK_DRAFT_REVIEW_REQUIRED');
    await assert.rejects(admitStockDraftForSimulation(base.draft, base.binding, {
      transactionMessageHash: reconciliation.transactionMessageHash, draftBindingHash: reconciliation.draftBindingHash,
      candidateTermsHash: reconciliation.candidateTermsHash, status: 'terms_reconciled_but_unsimulated',
      readyForSimulation: false as unknown as true,
    }), (error: unknown) => error instanceof StockOrderDraftError && error.code === 'STOCK_DRAFT_REVIEW_REQUIRED');

    const calls: RpcCall[] = [];
    const simulation = await simulator(simulationFetch({calls}), base.clock)
      .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation});
    assert.deepEqual(calls.map(call => call.method), ['getGenesisHash', 'simulateTransaction']);
    const config = calls[1]!.params[1] as Record<string, unknown>;
    assert.equal(config['sigVerify'], false);
    assert.equal(config['replaceRecentBlockhash'], false);
    assert.equal(config['commitment'], 'confirmed');
    assert.deepEqual((config['accounts'] as {addresses: string[]}).addresses, [taker, sourceAta, destinationAta]);
    assert.deepEqual(simulation.provenance.rpcMethods, ['getGenesisHash', 'simulateTransaction']);
    assert.equal(simulation.outcome.error, null);
    assert.equal(simulation.outcome.unitsConsumed, '180000');
    assert.equal(simulation.outcome.computeUnitLimit, COMPUTE_LIMIT);
    assert.equal(simulation.effects.inputSpentRaw, INPUT_RAW.toString());
    assert.equal(simulation.effects.outputReceivedRaw, QUOTED_OUT.toString());
    assert.equal(simulation.effects.takerLamportsSpent, '5000');
    assert.equal(simulation.assessment.status, 'simulated_effects_match_reviewed_terms');
    assert.equal(simulation.assessment.userApproval, 'required');
    assert.equal(simulation.assessment.approvable, false);
    assert.equal(simulation.assessment.signingEnabled, false);
    assert.equal(simulation.assessment.broadcastEnabled, false);
    assert.equal(simulation.reconciliationDigestSha256, reconciliationDigest(reconciliation));
  });

  it('refuses a failed simulation, a stale slot and effects that miss the reviewed terms', async () => {
    for (const [options, code] of [
      [{err: {InstructionError: [3, {Custom: 6001}]}}, 'SIMULATION_TRANSACTION_FAILED'],
      [{err: 'BlockhashNotFound'}, 'SIMULATION_BLOCKHASH_EXPIRED'],
      [{slot: 1}, 'SIMULATION_OBSERVATION_STALE'],
      [{postDestination: MINIMUM_OUT - 1n}, 'SIMULATION_EFFECTS_MISMATCH'],
      [{postSource: 20_000_000n}, 'SIMULATION_EFFECTS_MISMATCH'],
      [{postSource: 15_010_001n}, 'SIMULATION_EFFECTS_MISMATCH'],
      [{postSource: 14_999_999n}, 'SIMULATION_EFFECTS_MISMATCH'],
      [{postTaker: 1_000}, 'SIMULATION_EFFECTS_MISMATCH'],
      [{unitsConsumed: COMPUTE_LIMIT + 1}, 'SIMULATION_COMPUTE_EXCEEDED'],
      [{genesis: 'EtWTRABZaYq6iMfeYKouRu166VU2xqa1wcaWoxPkrZBG'}, 'SIMULATION_WRONG_NETWORK'],
    ] as const) {
      const {base, semantics, reconciliation} = await reconciled();
      await assert.rejects(simulator(simulationFetch(options), base.clock)
        .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation}),
      (error: unknown) => error instanceof StockOrderSimulationError && error.code === code, Object.keys(options).join());
    }
  });

  it('accepts a crumb of the input left unsold by a route that trades in lots', async () => {
    for (const postSource of [15_000_060n, 15_010_000n]) {
      const {base, semantics, reconciliation} = await reconciled();
      const simulation = await simulator(simulationFetch({postSource}), base.clock)
        .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation});
      assert.equal(simulation.effects.inputSpentRaw, (INPUT_RAW - (postSource - 15_000_000n)).toString());
    }
  });

  it('refuses a trade that leaves a spender or a new close authority on the taker\'s accounts', async () => {
    const stranger = key('stranger');
    const refused = (error: unknown) => error instanceof StockOrderSimulationError && error.code === 'SIMULATION_EFFECTS_MISMATCH';
    for (const [name, options] of [
      ['source spender', {source: {delegate: stranger, delegatedAmount: 1n}}],
      ['destination spender', {destination: {delegate: stranger, delegatedAmount: 1n}}],
      ['source close authority', {source: {closeAuthority: stranger}}],
      ['destination close authority', {destination: {closeAuthority: stranger}}],
    ] as const) {
      const {base, semantics, reconciliation} = await reconciled();
      await assert.rejects(simulator(simulationFetch(options), base.clock)
        .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation}), refused, name);
    }
    // The taker as its own close authority gives nobody else anything.
    const {base, semantics, reconciliation} = await reconciled();
    await simulator(simulationFetch({source: {closeAuthority: taker}}), base.clock)
      .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation});
  });

  it('keeps an allowance the taker had already given, and refuses a larger one or another spender', async () => {
    const spender = key('earlier-spender'), stranger = key('stranger');
    const {base, semantics} = await reconciled();
    const held = {...semantics, accounts: semantics.accounts.map(account => account.address !== sourceAta ? account
      : {...account, state: {...account.state, delegate: spender as string, delegatedAmount: '100'}})} as unknown as typeof semantics;
    const reconciliation = reconcileStockOrderTerms({summary: base.draft.summary, semantics: held, now: base.clock.now});
    assert.ok(reconciliation.reviewFlags.includes('source_account_has_delegate'));
    const run = (source: SimulatedAuthorities) => simulator(simulationFetch({source}), base.clock)
      .simulate({draft: base.draft, binding: base.binding, semantics: held, reconciliation});
    await run({delegate: spender, delegatedAmount: 100n});
    await run({delegate: spender, delegatedAmount: 40n});
    await run({});
    for (const source of [{delegate: spender, delegatedAmount: 101n}, {delegate: stranger, delegatedAmount: 1n}]) {
      await assert.rejects(run(source), (error: unknown) => error instanceof StockOrderSimulationError &&
        error.code === 'SIMULATION_EFFECTS_MISMATCH');
    }
  });

  it('keeps provider failure detail out of the error', async () => {
    const {base, semantics, reconciliation} = await reconciled();
    try {
      await simulator(simulationFetch({err: {InstructionError: [3, {Custom: 6001}]}}), base.clock)
        .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation});
      assert.fail('expected a simulation failure');
    } catch (error) {
      assert.ok(error instanceof StockOrderSimulationError);
      assert.equal(error.message, 'The stock order simulation did not confirm the reviewed terms.');
      assert.deepEqual(error.failure, {kind: 'InstructionError:Custom', instructionIndex: 3, customCode: 6001});
    }
  });

  it('requires an explicit null simulation outcome even when all returned balances match', async () => {
    const {base, semantics, reconciliation} = await reconciled();
    await assert.rejects(simulator(simulationFetch({omitErr: true}), base.clock)
      .simulate({draft: base.draft, binding: base.binding, semantics, reconciliation}),
      {code: 'SIMULATION_RPC_RESPONSE_INVALID'});
  });
});

describe('composed review', () => {
  function stages(base: ReturnType<typeof prepared>, overrides: {semanticsFetchOptions?: Parameters<typeof semanticsFetch>[0];
    simulationFetchOptions?: Parameters<typeof simulationFetch>[0]} = {}) {
    return {
      lookupResolver: {resolve: async () => resolvedAccounts(base.structure)},
      lifetimeVerifier: {verify: async () => lifetimeEvidence(base.structure)},
      semanticsReader: semanticsReader(semanticsFetch(overrides.semanticsFetchOptions ?? {}), base.clock),
      simulator: simulator(simulationFetch(overrides.simulationFetchOptions ?? {}), base.clock),
      now: () => base.clock.now,
    };
  }

  it('produces one expiring reviewed intent bound to every stage', async () => {
    const base = prepared();
    const {intent, evidence} = await reviewStockOrder(base.draft, base.binding, stages(base));
    assert.equal(intent.kind, 'reviewed_stock_order_intent');
    assert.equal(intent.userId, userId);
    assert.equal(intent.taker, taker);
    assert.equal(intent.transactionMessageHash, base.draft.summary.transactionMessageHash);
    assert.equal(intent.candidateTermsHash, base.draft.summary.userApproval.candidateTermsHash);
    assert.deepEqual(intent.assessment.stagesCompleted,
      ['structure', 'lookup_tables', 'lifetime', 'semantics', 'reconciliation', 'simulation']);
    assert.equal(intent.assessment.status, 'reviewed_pending_approval');
    assert.equal(intent.assessment.signingEnabled, false);
    assert.equal(intent.assessment.broadcastEnabled, false);
    assert.equal(intent.assessment.financialOperationsEnabled, false);
    assert.equal(intent.approval.status, 'required');
    assert.equal(intent.approval.walletPossession, 'required_before_signing');
    assert.equal(intent.terms.inputAmountRaw, INPUT_RAW.toString());
    assert.equal(intent.terms.minimumOutputAmountRaw, MINIMUM_OUT.toString());
    assert.equal(intent.terms.simulatedOutputReceivedRaw, QUOTED_OUT.toString());
    assert.equal(intent.terms.stockUiMultiplier, '1');
    assert.match(intent.reviewDigestSha256, /^[0-9a-f]{64}$/);
    assert.equal(intent.evidence.semanticsSha256, evidence.semantics.provenance.digestSha256);
    assert.equal(intent.evidence.simulationSha256, evidence.simulation.provenance.digestSha256);
    assert.equal(intent.evidence.lastValidBlockHeight, '1152');
    assert.equal(evidence.lifetime.lifetime.providerLastValidBlockHeight, '1150', 'original provider assertion stays in evidence');
    // The validity window never outlives the draft's own cutoff.
    const expires = Date.parse(intent.expiresAt);
    assert.ok(expires <= Date.parse(base.draft.summary.notAfter));
    assert.ok(expires <= base.clock.now + REVIEW_VALIDITY_MS);
    assert.equal(reviewedIntentUsable(intent, base.clock.now), true);
    assert.equal(reviewedIntentUsable(intent, expires), false);
    // No raw transaction bytes are anywhere in the intent.
    const serialized = JSON.stringify(intent);
    assert.ok(!serialized.includes(wire().toString('base64')));
    assert.ok(Object.isFrozen(intent) && Object.isFrozen(evidence));
  });

  it('refuses when a stage reports a different transaction and when the draft expired', async () => {
    const base = prepared();
    const mismatched = {...stages(base), lifetimeVerifier: {verify: async () =>
      ({...lifetimeEvidence(base.structure), transactionMessageHash: '0'.repeat(64)}) as VerifiedStockOrderLifetime}};
    await assert.rejects(reviewStockOrder(base.draft, base.binding, mismatched),
      (error: unknown) => error instanceof StockOrderReviewError && error.code === 'REVIEW_EVIDENCE_MISMATCH');

    const expired = prepared();
    const expiredStages = stages(expired);
    expired.clock.now = Date.parse(expired.draft.summary.notAfter);
    await assert.rejects(reviewStockOrder(expired.draft, expired.binding, expiredStages),
      (error: unknown) => error instanceof StockOrderReviewError && error.code === 'REVIEW_EXPIRED');
  });

  it('refuses a binding that does not belong to the draft', async () => {
    const base = prepared();
    await assert.rejects(reviewStockOrder(base.draft, binding(base.draft, {verifiedTaker: poolAccount}), stages(base)),
      (error: unknown) => error instanceof StockOrderReviewError && error.code === 'REVIEW_EVIDENCE_MISMATCH');
  });

  it('stops at the failing gate instead of returning a partial review', async () => {
    const base = prepared();
    await assert.rejects(reviewStockOrder(base.draft, base.binding,
      stages(base, {simulationFetchOptions: {err: 'AccountNotFound'}})),
    (error: unknown) => error instanceof StockOrderSimulationError && error.code === 'SIMULATION_TRANSACTION_FAILED');
  });
});

describe('current Jupiter order regressions', () => {
  it('reviews V2 terms with a real-sized executable account response and rejects changed mints, output programs and excessive fees', async () => {
    const instructions = [...swapMessage().instructions];
    instructions[3] = {programAddressIndex: 6, accountIndices: [0, 1, 2, 9, 10, 7, 12, 6, 11, 6, 3],
      data: Uint8Array.from([...anchor('route_v2'), ...u64(INPUT_RAW), ...u64(QUOTED_OUT), 50, 0, 0, 0, 0, 0, ...u32(1), 0, 16, 39, 0, 1])};
    const base = prepared({message: swapMessage({instructions})});
    const values = accountValues({[KNOWN_PROGRAMS.associatedToken]:
      rpcAccount(new Uint8Array(220_000), 'BPFLoader2111111111111111111111111111111111', 1_000_000, true)});
    const semantics = await semanticsReader(semanticsFetch({values}), base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved});
    const args = {summary: base.draft.summary, semantics, now: base.clock.now};
    assert.equal(reconcileStockOrderTerms(args).swap.variant, 'route_v2');
    for (const [mutation, code] of [
      [{sourceMint: aaplxMint}, 'RECONCILIATION_MINT_MISMATCH'],
      [{destinationTokenProgram: KNOWN_PROGRAMS.token}, 'RECONCILIATION_TOKEN_PROGRAM_MISMATCH'],
      [{platformFeeBps: 300}, 'RECONCILIATION_FEE_CAP_EXCEEDED'],
    ] as const) {
      const changed = {...semantics, instructions: semantics.instructions.map(i => i.decoded.program === 'jupiter_v6'
        ? {...i, decoded: {...i.decoded, ...mutation}} : i)};
      assert.throws(() => reconcileStockOrderTerms({...args, semantics: changed}),
        (e: unknown) => e instanceof StockOrderReconciliationError && e.code === code);
    }
  });

  it('admits only a fresh canonical intermediate WSOL account closed back to its owner', async () => {
    const base = prepared();
    const semantics = await semanticsReader(semanticsFetch(), base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved});
    const wrapped = semantics.candidate.takerWrappedSolAssociatedAccount;
    const create = {...semantics.instructions[2]!, decoded: {program: 'associated_token' as const, kind: 'create_idempotent' as const,
      payer: taker, owner: taker, associatedAccount: wrapped, mint: JUPITER_QUOTE_ASSETS.SOL.mint, tokenProgram: KNOWN_PROGRAMS.token}};
    const close = {...semantics.instructions[2]!, decoded: {program: 'token' as const, kind: 'close_account' as const,
      account: wrapped, destination: taker, authority: taker}};
    const instructions = [create, ...semantics.instructions, close];
    const args = {summary: base.draft.summary, now: base.clock.now, semantics: {...semantics, instructions}};
    const report = reconcileStockOrderTerms(args);
    assert.deepEqual(report.effects.closedAccounts, [wrapped]);
    assert.equal(report.cost.rentLamportsUpperBound, '2039280');
    for (const changedInstructions of [instructions.slice(0, -1), [...instructions.slice(0, -1), {...close,
      decoded: {...close.decoded, destination: poolAccount}}], [{...create, decoded: {...create.decoded, associatedAccount: poolAccount}}, ...instructions.slice(1)]]) {
      assert.throws(() => reconcileStockOrderTerms({...args, semantics: {...semantics, instructions: changedInstructions}}),
        (e: unknown) => e instanceof StockOrderReconciliationError && e.code === 'RECONCILIATION_UNEXPECTED_MOVEMENT');
    }
    const existing = {...semantics.accounts.find(a => a.address === sourceAta)!, address: wrapped};
    assert.throws(() => reconcileStockOrderTerms({...args, semantics: {...args.semantics, accounts: [...semantics.accounts, existing]}}),
      (e: unknown) => e instanceof StockOrderReconciliationError && e.code === 'RECONCILIATION_UNEXPECTED_MOVEMENT');
  });
});


/** Appends post-simulation states for the extra accounts the simulator asked for. */
function withExtraSimulatedAccounts(fetch: typeof globalThis.fetch, extra: unknown[]): typeof globalThis.fetch {
  return (async (url: string | URL, init?: {body?: string}) => {
    const response = await fetch(url, init as RequestInit);
    const body = await response.json() as {result?: {value?: {accounts?: unknown[]}}};
    body.result?.value?.accounts?.push(...extra);
    return new Response(JSON.stringify(body), {status: 200, headers: {'content-type': 'application/json'}});
  }) as unknown as typeof globalThis.fetch;
}
const legacyTokenAccount = (mint: Address, amount: bigint, isNative: bigint | null = null, lamports = 2_039_280) =>
  rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({mint, owner: taker, amount, delegate: null,
    state: LegacyAccountState.Initialized, isNative, delegatedAmount: 0n, closeAuthority: null})), KNOWN_PROGRAMS.token, lamports);

describe('route accounts beyond the pair', () => {
  async function read() {
    const base = prepared();
    const semantics = await semanticsReader(semanticsFetch(), base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved});
    return {base, semantics};
  }
  const refusedMovement = (e: unknown) => e instanceof StockOrderReconciliationError && e.code === 'RECONCILIATION_UNEXPECTED_MOVEMENT';
  const effectsMismatch = (e: unknown) => e instanceof StockOrderSimulationError && e.code === 'SIMULATION_EFFECTS_MISMATCH';

  it('passes through another token only in the taker\'s own account, which must end unchanged', async () => {
    const {base, semantics} = await read();
    const hopMint = key('hop-mint');
    const hopAccount = await deriveAssociatedTokenAddress(taker, hopMint, 'token');
    const usdc = semantics.accounts.find(a => a.address === usdcMint)!;
    const hopMintAccount = {...usdc, address: hopMint as string, state: {...usdc.state, address: hopMint as string}};
    const create = {...semantics.instructions[2]!, decoded: {program: 'associated_token' as const, kind: 'create_idempotent' as const,
      payer: taker as string, owner: taker as string, associatedAccount: hopAccount, mint: hopMint as string, tokenProgram: KNOWN_PROGRAMS.token}};
    const withHop = {...semantics, instructions: [create, ...semantics.instructions], accounts: [...semantics.accounts, hopMintAccount]};
    const args = {summary: base.draft.summary, now: base.clock.now, semantics: withHop};
    const report = reconcileStockOrderTerms(args);
    assert.deepEqual(report.effects.intermediateAccounts, [{address: hopAccount, mint: hopMint}]);
    assert.deepEqual(report.effects.preservedAccounts, [{address: hopAccount, mint: hopMint, amountRaw: '0'}]);
    assert.equal(report.cost.rentLamportsUpperBound, '2039280');
    assert.ok(report.reviewFlags.includes('intermediate_token_account'));
    for (const change of [{payer: poolAccount}, {owner: poolAccount}, {tokenProgram: KNOWN_PROGRAMS.system}]) {
      assert.throws(() => reconcileStockOrderTerms({...args, semantics: {...withHop,
        instructions: [{...create, decoded: {...create.decoded, ...change}}, ...semantics.instructions]}}), refusedMovement);
    }
    // The hop token's mint must be observed and acceptable.
    assert.throws(() => reconcileStockOrderTerms({...args, semantics: {...withHop, accounts: semantics.accounts}}),
      (e: unknown) => e instanceof StockOrderReconciliationError && e.code === 'RECONCILIATION_MINT_STATE_INVALID');

    const simulate = (extra: unknown[], reconciliation = report, reviewed = withHop) =>
      simulator(withExtraSimulatedAccounts(simulationFetch(), extra), base.clock).simulate({
        draft: base.draft, binding: base.binding, semantics: reviewed, reconciliation});
    const simulated = await simulate([legacyTokenAccount(hopMint, 0n)]);
    assert.deepEqual(simulated.request.accountAddresses, [taker, sourceAta, destinationAta, hopAccount]);
    assert.equal(simulated.effects.preservedAccountsUnchanged, 1);
    await assert.rejects(simulate([legacyTokenAccount(hopMint, 5n)]), effectsMismatch);

    // A taker who already holds the hop token keeps exactly that balance.
    const source = semantics.accounts.find(a => a.address === sourceAta)!;
    const held = {...source, address: hopAccount, state: {...source.state, address: hopAccount, mint: hopMint as string, amount: '777'}};
    const holding = {...withHop, accounts: [...withHop.accounts, held]};
    const holdingReport = reconcileStockOrderTerms({...args, semantics: holding});
    assert.deepEqual(holdingReport.effects.preservedAccounts, [{address: hopAccount, mint: hopMint, amountRaw: '777'}]);
    assert.equal(holdingReport.cost.rentLamportsUpperBound, '0');
    await simulate([legacyTokenAccount(hopMint, 777n)], holdingReport, holding);
    for (const after of [legacyTokenAccount(hopMint, 700n), rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 0)]) {
      await assert.rejects(simulate([after], holdingReport, holding), effectsMismatch);
    }

    // An account the trade itself opens may be closed again inside it.
    await simulate([rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 0)]);
    // One the taker already had, even empty, must still be there afterwards: closing
    // it inside a route would send its rent wherever the route chose.
    const empty = {...held, state: {...held.state, amount: '0'}};
    const emptyHolding = {...withHop, accounts: [...withHop.accounts, empty]};
    const emptyReport = reconcileStockOrderTerms({...args, semantics: emptyHolding});
    await simulate([legacyTokenAccount(hopMint, 0n)], emptyReport, emptyHolding);
    await assert.rejects(simulate([rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 0)], emptyReport, emptyHolding), effectsMismatch);
    // And no route may leave a spender on it.
    const withSpender = rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({mint: hopMint, owner: taker, amount: 0n,
      delegate: poolAccount, state: LegacyAccountState.Initialized, isNative: null, delegatedAmount: 5n, closeAuthority: null})),
    KNOWN_PROGRAMS.token, 2_039_280);
    await assert.rejects(simulate([withSpender], emptyReport, emptyHolding), effectsMismatch);
  });

  it('protects a token account the taker opened moments ago, before it is finalized', async () => {
    const base = prepared();
    const recentMint = key('recent-mint');
    // Finalized state does not have the account yet; confirmed state does.
    const semantics = await semanticsReader(semanticsFetch({values: accountValues({[poolAccount]: null}),
      walletValues: accountValues({[poolAccount]: legacyTokenAccount(recentMint, 55n)})}), base.clock).read({
      draft: base.draft, binding: base.binding, structure: base.structure, resolvedAccounts: base.resolved});
    const report = reconcileStockOrderTerms({summary: base.draft.summary, semantics, now: base.clock.now});
    assert.deepEqual(report.effects.preservedAccounts, [{address: poolAccount, mint: recentMint, amountRaw: '55'}]);
    const simulate = (after: unknown) => simulator(withExtraSimulatedAccounts(simulationFetch(), [after]), base.clock).simulate({
      draft: base.draft, binding: base.binding, semantics, reconciliation: report});
    await simulate(legacyTokenAccount(recentMint, 55n));
    await assert.rejects(simulate(legacyTokenAccount(recentMint, 0n)), effectsMismatch);
  });

  it('closes the taker\'s existing wrapped SOL only back to the taker, all of it returned in simulation', async () => {
    const {base, semantics} = await read();
    const wrapped = semantics.candidate.takerWrappedSolAssociatedAccount;
    const WRAPPED = 3_000_000_000n;
    const RESERVE = 2_039_280n;
    const source = semantics.accounts.find(a => a.address === sourceAta)!;
    const existing = {...source, address: wrapped,
      observation: {...source.observation, address: wrapped, lamports: String(WRAPPED + RESERVE)},
      state: {...source.state, address: wrapped, mint: JUPITER_QUOTE_ASSETS.SOL.mint, amount: WRAPPED.toString(),
        isNative: true, nativeRentExemptReserve: RESERVE.toString(), lamports: String(WRAPPED + RESERVE)}};
    const create = {...semantics.instructions[2]!, decoded: {program: 'associated_token' as const, kind: 'create_idempotent' as const,
      payer: taker as string, owner: taker as string, associatedAccount: wrapped, mint: JUPITER_QUOTE_ASSETS.SOL.mint, tokenProgram: KNOWN_PROGRAMS.token}};
    const close = {...semantics.instructions[2]!, decoded: {program: 'token' as const, kind: 'close_account' as const,
      account: wrapped, destination: taker as string, authority: taker as string}};
    const withWrapped = {...semantics, instructions: [create, ...semantics.instructions, close], accounts: [...semantics.accounts, existing]};
    const args = {summary: base.draft.summary, now: base.clock.now, semantics: withWrapped};
    const report = reconcileStockOrderTerms(args);
    assert.deepEqual(report.effects.unwrappedWrappedSol, {address: wrapped, amountRaw: WRAPPED.toString(), lamports: String(WRAPPED + RESERVE)});
    assert.equal(report.cost.takerLamportsReturnUpperBound, String(WRAPPED + RESERVE));
    assert.equal(report.cost.rentLamportsUpperBound, '0');
    assert.deepEqual(report.effects.preservedAccounts, []);
    assert.ok(report.reviewFlags.includes('closes_existing_wrapped_sol'));
    for (const refused of [
      {...withWrapped, accounts: [...semantics.accounts, {...existing, state: {...existing.state, delegate: poolAccount as string}}]},
      {...withWrapped, accounts: [...semantics.accounts, {...existing, state: {...existing.state, closeAuthority: poolAccount as string}}]},
      {...withWrapped, instructions: [create, ...semantics.instructions, {...close, decoded: {...close.decoded, destination: poolAccount as string}}]},
      {...withWrapped, instructions: [create, ...semantics.instructions]},
      {...withWrapped, instructions: [{...create, decoded: {...create.decoded, kind: 'create' as const}}, ...semantics.instructions, close]},
    ]) {
      assert.throws(() => reconcileStockOrderTerms({...args, semantics: refused}), refusedMovement);
    }

    // Simulation reports the closed account as an empty system account; the taker
    // gets every wrapped lamport back, less at most the fee.
    const closed = rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 0);
    const returned = 40_000_000n + WRAPPED + RESERVE - 5_000n;
    const simulate = (postTaker: bigint, after: unknown) =>
      simulator(withExtraSimulatedAccounts(simulationFetch({postTaker: Number(postTaker)}), [after]), base.clock).simulate({
        draft: base.draft, binding: base.binding, semantics: withWrapped, reconciliation: report});
    const simulated = await simulate(returned, closed);
    assert.deepEqual(simulated.request.accountAddresses, [taker, sourceAta, destinationAta, wrapped]);
    assert.equal(simulated.effects.wrappedSolAccountClosed, true);
    assert.equal(simulated.effects.takerLamportsSpent, String(-(WRAPPED + RESERVE - 5_000n)));
    assert.equal(simulated.terms.takerLamportsReturnUpperBound, String(WRAPPED + RESERVE));
    // The route kept some wrapped SOL, the account stayed open, or more came back than was wrapped.
    for (const [postTaker, after] of [[returned - 1_000_000n, closed],
      [returned, legacyTokenAccount(address(JUPITER_QUOTE_ASSETS.SOL.mint), WRAPPED, RESERVE, Number(WRAPPED + RESERVE))],
      [40_000_000n + WRAPPED + RESERVE + 1n, closed]] as const) {
      await assert.rejects(simulate(postTaker, after), effectsMismatch);
    }
  });
});

describe('multi-stock composed review', () => {
  it('reviews every pinned mint with canonical account derivation and exact simulated outputs', async () => {
    for (const stock of STOCK_TRADING_ASSETS.slice(1)) {
      const stockMint = address(stock.mint);
      const stockAta = await deriveAssociatedTokenAddress(taker, stock.mint, stock.tokenProgram);
      const original = swapMessage();
      const message = {...original, staticAccounts: original.staticAccounts.map(item =>
        item === aaplxMint ? stockMint : item === destinationAta ? address(stockAta) : item)};
      const ref = estimate();
      const quote: StockEstimate = {...ref, assetId: stock.assetId, variantMint: stock.mint,
        output: {...ref.output, symbol: stock.symbol, mint: stock.mint, decimals: stock.decimals}};
      const clock = {now: Date.parse(at(3))};
      const draft = bindStockOrderDraft(payload({outputMint: stock.mint}, message), {...context(clock), expected: quote});
      const bound = binding(draft);
      const structure = inspectStockDraftStructure(draft, bound);
      const values = accountValues();
      // Each issuer's own decimals, with a scheduled scaled-UI change already in force.
      values[stockMint] = rpcAccount(Uint8Array.from(getMintEncoder().encode({
        mintAuthority: key('stock-authority'), supply: 15_376_355_897_326n, decimals: stock.decimals, isInitialized: true,
        freezeAuthority: key('stock-freeze'), extensions: [...AAPLX_EXTENSIONS, {__kind: 'ScaledUiAmountConfig',
          authority: key('scale-authority'), multiplier: 1, newMultiplier: 5, newMultiplierEffectiveTimestamp: BigInt(Math.floor(clock.now / 1000) - 60)}],
      })), KNOWN_PROGRAMS.token2022, 4_000_000);
      delete values[aaplxMint];
      delete values[destinationAta];
      values[stockAta] = rpcAccount(Uint8Array.from(getTokenEncoder().encode({
        mint: stockMint, owner: taker, amount: 0n, delegate: null, state: AccountState.Initialized,
        isNative: null, delegatedAmount: 0n, closeAuthority: null, extensions: [{__kind: 'ImmutableOwner'}],
      })), KNOWN_PROGRAMS.token2022, 2_157_600);
      const {intent} = await reviewStockOrder(draft, bound, {
        lookupResolver: {resolve: async () => resolvedAccounts(structure, message.staticAccounts)},
        lifetimeVerifier: {verify: async () => lifetimeEvidence(structure)},
        semanticsReader: semanticsReader(semanticsFetch({values}), clock),
        simulator: simulator(simulationFetch({stockMint}), clock), now: () => clock.now,
      });
      assert.equal(intent.terms.outputMint, stock.mint);
      assert.equal(intent.terms.simulatedOutputReceivedRaw, QUOTED_OUT.toString());
      assert.equal(intent.terms.stockUiMultiplier, '5');
      assert.equal(intent.approval.status, 'required');
    }
  });
});

describe('confirmed wallet state after a buy', () => {
  function sellFixture() {
    const clock = {now: Date.parse(at(3))};
    const original = swapMessage();
    const instructions = [...original.instructions];
    instructions[3] = {programAddressIndex: 6, accountIndices: [0, 1, 2, 9, 10, 7, 12, 6, 11, 6, 3],
      data: Uint8Array.from([...anchor('route_v2'), ...u64(INPUT_RAW), ...u64(QUOTED_OUT), 50, 0, 0, 0, 0, 0, ...u32(1), 0, 16, 39, 0, 1])};
    const message = {...original, instructions, staticAccounts: original.staticAccounts.map(item =>
      item === sourceAta ? address(destinationAta) : item === destinationAta ? address(sourceAta) :
      item === usdcMint ? aaplxMint : item === aaplxMint ? usdcMint :
      item === KNOWN_PROGRAMS.token ? address(KNOWN_PROGRAMS.token2022) :
      item === KNOWN_PROGRAMS.token2022 ? address(KNOWN_PROGRAMS.token) : item)};
    const ref = estimate();
    const quote: StockEstimate = {...ref, side: 'sell',
      input: {symbol: 'AAPLx', mint: aaplxMint, decimals: 8, amountRaw: INPUT_RAW.toString()},
      output: {symbol: 'USDC', mint: usdcMint, decimals: 6,
        estimatedAmountRaw: QUOTED_OUT.toString(), quotedMinimumAmountRaw: MINIMUM_OUT.toString()},
      swapFee: {...ref.swapFee, mint: aaplxMint}};
    const draft = bindStockOrderDraft(payload({inputMint: aaplxMint, outputMint: usdcMint, feeMint: aaplxMint}, message),
      {...context(clock), expected: quote});
    const bound = binding(draft), structure = inspectStockDraftStructure(draft, bound);
    const stockAccount = (amount: bigint, state = AccountState.Initialized) => rpcAccount(Uint8Array.from(getTokenEncoder().encode({
      mint: aaplxMint, owner: taker, amount, delegate: null, state, isNative: null,
      delegatedAmount: 0n, closeAuthority: null, extensions: [{__kind: 'ImmutableOwner'}],
    })), KNOWN_PROGRAMS.token2022, 2_157_600);
    // The buy has created this account at confirmed, but finalized still sees no account.
    const values = accountValues({[destinationAta]: null});
    const walletValues = accountValues({[destinationAta]: stockAccount(20_000_000n)});
    return {clock, draft, bound, structure, message, values, walletValues, stockAccount};
  }

  it('reviews an immediate sell using confirmed balances, finalized identity and a monotonic simulation slot', async () => {
    const f = sellFixture(), calls: RpcCall[] = [];
    const simulate: typeof fetch = async (_url, init) => {
      const request = JSON.parse(String(init?.body)); calls.push(request);
      if (request.method === 'getGenesisHash') return Response.json({jsonrpc: '2.0', id: request.id, result: STOCK_DRAFT_MAINNET_GENESIS});
      assert.equal(request.method, 'simulateTransaction');
      assert.equal(request.params[1].commitment, 'confirmed');
      assert.equal(request.params[1].minContextSlot, 447_100_050);
      assert.deepEqual(request.params[1].accounts.addresses, [taker, destinationAta, sourceAta]);
      return Response.json({jsonrpc: '2.0', id: request.id, result: {context: {slot: 447_100_055}, value: {
        err: null, unitsConsumed: 180_000, logs: [], accounts: [
          rpcAccount(new Uint8Array(), KNOWN_PROGRAMS.system, 39_995_000), f.stockAccount(10_000_000n),
          rpcAccount(Uint8Array.from(getLegacyTokenEncoder().encode({mint: usdcMint, owner: taker,
            amount: 25_000_000n + QUOTED_OUT, delegate: null, state: LegacyAccountState.Initialized,
            isNative: null, delegatedAmount: 0n, closeAuthority: null})), KNOWN_PROGRAMS.token, 2_039_280),
        ],
      }}});
    };
    const {intent, evidence} = await reviewStockOrder(f.draft, f.bound, {
      lookupResolver: {resolve: async () => resolvedAccounts(f.structure, f.message.staticAccounts)},
      lifetimeVerifier: {verify: async () => lifetimeEvidence(f.structure)},
      semanticsReader: semanticsReader(semanticsFetch({values: f.values, walletValues: f.walletValues,
        slot: 447_100_000, walletSlot: 447_100_050, calls}), f.clock),
      simulator: simulator(simulate, f.clock), now: () => f.clock.now,
    }, 447_100_040);
    const reads = calls.filter(call => call.method === 'getMultipleAccounts');
    assert.equal((reads[0]!.params[1] as {commitment: string}).commitment, 'finalized');
    // The taker's own accounts first, then every other small account in the transaction.
    assert.deepEqual(reads[1]!.params, [[taker, destinationAta, sourceAta, eventAuthority],
      {encoding: 'base64', commitment: 'confirmed', minContextSlot: 447_100_040}]);
    assert.equal(evidence.semantics.identityObservationSlot, '447100000');
    assert.equal(evidence.semantics.observationSlot, '447100050');
    assert.equal(evidence.lifetime.commitment, 'finalized');
    assert.equal(evidence.resolvedAccounts.commitment, 'finalized');
    assert.equal(intent.terms.side, 'sell');
    assert.equal(intent.terms.simulatedOutputReceivedRaw, QUOTED_OUT.toString());
    assert.equal(intent.assessment.signingEnabled, false);
    const staleCommitment = {...evidence.semantics, commitment: 'finalized'} as unknown as typeof evidence.semantics;
    assert.throws(() => reconcileStockOrderTerms({summary: f.draft.summary, semantics: staleCommitment, now: f.clock.now}),
      {code: 'RECONCILIATION_EVIDENCE_MISMATCH'});
    await assert.rejects(simulator(simulate, f.clock).simulate({draft: f.draft, binding: f.bound,
      semantics: staleCommitment, reconciliation: evidence.reconciliation}), {code: 'SIMULATION_EVIDENCE_MISMATCH'});
  });

  it('rejects a lagging confirmed RPC, frozen source and paused finalized mint', async () => {
    const f = sellFixture();
    const input = {draft: f.draft, binding: f.bound, structure: f.structure,
      resolvedAccounts: resolvedAccounts(f.structure, f.message.staticAccounts), minContextSlot: 447_100_040};
    await assert.rejects(semanticsReader(semanticsFetch({values: f.values, walletValues: f.walletValues,
      walletSlot: 447_100_039}), f.clock).read(input), {code: 'SEMANTICS_OBSERVATION_INCONSISTENT'});
    for (const paused of [false, true]) {
      const values = paused ? accountValues({[destinationAta]: null, [aaplxMint]:
        rpcAccount(Uint8Array.from(getMintEncoder().encode({mintAuthority: key('aaplx-authority'),
          supply: 15_376_355_897_326n, decimals: 8, isInitialized: true, freezeAuthority: key('aaplx-freeze'),
          extensions: AAPLX_EXTENSIONS.map(extension => extension.__kind === 'PausableConfig'
            ? {...extension, paused: true} : extension)})), KNOWN_PROGRAMS.token2022, 4_000_000)}) : f.values;
      const walletValues = paused ? f.walletValues : {...f.walletValues, [destinationAta]: f.stockAccount(20_000_000n, AccountState.Frozen)};
      const semantics = await semanticsReader(semanticsFetch({values, walletValues, walletSlot: 447_100_050}), f.clock).read(input);
      assert.throws(() => reconcileStockOrderTerms({summary: f.draft.summary, semantics, now: f.clock.now}),
        {code: paused ? 'RECONCILIATION_MINT_STATE_INVALID' : 'RECONCILIATION_SOURCE_ACCOUNT_STATE_INVALID'});
    }
  });
});
