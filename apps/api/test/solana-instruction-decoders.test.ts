import assert from 'node:assert/strict';
import { createHash, createPrivateKey, createPublicKey } from 'node:crypto';
import { describe, it } from 'node:test';
import { getAddressDecoder } from '@solana/kit';
import type { Address } from '@solana/kit';
import { getTransferSolInstructionDataEncoder, getCreateAccountInstructionDataEncoder,
  getAdvanceNonceAccountInstructionDataEncoder, getAllocateInstructionDataEncoder } from '@solana-program/system';
import { getSetComputeUnitLimitInstructionDataEncoder, getSetComputeUnitPriceInstructionDataEncoder,
  getRequestHeapFrameInstructionDataEncoder,
  getSetLoadedAccountsDataSizeLimitInstructionDataEncoder } from '@solana-program/compute-budget';
import { getTransferInstructionDataEncoder, getTransferCheckedInstructionDataEncoder,
  getApproveInstructionDataEncoder, getApproveCheckedInstructionDataEncoder, getRevokeInstructionDataEncoder,
  getCloseAccountInstructionDataEncoder, getSyncNativeInstructionDataEncoder,
  getInitializeAccountInstructionDataEncoder, getInitializeAccount2InstructionDataEncoder,
  getInitializeAccount3InstructionDataEncoder, getInitializeImmutableOwnerInstructionDataEncoder,
  getCreateAssociatedTokenInstructionDataEncoder, getCreateAssociatedTokenIdempotentInstructionDataEncoder,
  getMintToInstructionDataEncoder, getBurnInstructionDataEncoder, getFreezeAccountInstructionDataEncoder,
  getRecoverNestedAssociatedTokenInstructionDataEncoder } from '@solana-program/token-2022';
import { decodeInstruction, InstructionDecodeError, KNOWN_PROGRAMS } from '../src/solana-instruction-decoders.js';
import type { DecodableInstruction } from '../src/solana-instruction-decoders.js';

// Deterministic on-curve ed25519 verification keys. The seeds are derived from
// fixed strings so the test vectors never change; no signature is produced.
function key(index: number): string {
  const seed = createHash('sha256').update(`trimmy-decoder-${index}`).digest();
  const pkcs8 = Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), seed]);
  const spki = createPublicKey(createPrivateKey({key: pkcs8, format: 'der', type: 'pkcs8'}))
    .export({format: 'der', type: 'spki'});
  return getAddressDecoder().decode(Uint8Array.from(spki.subarray(spki.length - 32)));
}
const taker = key(1);
const source = key(2);
const destination = key(3);
const mint = key(4);
const outputMint = key(5);
const delegate = key(6);
const eventAuthority = key(7);
const programAuthority = key(8);
const feeAccount = key(9);
const poolAccount = key(10);
const bytes = (value: Uint8Array | ArrayLike<number>) => Uint8Array.from(value as ArrayLike<number>);
const errorIs = (code: string) => (error: unknown) =>
  error instanceof InstructionDecodeError && error.code === code &&
  error.message === 'The Solana instruction cannot be reviewed.';

function instruction(programAddress: string, accountAddresses: readonly string[], data: Uint8Array): DecodableInstruction {
  return {programAddress, accountAddresses, data};
}
function discriminator(name: string): Uint8Array {
  return Uint8Array.from(createHash('sha256').update(`global:${name}`).digest().subarray(0, 8));
}
function u32(value: number): number[] { return [value & 0xff, (value >> 8) & 0xff, (value >> 16) & 0xff, (value >>> 24) & 0xff]; }
function u64(value: bigint): number[] {
  const out: number[] = [];
  let remaining = value;
  for (let index = 0; index < 8; index += 1) { out.push(Number(remaining & 0xffn)); remaining >>= 8n; }
  return out;
}
/** Jupiter v6 route data: discriminator, optional id, route plan, then the fixed tail. */
function jupiterData(options: {shared: boolean; steps?: number; inAmount?: bigint; quotedOut?: bigint;
  slippageBps?: number; feeBps?: number; planBytes?: number[]; name?: string}): Uint8Array {
  const steps = options.steps ?? 1;
  const plan = options.planBytes ?? new Array<number>(steps * 5).fill(0);
  return bytes([
    ...discriminator(options.name ?? (options.shared ? 'shared_accounts_route' : 'route')),
    ...(options.shared ? [7] : []),
    ...u32(steps), ...plan,
    ...u64(options.inAmount ?? 10_000_000n), ...u64(options.quotedOut ?? 2_972_350n),
    (options.slippageBps ?? 50) & 0xff, ((options.slippageBps ?? 50) >> 8) & 0xff, options.feeBps ?? 0,
  ]);
}
const routeAccounts = (overrides: Partial<Record<number, string>> = {}) => {
  const list = [KNOWN_PROGRAMS.token, taker, source, destination, KNOWN_PROGRAMS.jupiterV6, outputMint,
    KNOWN_PROGRAMS.jupiterV6, eventAuthority, KNOWN_PROGRAMS.jupiterV6, poolAccount];
  for (const [index, value] of Object.entries(overrides)) list[Number(index)] = value!;
  return list;
};
const sharedAccounts = (overrides: Partial<Record<number, string>> = {}) => {
  const list = [KNOWN_PROGRAMS.token, programAuthority, taker, source, key(20), key(21), destination, mint,
    outputMint, KNOWN_PROGRAMS.jupiterV6, KNOWN_PROGRAMS.jupiterV6, eventAuthority, KNOWN_PROGRAMS.jupiterV6, poolAccount];
  for (const [index, value] of Object.entries(overrides)) list[Number(index)] = value!;
  return list;
};

describe('system program', () => {
  it('decodes a SOL transfer and a create account', () => {
    const transfer = decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker, destination],
      bytes(getTransferSolInstructionDataEncoder().encode({amount: 2_039_280n}))));
    assert.deepEqual(transfer, {program: 'system', kind: 'transfer', from: taker, to: destination, lamports: 2_039_280n});
    assert.ok(Object.isFrozen(transfer));
    const created = decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker, destination],
      bytes(getCreateAccountInstructionDataEncoder().encode({lamports: 1n, space: 165n, programAddress: KNOWN_PROGRAMS.token as Address}))));
    assert.deepEqual(created, {program: 'system', kind: 'create_account', from: taker, newAccount: destination,
      lamports: 1n, space: 165n, owner: KNOWN_PROGRAMS.token});
  });

  it('rejects nonce, allocate and wrong account counts', () => {
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker, destination, mint],
      bytes(getAdvanceNonceAccountInstructionDataEncoder().encode({})))), errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker],
      bytes(getAllocateInstructionDataEncoder().encode({space: 10n})))), errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker],
      bytes(getTransferSolInstructionDataEncoder().encode({amount: 1n})))), errorIs('UNSUPPORTED_INSTRUCTION'));
  });

  it('rejects trailing bytes, an unknown discriminator and an off-curve sender', () => {
    const valid = bytes(getTransferSolInstructionDataEncoder().encode({amount: 1n}));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker, destination],
      bytes([...valid, 0]))), errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system, [taker, destination],
      bytes([...u32(99), ...u64(1n)]))), errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system,
      [KNOWN_PROGRAMS.system, destination], valid)), errorIs('INSTRUCTION_INVALID'));
  });
});

describe('compute budget program', () => {
  it('decodes all four admitted instructions', () => {
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [],
      bytes(getSetComputeUnitLimitInstructionDataEncoder().encode({units: 300_000})))),
    {program: 'compute_budget', kind: 'set_compute_unit_limit', units: 300_000});
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [],
      bytes(getSetComputeUnitPriceInstructionDataEncoder().encode({microLamports: 1_500n})))),
    {program: 'compute_budget', kind: 'set_compute_unit_price', microLamports: 1_500n});
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [],
      bytes(getRequestHeapFrameInstructionDataEncoder().encode({bytes: 32_768})))),
    {program: 'compute_budget', kind: 'request_heap_frame', bytes: 32_768});
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [],
      bytes(getSetLoadedAccountsDataSizeLimitInstructionDataEncoder().encode({accountDataSizeLimit: 64_000})))),
    {program: 'compute_budget', kind: 'set_loaded_accounts_data_size_limit', bytes: 64_000});
  });

  it('rejects the deprecated request, unknown discriminators and any account', () => {
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [], bytes([0, ...u32(1), ...u32(1)]))),
      errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [], bytes([9, 1]))),
      errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.computeBudget, [taker],
      bytes(getSetComputeUnitLimitInstructionDataEncoder().encode({units: 1})))), errorIs('INSTRUCTION_INVALID'));
  });
});

describe('token and token-2022 programs', () => {
  for (const [name, program] of [['token', KNOWN_PROGRAMS.token], ['token_2022', KNOWN_PROGRAMS.token2022]] as const) {
    it(`decodes the admitted ${name} instructions`, () => {
      assert.deepEqual(decodeInstruction(instruction(program, [source, destination, taker],
        bytes(getTransferInstructionDataEncoder().encode({amount: 10n})))),
      {program: name, kind: 'transfer', source, destination, authority: taker, amount: 10n, checked: false,
        mint: null, decimals: null, extraAccounts: []});
      assert.deepEqual(decodeInstruction(instruction(program, [source, mint, destination, taker],
        bytes(getTransferCheckedInstructionDataEncoder().encode({amount: 10n, decimals: 6})))),
      {program: name, kind: 'transfer', source, destination, authority: taker, amount: 10n, checked: true,
        mint, decimals: 6, extraAccounts: []});
      assert.deepEqual(decodeInstruction(instruction(program, [source, delegate, taker],
        bytes(getApproveInstructionDataEncoder().encode({amount: 5n})))),
      {program: name, kind: 'approve', source, delegate, authority: taker, amount: 5n, checked: false, mint: null, decimals: null});
      assert.deepEqual(decodeInstruction(instruction(program, [source, mint, delegate, taker],
        bytes(getApproveCheckedInstructionDataEncoder().encode({amount: 5n, decimals: 8})))),
      {program: name, kind: 'approve', source, delegate, authority: taker, amount: 5n, checked: true, mint, decimals: 8});
      assert.deepEqual(decodeInstruction(instruction(program, [source, taker],
        bytes(getRevokeInstructionDataEncoder().encode({})))), {program: name, kind: 'revoke', source, authority: taker});
      assert.deepEqual(decodeInstruction(instruction(program, [source, destination, taker],
        bytes(getCloseAccountInstructionDataEncoder().encode({})))),
      {program: name, kind: 'close_account', account: source, destination, authority: taker});
      assert.deepEqual(decodeInstruction(instruction(program, [source],
        bytes(getSyncNativeInstructionDataEncoder().encode({})))), {program: name, kind: 'sync_native', account: source});
      assert.deepEqual(decodeInstruction(instruction(program, [source, mint, taker, key(30)],
        bytes(getInitializeAccountInstructionDataEncoder().encode({})))),
      {program: name, kind: 'initialize_account', variant: 1, account: source, mint, owner: taker});
      assert.deepEqual(decodeInstruction(instruction(program, [source, mint, key(30)],
        bytes(getInitializeAccount2InstructionDataEncoder().encode({owner: taker as Address})))),
      {program: name, kind: 'initialize_account', variant: 2, account: source, mint, owner: taker});
      assert.deepEqual(decodeInstruction(instruction(program, [source, mint],
        bytes(getInitializeAccount3InstructionDataEncoder().encode({owner: taker as Address})))),
      {program: name, kind: 'initialize_account', variant: 3, account: source, mint, owner: taker});
      assert.deepEqual(decodeInstruction(instruction(program, [source],
        bytes(getInitializeImmutableOwnerInstructionDataEncoder().encode({})))),
      {program: name, kind: 'initialize_immutable_owner', account: source});
    });

    it(`rejects minting, burning, freezing and multisig on ${name}`, () => {
      assert.throws(() => decodeInstruction(instruction(program, [mint, destination, taker],
        bytes(getMintToInstructionDataEncoder().encode({amount: 1n})))), errorIs('UNSUPPORTED_INSTRUCTION'));
      assert.throws(() => decodeInstruction(instruction(program, [source, mint, taker],
        bytes(getBurnInstructionDataEncoder().encode({amount: 1n})))), errorIs('UNSUPPORTED_INSTRUCTION'));
      assert.throws(() => decodeInstruction(instruction(program, [source, mint, taker],
        bytes(getFreezeAccountInstructionDataEncoder().encode({})))), errorIs('UNSUPPORTED_INSTRUCTION'));
      assert.throws(() => decodeInstruction(instruction(program, [source, destination, taker, key(31), key(32)],
        bytes(getTransferInstructionDataEncoder().encode({amount: 1n})))), errorIs('UNSUPPORTED_INSTRUCTION'));
      assert.throws(() => decodeInstruction(instruction(program, [source, taker, key(31)],
        bytes(getRevokeInstructionDataEncoder().encode({})))), errorIs('UNSUPPORTED_INSTRUCTION'));
      assert.throws(() => decodeInstruction(instruction(program, [source, destination, taker],
        bytes([...getTransferInstructionDataEncoder().encode({amount: 1n}), 7]))), errorIs('INSTRUCTION_INVALID'));
    });
  }

  it('keeps transfer-hook accounts on token-2022 and refuses them on the legacy program', () => {
    const data = bytes(getTransferCheckedInstructionDataEncoder().encode({amount: 1n, decimals: 8}));
    const hookAccounts = [source, mint, destination, taker, key(40), key(41)];
    const decoded = decodeInstruction(instruction(KNOWN_PROGRAMS.token2022, hookAccounts, data));
    assert.equal(decoded.kind, 'transfer');
    assert.deepEqual(decoded.program === 'token_2022' && decoded.kind === 'transfer' ? decoded.extraAccounts : null,
      [key(40), key(41)]);
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.token, hookAccounts, data)),
      errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.token2022, [source, mint, destination], data)),
      errorIs('UNSUPPORTED_INSTRUCTION'));
  });
});

describe('associated token program', () => {
  it('decodes create and create idempotent', () => {
    const list = [taker, source, taker, mint, KNOWN_PROGRAMS.system, KNOWN_PROGRAMS.token];
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.associatedToken, list,
      bytes(getCreateAssociatedTokenInstructionDataEncoder().encode({})))),
    {program: 'associated_token', kind: 'create', payer: taker, associatedAccount: source, owner: taker, mint,
      tokenProgram: KNOWN_PROGRAMS.token});
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.associatedToken,
      [taker, source, taker, mint, KNOWN_PROGRAMS.system, KNOWN_PROGRAMS.token2022],
      bytes(getCreateAssociatedTokenIdempotentInstructionDataEncoder().encode({})))),
    {program: 'associated_token', kind: 'create_idempotent', payer: taker, associatedAccount: source, owner: taker,
      mint, tokenProgram: KNOWN_PROGRAMS.token2022});
  });

  it('rejects recover nested, a wrong system or token program slot and wrong account counts', () => {
    const list = [taker, source, taker, mint, KNOWN_PROGRAMS.system, KNOWN_PROGRAMS.token];
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.associatedToken, list,
      bytes(getRecoverNestedAssociatedTokenInstructionDataEncoder().encode({})))), errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.associatedToken,
      [taker, source, taker, mint, KNOWN_PROGRAMS.token, KNOWN_PROGRAMS.token],
      bytes(getCreateAssociatedTokenInstructionDataEncoder().encode({})))), errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.associatedToken,
      [taker, source, taker, mint, KNOWN_PROGRAMS.system, poolAccount],
      bytes(getCreateAssociatedTokenInstructionDataEncoder().encode({})))), errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.associatedToken, list.slice(0, 5),
      bytes(getCreateAssociatedTokenInstructionDataEncoder().encode({})))), errorIs('UNSUPPORTED_INSTRUCTION'));
  });
});

describe('jupiter v6 swap', () => {
  it('refuses route and shared accounts route, whose amounts follow a variable-length plan', () => {
    // A plan the old decoder skipped over, then benign amounts appended as the
    // "tail": the program reads the real amounts from the front and ignores the rest.
    const decoy = [...u64(10_000_000n), ...u64(2_972_350n), 50, 0, 0];
    for (const [accounts, shared] of [[routeAccounts(), false], [sharedAccounts({9: feeAccount}), true]] as const) {
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, accounts,
        jupiterData({shared, steps: 2}))), errorIs('UNSUPPORTED_INSTRUCTION'));
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, accounts,
        bytes([...jupiterData({shared, inAmount: 1n, quotedOut: 1n, slippageBps: 10_000, feeBps: 255}), ...decoy]))),
      errorIs('UNSUPPORTED_INSTRUCTION'));
    }
  });

  it('rejects every other jupiter entry point', () => {
    for (const name of ['exact_out_route', 'shared_accounts_exact_out_route', 'route_with_token_ledger',
      'shared_accounts_route_with_token_ledger', 'claim', 'set_token_ledger']) {
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, routeAccounts(),
        jupiterData({shared: false, name}))), errorIs('UNSUPPORTED_INSTRUCTION'), name);
    }
  });

  it('rejects data too short to name an entry point', () => {
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, routeAccounts(), bytes([1, 2, 3]))),
      errorIs('INSTRUCTION_INVALID'));
  });
});

describe('memo and unknown programs', () => {
  it('reports only the memo length', () => {
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.memo, [taker],
      bytes(Buffer.from('trimmy review', 'utf8')))), {program: 'memo', kind: 'memo', byteLength: 13});
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.memo, [], new Uint8Array())),
      errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.memo, [], new Uint8Array(567))),
      errorIs('INSTRUCTION_INVALID'));
  });

  it('refuses an unknown program and malformed input', () => {
    assert.throws(() => decodeInstruction(instruction(poolAccount, [], new Uint8Array([1]))),
      errorIs('UNSUPPORTED_PROGRAM'));
    assert.throws(() => decodeInstruction(instruction('not-an-address', [], new Uint8Array([1]))),
      errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.system, ['nope', destination],
      bytes(getTransferSolInstructionDataEncoder().encode({amount: 1n})))), errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction({programAddress: KNOWN_PROGRAMS.system, accountAddresses: [taker, destination],
      data: 'AQID' as unknown as Uint8Array}), errorIs('INSTRUCTION_INVALID'));
    assert.throws(() => decodeInstruction(null as unknown as DecodableInstruction), errorIs('INSTRUCTION_INVALID'));
  });

  it('never puts instruction bytes or addresses in the error message', () => {
    try {
      decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, routeAccounts(), jupiterData({shared: false, name: 'claim'})));
      assert.fail('expected a decode error');
    } catch (error) {
      assert.ok(error instanceof InstructionDecodeError);
      assert.equal(error.message, 'The Solana instruction cannot be reviewed.');
      assert.ok(!error.message.includes(taker) && !/[0-9a-f]{16}/.test(error.message));
    }
  });
});

// Captured unsigned mainnet /order instruction data, with deterministic test accounts.
// No wallet secrets, signatures or executable transaction are part of this vector.
describe('Jupiter route_v2', () => {
  const data = Buffer.from('bb64facc31c4af1440420f0000000000e78404000000000032000a000000020000008d00102700012810270102', 'hex');
  const list = [taker, source, destination, mint, outputMint, KNOWN_PROGRAMS.token,
    KNOWN_PROGRAMS.token2022, KNOWN_PROGRAMS.jupiterV6,
    'D8cy77BBepLMngZx6ZukaTff5hCt1HrWyKk3Hnd9oitf', KNOWN_PROGRAMS.jupiterV6, feeAccount, poolAccount];
  it('reads the V2 header and fee recipient without interpreting the plan as the old trailing amounts', () => {
    const decoded = decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, list, data));
    assert.equal(decoded.program, 'jupiter_v6');
    if (decoded.program !== 'jupiter_v6') return;
    assert.equal(decoded.kind, 'route_v2');
    assert.equal(decoded.inAmount, 1_000_000n);
    assert.equal(decoded.quotedOutAmount, 296167n);
    assert.equal(decoded.slippageBps, 50);
    assert.equal(decoded.platformFeeBps, 10);
    assert.equal(decoded.platformFeeAccount, feeAccount);
    assert.equal(decoded.sourceMint, mint);
    assert.equal(decoded.destinationTokenProgram, KNOWN_PROGRAMS.token2022);
    assert.equal(decoded.routePlanStepCount, 2);
    assert.deepEqual(decoded.routeAccounts, [poolAccount]);
  });
  it('rejects truncated plans, redirected output, positive-slippage fees and malformed program slots', () => {
    for (const truncated of [data.subarray(0, 30), data.subarray(0, 38)]) {
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, list, truncated)), errorIs('INSTRUCTION_INVALID'));
    }
    for (const index of [7, 8, 9]) {
      const changed = [...list]; changed[index] = poolAccount;
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, changed, data)), errorIs('INSTRUCTION_INVALID'));
    }
    const positiveFee = Buffer.from(data); positiveFee.writeUInt16LE(1, 28);
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, list, positiveFee)), errorIs('UNSUPPORTED_INSTRUCTION'));
    // An off-curve authority cannot hold a wallet signature; a fee needs a real recipient.
    const offCurve = [...list]; offCurve[0] = KNOWN_PROGRAMS.system;
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, offCurve, data)), errorIs('INSTRUCTION_INVALID'));
    const feeToProgram = [...list]; feeToProgram[10] = KNOWN_PROGRAMS.jupiterV6;
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, feeToProgram, data)), errorIs('INSTRUCTION_INVALID'));
    for (const options of [{at: 8, value: 0n}, {at: 16, value: 0n}]) {
      const zero = Buffer.from(data); zero.writeBigUInt64LE(options.value, options.at);
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, list, zero)), errorIs('INSTRUCTION_INVALID'));
    }
  });
  it('preserves the widened fee value and handles no platform fee without consuming a route account', () => {
    const largeFee = Buffer.from(data); largeFee.writeUInt16LE(300, 26);
    const decoded = decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, list, largeFee));
    assert.equal(decoded.program === 'jupiter_v6' && decoded.platformFeeBps, 300);
    const noFee = Buffer.from(data); noFee.writeUInt16LE(0, 26);
    const result = decodeInstruction(instruction(KNOWN_PROGRAMS.jupiterV6, [...list.slice(0, 10), poolAccount], noFee));
    assert.equal(result.program === 'jupiter_v6' && result.platformFeeAccount, null);
  });
});

describe('JupiterZ order engine fill', () => {
  const maker = key(20);
  const makerInput = key(21);
  const makerOutput = key(22);
  const usdc = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';
  // Argument bytes from a live unsigned sell order (27 Sept 2026): 10,000,000 in,
  // 2,240,706 out, expiry 1790493954, fee 10 bps and three reserved zero bytes.
  const liveArgs = Buffer.from('8096980000000000c23022000000000002c5b86a000000000a00000000', 'hex');
  const fillData = (args: Uint8Array = liveArgs) => bytes([...discriminator('fill'), ...args]);
  const fillAccounts = (overrides: Partial<Record<number, string>> = {}) => [taker, maker, source, makerInput, destination,
    makerOutput, mint, KNOWN_PROGRAMS.token2022, usdc, KNOWN_PROGRAMS.token, KNOWN_PROGRAMS.system]
    .map((value, index) => overrides[index] ?? value);

  it('decodes the live layout: exact amounts, expiry, fee and every account role', () => {
    assert.deepEqual(Buffer.from(discriminator('fill')).toString('hex'), 'a860b7a35c0a28a0');
    const decoded = decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), fillData()));
    assert.deepEqual(decoded, {program: 'order_engine', kind: 'fill', taker, maker,
      takerInputTokenAccount: source, makerInputTokenAccount: makerInput, takerOutputTokenAccount: destination,
      makerOutputTokenAccount: makerOutput, inputMint: mint, inputTokenProgram: KNOWN_PROGRAMS.token2022, outputMint: usdc,
      outputTokenProgram: KNOWN_PROGRAMS.token, inputAmount: 10_000_000n, outputAmount: 2_240_706n, expireAt: 1_790_493_954n,
      feeBps: 10, referralFeeBps: 0});
    assert.ok(Object.isFrozen(decoded));
  });

  it('refuses unknown entry points, other layouts and set reserved bytes', () => {
    const other = bytes([...discriminator('cancel'), ...liveArgs]);
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), other)), errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), fillData(liveArgs.subarray(0, 24)))),
      errorIs('UNSUPPORTED_INSTRUCTION'));
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), bytes([...fillData(), 0]))),
      errorIs('UNSUPPORTED_INSTRUCTION'));
    // The referral side: only 0, or 2 together with a rate.
    for (const [side, rate] of [[1, 0], [2, 0], [1, 50], [3, 50]] as const) {
      const args = Buffer.from(liveArgs); args[26] = side; args[27] = rate;
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), fillData(args))),
        errorIs('UNSUPPORTED_INSTRUCTION'));
    }
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), bytes([1, 2]))), errorIs('INSTRUCTION_INVALID'));
  });

  it('reads the referral fee of live orders: side 0 off the input, side 2 off the output', () => {
    // Argument bytes of live unsigned GOOGLon orders with a 50 bps referral fee, 2026-12-22.
    for (const [args, inputAmount, outputAmount] of [
      ['98e94b00000000007060070100000000e5792a6b000000000000003200', 4_975_000n, 17_260_656n],
      ['80f0fa02000000007b68db0000000000e6792a6b000000000000023200', 50_000_000n, 14_379_131n],
    ] as const) {
      const decoded = decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), fillData(Buffer.from(args, 'hex'))));
      assert.ok(decoded.program === 'order_engine');
      assert.deepEqual([decoded.inputAmount, decoded.outputAmount, decoded.feeBps, decoded.referralFeeBps], [inputAmount, outputAmount, 0, 50]);
    }
  });

  it('refuses zero amounts, a negative or zero expiry, an oversized fee and malformed accounts', () => {
    const variant = (offset: number, value: number[]) => { const args = Buffer.from(liveArgs); Buffer.from(value).copy(args, offset); return args; };
    for (const args of [variant(0, u64(0n)), variant(8, u64(0n)), variant(16, u64(0n)), variant(16, [0, 0, 0, 0, 0, 0, 0, 0x80]),
      variant(24, [0x11, 0x27])]) {
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts(), fillData(args))), errorIs('INSTRUCTION_INVALID'));
    }
    for (const accounts of [fillAccounts({10: KNOWN_PROGRAMS.token}), fillAccounts({7: KNOWN_PROGRAMS.system}),
      fillAccounts({9: poolAccount}), fillAccounts({1: taker}), fillAccounts({3: source}), fillAccounts({8: mint}),
      fillAccounts({0: 'D8cy77BBepLMngZx6ZukaTff5hCt1HrWyKk3Hnd9oitf'})]) {
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, accounts, fillData())), errorIs('INSTRUCTION_INVALID'));
    }
    assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.orderEngine, fillAccounts().slice(0, 10), fillData())),
      errorIs('UNSUPPORTED_INSTRUCTION'));
  });
});

// Layouts of live unsigned Ondo orders, 2026-12-22: a market maker borrows USDC,
// mints or redeems the shares with Ondo's attestation, and repays.
describe('market-maker funding steps', () => {
  const flash = (name: string, amount = 5_000_000n) => bytes([...discriminator(name), ...u64(amount)]);
  const flashAccounts = [taker, ...Array.from({length: 13}, (_, index) => key(100 + index))];
  const attested = (name: string, amount = 17_328_158n) => bytes([...discriminator(name), ...new Uint8Array(16).fill(7),
    ...u64(288_259_134_274n), ...u64(amount), ...u64(1_797_945_045n)]);
  const ondoAccounts = [taker, ...Array.from({length: 23}, (_, index) => key(200 + index)), KNOWN_PROGRAMS.ondoGlobalMarkets];
  const signature = () => { const data = new Uint8Array(129); data[0] = 1; return data; };

  it('decodes the borrow and payback discriminators seen on mainnet', () => {
    assert.equal(Buffer.from(discriminator('flashloan_borrow')).toString('hex'), '67134e18f009873f');
    assert.equal(Buffer.from(discriminator('flashloan_payback')).toString('hex'), 'd52f998954f35ee8');
    for (const [name, kind] of [['flashloan_borrow', 'borrow'], ['flashloan_payback', 'payback']] as const) {
      assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.flashLoan, flashAccounts, flash(name))),
        {program: 'flash_loan', kind, borrower: taker, borrowerTokenAccount: key(101), mint: key(102), amount: 5_000_000n});
    }
  });

  it('decodes the attested mint and redemption, and one signature check', () => {
    assert.equal(Buffer.from(discriminator('mint_with_usdc')).toString('hex'), '801c85ad478eb9ce');
    assert.equal(Buffer.from(discriminator('redeem_for_usdc')).toString('hex'), '9609d7dcff9d4a4e');
    for (const kind of ['mint_with_usdc', 'redeem_for_usdc'] as const) {
      assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.ondoGlobalMarkets, ondoAccounts, attested(kind))),
        {program: 'ondo_global_markets', kind, user: taker, mint: key(200), userTokenAccount: key(205), amount: 17_328_158n});
    }
    assert.deepEqual(decodeInstruction(instruction(KNOWN_PROGRAMS.keccakSecp256k, [], signature())),
      {program: 'keccak_secp256k', kind: 'verify_signature'});
  });

  it('refuses every other entry point, layout and account list', () => {
    for (const name of ['mint_gm', 'mint_with_usdon', 'retrieve_tokens', 'grant_role']) {
      assert.throws(() => decodeInstruction(instruction(KNOWN_PROGRAMS.ondoGlobalMarkets, ondoAccounts, attested(name))), errorIs('UNSUPPORTED_INSTRUCTION'), name);
    }
    for (const [program, list, data, code] of [
      [KNOWN_PROGRAMS.flashLoan, flashAccounts, flash('operate'), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.flashLoan, flashAccounts, bytes([...flash('flashloan_borrow'), 0]), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.flashLoan, flashAccounts.slice(1), flash('flashloan_borrow'), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.flashLoan, flashAccounts, flash('flashloan_borrow', 0n), 'INSTRUCTION_INVALID'],
      [KNOWN_PROGRAMS.ondoGlobalMarkets, ondoAccounts, bytes([...attested('mint_with_usdc'), 0]), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.ondoGlobalMarkets, [...ondoAccounts, key(300)], attested('mint_with_usdc'), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.ondoGlobalMarkets, ondoAccounts, attested('mint_with_usdc', 0n), 'INSTRUCTION_INVALID'],
      [KNOWN_PROGRAMS.ondoGlobalMarkets, [...ondoAccounts.slice(0, 24), key(300)], attested('mint_with_usdc'), 'INSTRUCTION_INVALID'],
      [KNOWN_PROGRAMS.keccakSecp256k, [taker], signature(), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.keccakSecp256k, [], new Uint8Array(129).fill(2), 'UNSUPPORTED_INSTRUCTION'],
      [KNOWN_PROGRAMS.keccakSecp256k, [], signature().subarray(1), 'UNSUPPORTED_INSTRUCTION'],
    ] as const) {
      assert.throws(() => decodeInstruction(instruction(program, list, data)), errorIs(code));
    }
  });
});
