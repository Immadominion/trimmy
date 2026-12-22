/** Test fixtures only: hand-built unsigned orders with deterministic addresses, no RPC or funds.
 * The shapes follow real Jupiter orders (route_v2 through lookup tables, and the order
 * engine's fill with a market maker). The same file drives the web and phone tests, so
 * both clients accept and refuse exactly the same transactions. */
import {address, getAddressEncoder, getProgramDerivedAddress} from '@solana/kit';
import {writeFile} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';

export const WALLET = 'FVen3X669xLzsi6N2V91DoiyzHzg1uAgqiT8jZ9nS96Z';
export const MAKER = '9WzDXwBbmkg8ZTbNMqUxvQRAyrZzDsGYdLVL9zYtAWWM';
export const STOCK = 'GbfDNU3Mx1nHrGdDqWhk3kqVtbzbx9frxMV8Srb6vEtd';
export const NOW_SECONDS = 1_800_000_000;
const USDC = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';
const WSOL = 'So11111111111111111111111111111111111111112';
const SYSTEM = '11111111111111111111111111111111';
const COMPUTE = 'ComputeBudget111111111111111111111111111111';
const ATA = 'ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL';
const TOKEN = 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA';
const TOKEN2022 = 'TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb';
const JUPITER = 'JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4';
const ENGINE = '61DFfeTKM7trxYcPQCM78bJ794ddZprZpAwAnLiwTpYH';
const FLASH = 'jupgfSgfuAXv4B6R2Uxu85Z1qdzgju79s6MfZekN6XS';
const KECCAK = 'KeccakSecp256k11111111111111111111111111111';
const ONDO = 'XzTT4XB8m7sLD2xi6snefSasaswsKCxx5Tifjondogm';
const MEMO = 'MemoSq4gqABAXKb96qnH8TysNcWxMyWCqXgDLGmfcHr';
// Stand-ins for accounts the wallet does not own: a fee account, pools, a stranger.
const FEE_ACCOUNT = 'SysvarRent111111111111111111111111111111111';
const POOL = 'SysvarC1ock11111111111111111111111111111111';
const STRANGER = 'Vote111111111111111111111111111111111111111';
const STRANGER_ACCOUNT = 'Stake11111111111111111111111111111111111111';
const TABLE = 'SysvarS1otHashes111111111111111111111111111';
const UNKNOWN_PROGRAM = 'SysvarStakeHistory1111111111111111111111111';
const BLOCK = '5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d';
const ROUTE_V2 = [0xbb, 0x64, 0xfa, 0xcc, 0x31, 0xc4, 0xaf, 0x14];
const FILL = [0xa8, 0x60, 0xb7, 0xa3, 0x5c, 0x0a, 0x28, 0xa0];

const encoder = getAddressEncoder();
const raw = key => Buffer.from(encoder.encode(address(key)));
async function ata(owner, mint, program) {
  return (await getProgramDerivedAddress({programAddress: address(ATA), seeds: [raw(owner), raw(program), raw(mint)]}))[0];
}
const u16 = value => { const b = Buffer.alloc(2); b.writeUInt16LE(value); return [...b]; };
const u32 = value => { const b = Buffer.alloc(4); b.writeUInt32LE(value); return [...b]; };
const u64 = value => { const b = Buffer.alloc(8); b.writeBigUInt64LE(BigInt(value)); return [...b]; };
function compact(value) {
  const out = [];
  for (;;) { const byte = value & 0x7f; value >>= 7; if (value === 0) { out.push(byte); return out; } out.push(byte | 0x80); }
}
/** `L(n)` names the n-th account loaded through the lookup table (writable ones first). */
const L = index => ({loaded: index});

/** Compiles a version 0 message by hand so every index is exactly what the case says. */
function compile({signers, writable = [], readonly = [], instructions, loadedWritable = 6, loadedReadonly = 8, readonlySigners = 0, version = 0}) {
  const keys = [...signers, ...writable, ...readonly];
  const index = entry => {
    if (typeof entry === 'object') return keys.length + entry.loaded;
    const found = keys.indexOf(entry);
    if (found < 0) throw new Error(`account not in the message: ${entry}`);
    return found;
  };
  const body = [];
  for (const ix of instructions) {
    const accounts = ix.accounts.map(index);
    body.push(index(ix.program), ...compact(accounts.length), ...accounts, ...compact(ix.data.length), ...ix.data);
  }
  const lookups = loadedWritable + loadedReadonly === 0 ? [0] : [1, ...raw(TABLE),
    ...compact(loadedWritable), ...Array.from({length: loadedWritable}, (_, i) => i),
    ...compact(loadedReadonly), ...Array.from({length: loadedReadonly}, (_, i) => loadedWritable + i)];
  const message = Buffer.from([...(version === 0 ? [0x80] : []), signers.length, readonlySigners, readonly.length,
    ...compact(keys.length), ...keys.flatMap(key => [...raw(key)]), ...raw(BLOCK),
    ...compact(instructions.length), ...body, ...(version === 0 ? lookups : [])]);
  return Buffer.concat([Buffer.from(compact(signers.length)), Buffer.alloc(64 * signers.length), message]);
}

const budget = (units = 120_000, price = 5_000n) => [
  {program: COMPUTE, accounts: [], data: [2, ...u32(units)]}, {program: COMPUTE, accounts: [], data: [3, ...u64(price)]}];
const open = (account, {payer = WALLET, owner = WALLET, mint = L(9), system = L(10), tokenProgram = L(11), data = [1]} = {}) =>
  ({program: ATA, accounts: [payer, account, owner, mint, system, tokenProgram], data});
const route = ({authority = WALLET, source, destination, inAmount, quoted, slippage = 50, fee = 50, positive = 0,
  alternate = JUPITER, feeAccount = FEE_ACCOUNT, discriminator = ROUTE_V2, extra = [POOL, L(0), L(1), WALLET, L(2)]}) =>
  ({program: JUPITER, accounts: [authority, source, destination, L(6), L(7), L(12), L(13), alternate, L(8), JUPITER,
    ...(fee > 0 ? [feeAccount] : []), ...extra],
  data: [...discriminator, ...u64(inAmount), ...u64(quoted), ...u16(slippage), ...u16(fee), ...u16(positive), ...u32(1), 0, 16, 39, 0, 1]});
const fill = ({taker = WALLET, maker = MAKER, source, destination, inAmount, outAmount, expires = NOW_SECONDS + 60, feeBps = 0, side = 0, referral = 50,
  makerInput = POOL, makerOutput = STRANGER_ACCOUNT}) =>
  ({program: ENGINE, accounts: [taker, maker, source, makerInput, destination, makerOutput, L(6), TOKEN, L(7), L(11), L(10)],
    data: [...FILL, ...u64(inAmount), ...u64(outAmount), ...u64(expires), ...u16(feeBps), side, ...u16(referral)]});
const feeTransfer = (source, amount, {authority = WALLET, destination = FEE_ACCOUNT, decimals = 6, mint = L(6)} = {}) =>
  ({program: TOKEN, accounts: [source, mint, destination, authority], data: [12, ...u64(amount), decimals]});
const close = (account, {destination = WALLET, authority = WALLET, program = TOKEN} = {}) =>
  ({program, accounts: [account, destination, authority], data: [9]});

export async function cases() {
  const usdc = await ata(WALLET, USDC, TOKEN), stock = await ata(WALLET, STOCK, TOKEN2022), classicStock = await ata(WALLET, STOCK, TOKEN);
  const wsol = await ata(WALLET, WSOL, TOKEN), otherToken = await ata(WALLET, UNKNOWN_PROGRAM, TOKEN2022);
  const strangerStock = await ata(STRANGER, STOCK, TOKEN2022);
  const TYPED = 5_000_000n, QUOTED = 2_000_000n, MINIMUM = QUOTED - QUOTED * 50n / 10_000n;
  const intent = (side, extra = {}) => ({wallet: WALLET, side, route: 'aggregator',
    inputMint: side === 'buy' ? USDC : STOCK, outputMint: side === 'buy' ? STOCK : USDC,
    inputAmountRaw: String(TYPED), minimumOutputAmountRaw: String(MINIMUM), ...extra});
  const values = [];
  const add = (name, accepted, intentValue, wire) =>
    values.push({name, accepted, nowSeconds: NOW_SECONDS, intent: intentValue, transaction: wire.toString('base64')});

  // Aggregator orders: the wallet is the only signer and pays the fee.
  const aggregator = (instructions, more = {}) => compile({signers: [WALLET],
    writable: [usdc, stock, classicStock, wsol, otherToken, FEE_ACCOUNT, POOL, STRANGER_ACCOUNT, strangerStock],
    readonly: [COMPUTE, ATA, JUPITER, TOKEN, TOKEN2022, SYSTEM, MEMO, STRANGER, UNKNOWN_PROGRAM], instructions, ...more});
  const buyRoute = (change = {}) => route({source: usdc, destination: stock, inAmount: TYPED, quoted: QUOTED, ...change});
  const buy = (change = {}) => [...budget(), open(stock), buyRoute(change)];
  add('buy', true, intent('buy'), aggregator(buy()));
  add('buy/account-exists', true, intent('buy'), aggregator([...budget(), buyRoute()]));
  add('buy/through-sol', true, intent('buy'), aggregator([...budget(), open(wsol), open(stock), buyRoute(), close(wsol)]));
  add('buy/hop-account', true, intent('buy'), aggregator([...budget(), open(otherToken), open(stock), buyRoute()]));
  add('buy/no-platform-fee', true, intent('buy'), aggregator(buy({fee: 0})));
  add('buy/classic-token', true, intent('buy'), aggregator([...budget(), open(classicStock), buyRoute({destination: classicStock})]));
  add('buy/memo', true, intent('buy'), aggregator([...buy(), {program: MEMO, accounts: [], data: [104, 105]}]));
  add('sell', true, intent('sell'), aggregator([...budget(), route({source: stock, destination: usdc, inAmount: TYPED, quoted: QUOTED})]));

  // What a hostile transaction would try, each on top of an otherwise genuine buy.
  const hostile = {
    'sol-transfer': [...buy(), {program: SYSTEM, accounts: [WALLET, STRANGER_ACCOUNT], data: [2, 0, 0, 0, ...u64(9_000_000)]}],
    'nonce': [{program: SYSTEM, accounts: [POOL, STRANGER, WALLET], data: [4, 0, 0, 0]}, ...buy()],
    'token-transfer': [...buy(), {program: TOKEN, accounts: [usdc, STRANGER_ACCOUNT, WALLET], data: [3, ...u64(4_000_000)]}],
    'fee-transfer-on-aggregator': [...buy(), feeTransfer(usdc, 25_000)],
    'stock-transfer': [...buy(), {program: TOKEN2022, accounts: [stock, L(7), strangerStock, WALLET], data: [12, ...u64(1), 8]}],
    'approve': [...buy(), {program: TOKEN, accounts: [usdc, STRANGER, WALLET], data: [4, ...u64(18_446_744_073_709_551_615n)]}],
    'set-authority': [...buy(), {program: TOKEN, accounts: [usdc, WALLET], data: [6, 2, 1, ...raw(STRANGER)]}],
    'close-to-stranger': [...buy(), close(wsol, {destination: STRANGER_ACCOUNT})],
    'close-other-account': [...buy(), close(usdc)],
    'close-token-2022': [...buy(), close(stock, {program: TOKEN2022})],
    'unknown-program': [...buy(), {program: UNKNOWN_PROGRAM, accounts: [WALLET, usdc], data: [1]}],
    'unknown-program-without-wallet': [...buy(), {program: UNKNOWN_PROGRAM, accounts: [usdc], data: [1]}],
    'maker-step-on-aggregator': [...buy(), {program: TOKEN, accounts: [POOL, L(6), STRANGER_ACCOUNT, STRANGER], data: [12, ...u64(1), 6]}],
    'two-routes': [...buy(), buyRoute()],
    'no-route': [...budget(), open(stock)],
    'open-for-stranger': [...budget(), open(strangerStock, {owner: STRANGER}), buyRoute()],
    'open-paid-by-stranger': [...budget(), open(stock, {payer: STRANGER}), buyRoute()],
    'open-recover-nested': [...budget(), open(stock, {data: [2]}), buyRoute()],
    'too-many-openings': [...budget(), open(stock), open(wsol), open(otherToken), open(classicStock), open(usdc), buyRoute()],
    'duplicate-budget': [...budget(), ...budget(), open(stock), buyRoute()],
    'priority-fee': [...budget(1_400_000, 900_000_000n), open(stock), buyRoute()],
    'budget-with-account': [{program: COMPUTE, accounts: [WALLET], data: [2, ...u32(1)]}, open(stock), buyRoute()],
  };
  for (const [name, instructions] of Object.entries(hostile)) add(`buy/${name}`, false, intent('buy'), aggregator(instructions));
  const routes = {
    'wrong-authority': {authority: STRANGER},
    'source-is-another-account': {source: otherToken},
    'source-is-the-stock': {source: stock, destination: usdc},
    'destination-is-a-stranger': {destination: strangerStock},
    'destination-loaded': {destination: L(3)},
    'source-loaded': {source: L(3)},
    'redirected-destination': {alternate: STRANGER_ACCOUNT},
    'amount-above-typed': {inAmount: TYPED + 1n},
    'amount-below-typed': {inAmount: TYPED - 1n},
    'quote-below-minimum': {quoted: QUOTED - 1_000n},
    'slippage-lowers-minimum': {slippage: 51},
    'slippage-unbounded': {slippage: 10_000, quoted: QUOTED * 1_000n},
    'platform-fee-too-high': {fee: 101},
    'positive-slippage-fee': {positive: 1},
    'fee-to-own-account': {feeAccount: wsol},
    'fee-to-wallet': {feeAccount: WALLET},
    'older-entry-point': {discriminator: [0xe5, 0x17, 0xcb, 0x97, 0x7a, 0xe3, 0xad, 0x2a]},
  };
  for (const [name, change] of Object.entries(routes)) add(`buy/route-${name}`, false, intent('buy'), aggregator(buy(change)));
  add('buy/typed-less-than-signed', false, intent('buy', {inputAmountRaw: String(TYPED - 1n)}), aggregator(buy()));
  add('buy/shown-more-than-enforced', false, intent('buy', {minimumOutputAmountRaw: String(MINIMUM + 1n)}), aggregator(buy()));
  add('buy/another-token-on-screen', false, intent('buy', {outputMint: UNKNOWN_PROGRAM}), aggregator(buy()));
  add('buy/another-wallet', false, intent('buy', {wallet: STRANGER}), aggregator(buy()));
  add('buy/said-to-be-a-sale', false, intent('sell'), aggregator(buy()));
  add('buy/second-signer', false, intent('buy'), compile({signers: [WALLET, STRANGER],
    writable: [usdc, stock, FEE_ACCOUNT, POOL], readonly: [COMPUTE, ATA, JUPITER], instructions: buy()}));
  add('buy/read-only-signer', false, intent('buy', {route: 'rfq'}), compile({signers: [MAKER, WALLET], readonlySigners: 1,
    writable: [usdc, stock, FEE_ACCOUNT, POOL], readonly: [COMPUTE, ATA, JUPITER], instructions: buy()}));
  add('buy/legacy-message', false, intent('buy'), compile({signers: [WALLET], version: 'legacy', loadedWritable: 0, loadedReadonly: 0,
    writable: [usdc, stock, FEE_ACCOUNT, POOL, STRANGER_ACCOUNT, STRANGER], readonly: [COMPUTE, JUPITER],
    instructions: [...budget(), {...buyRoute({extra: [POOL]}), accounts: [WALLET, usdc, stock, STRANGER, STRANGER, STRANGER, STRANGER, JUPITER, STRANGER, JUPITER, FEE_ACCOUNT, POOL]}]}));
  const good = aggregator(buy());
  add('buy/pre-signed', false, intent('buy'), Buffer.concat([good.subarray(0, 1), Buffer.from([1]), good.subarray(2)]));
  add('buy/trailing-bytes', false, intent('buy'), Buffer.concat([good, Buffer.from([0])]));
  add('buy/truncated', false, intent('buy'), good.subarray(0, good.length - 1));

  // RFQ orders: a market maker pays the fee from slot 0 and signs later; the wallet is slot 1.
  // Half a percent of the USDC side: of what is paid on a buy, of the proceeds on a sale.
  const FEE = 25_000n, OUT = 1_990_000n, SALE_FEE = 9_950n;
  const rfq = (instructions, more = {}) => compile({signers: [MAKER, WALLET],
    writable: [usdc, stock, wsol, FEE_ACCOUNT, POOL, STRANGER_ACCOUNT, strangerStock],
    readonly: [COMPUTE, ATA, ENGINE, TOKEN, FLASH, KECCAK, ONDO, STRANGER, MEMO, TOKEN2022, SYSTEM, JUPITER], instructions, ...more});
  const rfqIntent = (side, extra = {}) => intent(side, {route: 'rfq', minimumOutputAmountRaw: String(side === 'buy' ? OUT : OUT - SALE_FEE), ...extra});
  const step = (program, accounts = [MAKER, POOL, L(0), L(6)]) => ({program, accounts, data: [1, 2, 3, 4, 5, 6, 7, 8, ...u64(1_000_000)]});
  const proof = {program: KECCAK, accounts: [], data: [1, ...Array(128).fill(0)]};
  const buyFill = (change = {}) => fill({source: usdc, destination: stock, inAmount: TYPED - FEE, outAmount: OUT, ...change});
  const rfqBuy = ({fillChange = {}, fee = feeTransfer(usdc, FEE), steps = true, extra = []} = {}) => [...budget(),
    ...(steps ? [step(FLASH), proof, step(ONDO)] : []), open(stock), buyFill(fillChange), ...(fee ? [fee] : []), ...extra, ...(steps ? [step(FLASH)] : [])];
  add('rfq-buy', true, rfqIntent('buy'), rfq(rfqBuy()));
  add('rfq-buy/no-maker-steps', true, rfqIntent('buy'), rfq(rfqBuy({steps: false})));
  add('rfq-buy/no-fee', true, rfqIntent('buy'), rfq(rfqBuy({fee: null, fillChange: {inAmount: TYPED, referral: 0}})));
  add('rfq-sell', true, rfqIntent('sell'), rfq([...budget(), step(FLASH), open(usdc),
    fill({source: stock, destination: usdc, inAmount: TYPED, outAmount: OUT, side: 2}), feeTransfer(usdc, SALE_FEE), proof, step(ONDO), step(FLASH)]));
  const fills = {
    'taker-is-a-stranger': {taker: STRANGER},
    'maker-is-not-the-payer': {maker: STRANGER},
    'source-is-another-account': {source: wsol},
    'destination-is-a-stranger': {destination: strangerStock},
    'pays-more-than-typed': {inAmount: TYPED - FEE + 1n},
    'pays-less-than-typed': {inAmount: TYPED - FEE - 1n},
    'delivers-below-minimum': {outAmount: OUT - 1n},
    'already-expired': {expires: NOW_SECONDS - 1},
    'expires-far-ahead': {expires: NOW_SECONDS + 3_600},
    'fee-rate-too-high': {referral: 101},
  };
  for (const [name, change] of Object.entries(fills)) add(`rfq-buy/fill-${name}`, false, rfqIntent('buy'), rfq(rfqBuy({fillChange: change})));
  const rfqHostile = {
    'fee-above-one-percent': rfqBuy({fee: feeTransfer(usdc, 50_001), fillChange: {inAmount: TYPED - 50_001n}}),
    'fee-from-another-account': rfqBuy({fee: feeTransfer(wsol, FEE)}),
    'fee-to-own-account': rfqBuy({fee: feeTransfer(usdc, FEE, {destination: wsol})}),
    'fee-wrong-decimals': rfqBuy({fee: feeTransfer(usdc, FEE, {decimals: 9})}),
    'two-fees': rfqBuy({extra: [feeTransfer(usdc, 1)]}),
    'fee-before-fill': [...budget(), open(stock), feeTransfer(usdc, FEE), buyFill()],
    'two-fills': rfqBuy({extra: [buyFill()]}),
    'maker-step-names-wallet': [...budget(), step(FLASH, [MAKER, WALLET, POOL]), open(stock), buyFill(), feeTransfer(usdc, FEE)],
    'maker-step-names-wallet-account': [...budget(), step(ONDO, [MAKER, usdc, POOL]), open(stock), buyFill(), feeTransfer(usdc, FEE)],
    'route-on-rfq': [...budget(), open(stock), buyRoute(), buyFill(), feeTransfer(usdc, FEE)],
    'sol-transfer': [...rfqBuy(), {program: SYSTEM, accounts: [WALLET, STRANGER_ACCOUNT], data: [2, 0, 0, 0, ...u64(9_000_000)]}],
    'approve': [...rfqBuy(), {program: TOKEN, accounts: [usdc, STRANGER, WALLET], data: [4, ...u64(1_000_000_000)]}],
    'no-fill': [...budget(), open(stock), feeTransfer(usdc, FEE)],
  };
  for (const [name, instructions] of Object.entries(rfqHostile)) add(`rfq-buy/${name}`, false, rfqIntent('buy'), rfq(instructions));
  add('rfq-sell/proceeds-below-minimum', false, rfqIntent('sell'), rfq([...budget(), open(usdc),
    fill({source: stock, destination: usdc, inAmount: TYPED, outAmount: OUT, side: 2}), feeTransfer(usdc, SALE_FEE + 1n)]));
  add('rfq-sell/fee-above-one-percent', false, rfqIntent('sell', {minimumOutputAmountRaw: '1'}), rfq([...budget(), open(usdc),
    fill({source: stock, destination: usdc, inAmount: TYPED, outAmount: OUT, side: 2}), feeTransfer(usdc, 19_901n)]));
  add('rfq-sell/pays-more-than-typed', false, rfqIntent('sell'), rfq([...budget(), open(usdc),
    fill({source: stock, destination: usdc, inAmount: TYPED + 1n, outAmount: OUT, side: 2}), feeTransfer(usdc, SALE_FEE)]));
  add('rfq-buy/called-aggregator', false, rfqIntent('buy', {route: 'aggregator'}), rfq(rfqBuy()));
  add('rfq-buy/wallet-in-payer-slot', false, rfqIntent('buy'), compile({signers: [WALLET, MAKER],
    writable: [usdc, stock, FEE_ACCOUNT, POOL, STRANGER_ACCOUNT], readonly: [COMPUTE, ATA, ENGINE, TOKEN],
    instructions: rfqBuy({steps: false})}));
  return values;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const target = new URL('./fixtures/client-trade-policy.json', import.meta.url);
  await writeFile(target, `${JSON.stringify(await cases(), null, 1)}\n`);
}
