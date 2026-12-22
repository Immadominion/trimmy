import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { test } from 'node:test';
import { getBase58Decoder } from '@solana/kit';
import { buildApp } from '../src/app.js';
import type { GuestCreationSource } from '../src/guest-creation-source.js';
import { parsePracticeBearerToken } from '../src/practice-identity.js';
import type { PracticeIdentity } from '../src/practice-identity.js';
import { tokenFirstLinkedIdentities } from '../src/privy-verified-links.js';
import {
  WALLET_SIGN_IN_CHALLENGE_ROUTE, WALLET_SIGN_IN_CLOSE_ROUTE, WALLET_SIGN_IN_SESSION_ROUTE, WalletSignIn,
  composeWalletSignInMessage, eitherIdentityVerifier, hashWalletSessionCredential,
} from '../src/wallet-sign-in.js';
import type { WalletSession, WalletSessionStore, WalletSignInChallenge } from '../src/wallet-sign-in.js';

const appId = 'test-app';
const secret = Buffer.alloc(32, 7);
const source: GuestCreationSource = {hash: () => 'f'.repeat(64)};

function wallet() {
  const {publicKey, privateKey} = generateKeyPairSync('ed25519');
  const raw = publicKey.export({format: 'der', type: 'spki'}).subarray(-32);
  const encode = (bytes: Uint8Array) => getBase58Decoder().decode(bytes);
  return {address: encode(raw), sign: (message: string) => encode(sign(null, Buffer.from(message, 'utf8'), privateKey))};
}

const askProvider = async (): Promise<never> => { throw new Error('the provider must not be asked'); };
const neverAsked = {resolve: askProvider, resolveFresh: askProvider};

class MemorySessions implements WalletSessionStore {
  readonly rows = new Map<string, WalletSession & {open: boolean}>();
  readonly nonces = new Set<string>();
  broken = false;
  async open(input: {credentialHash: string; appId: string; address: string; nonce: string}) {
    if (this.broken) throw new Error('storage offline: secret detail');
    if (this.nonces.has(input.nonce)) return null;
    this.nonces.add(input.nonce);
    this.rows.set(input.credentialHash, {appId: input.appId, address: input.address, createdAt: new Date(), open: true});
    return new Date(Date.now() + 30 * 86_400_000);
  }
  async find(hash: string) { const row = this.rows.get(hash); return row?.open ? row : null; }
  async close(hash: string) { const row = this.rows.get(hash); if (!row?.open) return false; row.open = false; return true; }
}

function fixture(now?: () => number) {
  const store = new MemorySessions();
  const service = new WalletSignIn({appId, store, secret, ...(now ? {now} : {})});
  return {store, service, app: buildApp({walletSignIn: {service, source}})};
}
const post = (app: ReturnType<typeof buildApp>, url: string, payload: object, headers: Record<string, string> = {}) =>
  app.inject({method: 'POST', url, payload, headers});
async function challengeOf(app: ReturnType<typeof buildApp>): Promise<WalletSignInChallenge> {
  const {nonce, issuedAt, expirationTime, proof} = (await post(app, WALLET_SIGN_IN_CHALLENGE_ROUTE, {})).json();
  return {nonce, issuedAt, expirationTime, proof};
}

test('the signed text is the standard layout wallets show, byte for byte', () => {
  assert.equal(composeWalletSignInMessage('So11111111111111111111111111111111111111112', {
    nonce: '0'.repeat(32), issuedAt: '2026-12-22T10:00:00.000Z', expirationTime: '2026-12-22T10:10:00.000Z',
  }), 'trimmy.xyz wants you to sign in with your Solana account:\nSo11111111111111111111111111111111111111112\n\n' +
    'Sign in to Trimmy. This is free and cannot move your money.\n\nURI: https://trimmy.xyz\nVersion: 1\n' +
    `Chain ID: solana:mainnet\nNonce: ${'0'.repeat(32)}\nIssued At: 2026-12-22T10:00:00.000Z\nExpiration Time: 2026-12-22T10:10:00.000Z`);
});

test('a wallet that signs the challenge gets a session that names that wallet', async () => {
  const {app, store, service} = fixture(), owner = wallet();
  const shown = (await post(app, WALLET_SIGN_IN_CHALLENGE_ROUTE, {})).json();
  assert.deepEqual([shown.domain, shown.uri, shown.version, shown.chainId], ['trimmy.xyz', 'https://trimmy.xyz', '1', 'solana:mainnet']);
  const challenge = await challengeOf(app);
  const response = await post(app, WALLET_SIGN_IN_SESSION_ROUTE,
    {...challenge, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, challenge))});
  assert.equal(response.statusCode, 200);
  const {credential, address} = response.json();
  assert.match(credential, /^tw1_[A-Za-z0-9_-]{43}$/);
  assert.equal(address, owner.address);
  assert.equal(parsePracticeBearerToken(`Bearer ${credential}`), credential);
  // Only the hash is stored.
  assert.deepEqual([...store.rows.keys()], [hashWalletSessionCredential(credential)]);
  const identity = await service.verify(credential);
  assert.deepEqual(identity, {provider: 'wallet', appId, subject: `solana:${owner.address}`});
  // Its own wallet is the wallet money routes use, and the provider is never asked.
  const links = tokenFirstLinkedIdentities(neverAsked);
  for (const resolution of [await links.resolve(identity!), await links.resolveFresh(identity!)]) {
    assert.equal(resolution.provider, 'wallet');
    assert.deepEqual(resolution.twitter, {status: 'missing'});
    assert.equal(resolution.embeddedSolanaWallet.status === 'candidate' && resolution.embeddedSolanaWallet.address, owner.address);
  }
  await app.close();
});

test('a wallet identity nobody verified has no wallet', async () => {
  const links = tokenFirstLinkedIdentities(neverAsked);
  const invented: PracticeIdentity = {provider: 'wallet', appId, subject: `solana:${wallet().address}`};
  await assert.rejects(async () => links.resolveFresh(invented), {name: 'PrivyLinkedIdentityError'});
});

test('a used, altered, expired, foreign or wrongly signed challenge opens nothing', async () => {
  let clock = Date.now();
  const {app, store} = fixture(() => clock), owner = wallet(), other = wallet();
  const challenge = await challengeOf(app);
  const signed = {...challenge, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, challenge))};
  const later = {...challenge, expirationTime: new Date(clock + 86_400_000).toISOString()};
  const foreign = new WalletSignIn({appId, store, secret: Buffer.alloc(32, 8)}).challenge();
  const refused = [
    {...signed, address: other.address},
    {...signed, signature: other.sign(composeWalletSignInMessage(owner.address, challenge))},
    {...signed, signature: owner.sign(composeWalletSignInMessage(owner.address, challenge).replaceAll('trimmy.xyz', 'other.example'))},
    {...later, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, later))},
    {...foreign, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, foreign))},
  ];
  for (const body of refused) assert.equal((await post(app, WALLET_SIGN_IN_SESSION_ROUTE, body)).statusCode, 401);
  assert.equal(store.rows.size, 0);
  assert.equal((await post(app, WALLET_SIGN_IN_SESSION_ROUTE, signed)).statusCode, 200);
  assert.equal((await post(app, WALLET_SIGN_IN_SESSION_ROUTE, signed)).statusCode, 401);
  const old = await challengeOf(app);
  clock += 10 * 60_000;
  assert.equal((await post(app, WALLET_SIGN_IN_SESSION_ROUTE,
    {...old, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, old))})).statusCode, 401);
  assert.equal(store.rows.size, 1);
  await app.close();
});

test('signing out ends the session for good', async () => {
  const {app, service} = fixture(), owner = wallet(), challenge = await challengeOf(app);
  const {credential} = (await post(app, WALLET_SIGN_IN_SESSION_ROUTE,
    {...challenge, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, challenge))})).json();
  assert.equal((await post(app, WALLET_SIGN_IN_CLOSE_ROUTE, {})).statusCode, 401);
  for (let i = 0; i < 2; i++) {
    assert.equal((await post(app, WALLET_SIGN_IN_CLOSE_ROUTE, {}, {authorization: `Bearer ${credential}`})).statusCode, 200);
  }
  assert.equal(await service.verify(credential), null);
  await app.close();
});

test('sessions of another app, unknown credentials and other shapes are refused', async () => {
  const store = new MemorySessions(), service = new WalletSignIn({appId, store, secret});
  const credential = `tw1_${'A'.repeat(43)}`;
  assert.equal(await service.verify(credential), null);
  store.rows.set(hashWalletSessionCredential(credential), {appId: 'other-app', address: wallet().address, createdAt: new Date(), open: true});
  assert.equal(await service.verify(credential), null);
  for (const value of ['tw1_short', `tw1_${'A'.repeat(44)}`, `tw1_${'A'.repeat(43)}\n`, `tg1_${'A'.repeat(43)}`]) {
    assert.equal(await service.verify(value), null);
    assert.equal(parsePracticeBearerToken(`Bearer ${value}`), null);
  }
});

test('each credential goes only to its own verifier', async () => {
  const asked: string[] = [];
  const verifier = (name: string) => ({verify: async () => { asked.push(name); return null; }});
  const token = `tw1_${'A'.repeat(43)}`;
  await eitherIdentityVerifier(verifier('provider'), verifier('wallet')).verify(token);
  await eitherIdentityVerifier(verifier('provider'), verifier('wallet')).verify('a.b.c');
  // Switched off: refused here, and still never sent to the provider.
  assert.equal(await eitherIdentityVerifier(verifier('provider')).verify(token), null);
  assert.deepEqual(asked, ['wallet', 'provider']);
});

test('the routes are bounded, private about faults, and absent when switched off', async () => {
  const {app, store} = fixture(), owner = wallet(), challenge = await challengeOf(app);
  const signed = {...challenge, address: owner.address, signature: owner.sign(composeWalletSignInMessage(owner.address, challenge))};
  assert.equal((await post(app, WALLET_SIGN_IN_SESSION_ROUTE, {...signed, extra: 1})).statusCode, 400);
  store.broken = true;
  const fault = await post(app, WALLET_SIGN_IN_SESSION_ROUTE, signed);
  assert.equal(fault.statusCode, 503);
  assert.doesNotMatch(fault.body, /secret detail/);
  let last = 0;
  for (let i = 0; i < 12; i++) last = (await post(app, WALLET_SIGN_IN_SESSION_ROUTE, signed)).statusCode;
  assert.equal(last, 429);
  await app.close();
  const off = buildApp({});
  assert.equal((await post(off, WALLET_SIGN_IN_CHALLENGE_ROUTE, {})).statusCode, 503);
  await off.close();
});
