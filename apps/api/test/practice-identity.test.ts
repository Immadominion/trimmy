import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { describe, it } from 'node:test';
import type { Pool, PoolClient } from 'pg';
import {
  MAX_PRACTICE_BEARER_HEADER_LENGTH, PracticeIdentityError,
  isPracticeAccessToken, parsePracticeBearerToken, parsePracticeIdentity,
} from '../src/practice-identity.js';
import type { PracticeIdentity } from '../src/practice-identity.js';
import { PrivyPracticeIdentityVerifier } from '../src/privy-practice-auth.js';
import { PostgresPracticeAccounts } from '../src/postgres-practice-accounts.js';
import { buildApp } from '../src/app.js';
import { ACCOUNT_CONTEXT_ROUTE } from '../src/account-context-route.js';
import { createPracticeAccountContextAuthenticator } from '../src/practice-session-routes.js';
import { PrivyLinkedIdentityError } from '../src/privy-linked-identities.js';
import { tokenFirstLinkedIdentities, verifiedLinksOf } from '../src/privy-verified-links.js';

// Synthetic keys only: actual SDK cryptographic verification, no Privy calls.
const keys = generateKeyPairSync('ec', {namedCurve: 'prime256v1'});
const verificationKey = keys.publicKey.export({format: 'pem', type: 'spki'}).toString();
const appId = 'trimmy-practice-test-app';
const subject = 'did:privy:cm3np4u9j001rc8b73seqmqqk';
const identity: PracticeIdentity = {provider: 'privy', appId, subject};
const verifier = new PrivyPracticeIdentityVerifier({appId, verificationKey});
const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString('base64url');
function claims(): Record<string, unknown> {
  const now = Math.floor(Date.now() / 1000);
  return {iss: 'privy.io', aud: appId, sub: subject, sid: 'test-session-01', iat: now - 10, exp: now + 300};
}
function jwt(payload: Record<string, unknown>, header: Record<string, unknown> = {alg: 'ES256', typ: 'JWT'}): string {
  const unsigned = `${encode(header)}.${encode(payload)}`;
  return `${unsigned}.${sign('sha256', Buffer.from(unsigned), {key: keys.privateKey, dsaEncoding: 'ieee-p1363'}).toString('base64url')}`;
}
const errorCode = (expected: string) => (error: unknown) => error instanceof PracticeIdentityError && error.code === expected;

describe('Privy practice access-token verification', () => {
  it('accepts a bounded single Bearer JWT and refuses ambiguous or control-bearing input', () => {
    const token = jwt(claims());
    assert.equal(parsePracticeBearerToken(`Bearer ${token}`), token);
    assert.equal(parsePracticeBearerToken(`bearer ${token}`), token);
    for (const header of [undefined, null, [], [`Bearer ${token}`], token, `Basic ${token}`, `Bearer  ${token}`,
      `Bearer\t${token}`, `Bearer ${token}\n`, `Bearer ${token}\r\n`, `Bearer ${token}, Bearer ${token}`,
      ` Bearer ${token}`, `Bearer ${token} `, 'Bearer aaa.bbb.', 'Bearer aaa.bbb.ccc=']) {
      assert.equal(parsePracticeBearerToken(header), null);
    }
    assert.equal(parsePracticeBearerToken(`Bearer ${'a'.repeat(MAX_PRACTICE_BEARER_HEADER_LENGTH)}.b.c`), null);
    assert.equal(isPracticeAccessToken(`${token}\n`), false);
  });

  it('extracts only the SDK-verified Privy DID, app and provider', async () => {
    const result = await verifier.verify(jwt({...claims(), userId: 'client-selected-uuid', wallet: 'untrusted-wallet', linked_accounts: []}));
    assert.deepEqual(result, identity);
    assert.equal(Object.isFrozen(result), true);
    assert.deepEqual(await verifier.verify(jwt({...claims(), sub: 'did:privy:CaseSensitiveID'})), {...identity, subject: 'did:privy:CaseSensitiveID'});
  });

  it('rejects wrong signatures, algorithm, JWT type, issuer and app audience', async () => {
    const token = jwt(claims());
    const segments = token.split('.');
    segments[2] = `${segments[2]![0] === 'A' ? 'B' : 'A'}${segments[2]!.slice(1)}`;
    assert.equal(await verifier.verify(segments.join('.')), null);
    for (const header of [{alg: 'HS256', typ: 'JWT'}, {alg: 'ES384', typ: 'JWT'}, {alg: 'none', typ: 'JWT'}, {alg: 'ES256', typ: 'at+jwt'}]) {
      assert.equal(await verifier.verify(jwt(claims(), header)), null);
    }
    assert.equal(await verifier.verify(jwt({...claims(), iss: 'attacker.invalid'})), null);
    assert.equal(await verifier.verify(jwt({...claims(), aud: 'different-privy-app'})), null);
    assert.equal(await verifier.verify(jwt({...claims(), aud: [appId, 'other']})), null);
  });

  it('rejects expiry, not-before and invalid mandatory timestamp values', async () => {
    const now = Math.floor(Date.now() / 1000);
    for (const payload of [
      {...claims(), exp: now - 1}, {...claims(), nbf: now + 60},
      {...claims(), iat: now + 60}, {...claims(), iat: now - 10.5},
      {...claims(), exp: now + 100.5}, {...claims(), exp: String(now + 100)},
      {...claims(), iat: 0}, {...claims(), iat: null},
    ]) assert.equal(await verifier.verify(jwt(payload)), null);
  });

  it('requires every access-token claim and a bounded Privy subject/session', async () => {
    for (const field of ['iss', 'aud', 'sub', 'sid', 'iat', 'exp']) {
      const missing = claims(); delete missing[field];
      assert.equal(await verifier.verify(jwt(missing)), null, `Missing ${field}`);
    }
    for (const sub of ['', '00000000-0000-4000-a000-000000000001', 'wallet-address', 'did:privy:', `${subject}\n`, 'did:other:abc', `did:privy:${'a'.repeat(129)}`]) {
      assert.equal(await verifier.verify(jwt({...claims(), sub})), null);
    }
    for (const sid of ['', null, 123, 'session\n', 'a'.repeat(257)]) {
      assert.equal(await verifier.verify(jwt({...claims(), sid})), null);
    }
  });

  it('defaults closed and rejects partial, wrong-curve or private-key configuration', async () => {
    assert.equal(await new PrivyPracticeIdentityVerifier().verify(jwt(claims())), null);
    assert.equal(await verifier.verify('not-a-token'), null);
    const wrongCurve = generateKeyPairSync('ed25519').publicKey.export({format: 'pem', type: 'spki'}).toString();
    const privatePem = keys.privateKey.export({format: 'pem', type: 'pkcs8'}).toString();
    for (const config of [{appId, verificationKey: ''}, {appId: '', verificationKey},
      {appId: `${appId}\n`, verificationKey}, {appId, verificationKey: wrongCurve},
      {appId, verificationKey: privatePem}, {appId, verificationKey: 'invalid public key'}]) {
      assert.throws(() => new PrivyPracticeIdentityVerifier(config), errorCode('PRACTICE_IDENTITY_CONFIGURATION_INVALID'));
    }
  });

  it('identity parsing clones safe fields and refuses implicit identity sources/getters', () => {
    const source = {...identity};
    const parsed = parsePracticeIdentity(source);
    source.subject = 'did:privy:changed';
    assert.deepEqual(parsed, identity);
    for (const bad of [null, [], {...identity, provider: 'x'}, {...identity, userId: 'chosen'}, {...identity, appId: `${appId}\n`}, {...identity, subject: `${subject}\r`}]) {
      assert.throws(() => parsePracticeIdentity(bad), errorCode('PRACTICE_IDENTITY_INVALID'));
    }
    let invoked = false;
    const accessor = {...identity};
    Object.defineProperty(accessor, 'subject', {get() { invoked = true; return subject; }, enumerable: true});
    assert.throws(() => parsePracticeIdentity(accessor), errorCode('PRACTICE_IDENTITY_INVALID'));
    assert.equal(invoked, false);
  });
});

class AccountConnection {
  readonly calls: {sql: string; parameters: unknown[]}[] = [];
  readonly releases: (Error | undefined)[] = [];
  connections = 0;
  result: unknown = '00000000-0000-4000-a000-000000000001';
  unsafe = false;
  queryFails = false;
  rollbackFails = false;
  readonly pool = {connect: async () => {
    this.connections++;
    return {
      query: async (sql: string, parameters: unknown[] = []) => {
        this.calls.push({sql, parameters});
        if (sql.includes('AS unsafe_role')) return {rows: [{unsafe_role: this.unsafe}]};
        if (sql.includes('SELECT trimmy.practice_')) {
          if (this.queryFails) throw new Error('simulated database query failure');
          return {rows: [{user_id: this.result}]};
        }
        if (sql === 'ROLLBACK' && this.rollbackFails) throw new Error('simulated rollback failure');
        return {rows: []};
      },
      release: (error?: Error) => { this.releases.push(error); },
    } as unknown as PoolClient;
  }} satisfies Pick<Pool, 'connect'>;
}

describe('PostgreSQL practice account port', () => {
  it('lookup never provisions and passes only validated exact app/subject parameters', async () => {
    const connection = new AccountConnection(); connection.result = null;
    assert.equal(await new PostgresPracticeAccounts(connection.pool).find(identity), null);
    assert.equal(connection.calls[0]!.sql, 'BEGIN READ ONLY');
    assert.equal(connection.calls.some(call => call.sql.includes('practice_provision_account')), false);
    assert.deepEqual(connection.calls.find(call => call.sql.includes('practice_find_account'))!.parameters, [appId, subject]);
    assert.equal(connection.calls.at(-1)!.sql, 'COMMIT');
    assert.deepEqual(connection.releases, [undefined]);
  });

  it('provision exposes only the database UUID and closed mappings stay unavailable', async () => {
    const connection = new AccountConnection();
    const repository = new PostgresPracticeAccounts(connection.pool);
    const result = await repository.provision(identity);
    assert.deepEqual(result, {userId: connection.result});
    assert.equal(Object.isFrozen(result), true);
    connection.result = null;
    await assert.rejects(repository.provision(identity), errorCode('PRACTICE_ACCOUNT_UNAVAILABLE'));
  });

  it('invalid direct identities never acquire a database connection', async () => {
    const connection = new AccountConnection();
    await assert.rejects(new PostgresPracticeAccounts(connection.pool).find({...identity, subject: 'wallet-address'}), errorCode('PRACTICE_IDENTITY_INVALID'));
    assert.equal(connection.connections, 0);
  });

  it('rejects privileged runtime roles and malformed UUID responses', async () => {
    const connection = new AccountConnection(); connection.unsafe = true;
    const repository = new PostgresPracticeAccounts(connection.pool);
    await assert.rejects(repository.provision(identity), errorCode('PRACTICE_IDENTITY_RUNTIME_ROLE_INVALID'));
    assert.equal(connection.calls.some(call => call.sql.includes('practice_provision_account')), false);
    connection.unsafe = false; connection.result = 'did:privy:not-a-database-uuid';
    await assert.rejects(repository.find(identity), errorCode('PRACTICE_IDENTITY_STORAGE_INVALID'));
    assert.equal(connection.calls.at(-1)!.sql, 'ROLLBACK');
  });

  it('rolls back query failure and destroys a client with failed transaction cleanup', async () => {
    const connection = new AccountConnection(); connection.queryFails = true; connection.rollbackFails = true;
    await assert.rejects(new PostgresPracticeAccounts(connection.pool).provision(identity), /simulated database query failure/);
    assert.equal(connection.calls.at(-1)!.sql, 'ROLLBACK');
    assert.equal(connection.releases.length, 1);
    assert.ok(connection.releases[0] instanceof Error);
    assert.equal(connection.releases[0]!.message, 'Practice identity transaction cleanup failed.');
  });
});


describe('Privy identity-token verification', () => {
  // An identity token states who the user is and which accounts are linked. Unlike an
  // access token it cannot be exchanged for a key that signs from the user's wallets,
  // so it is the only token a client should send to this server.
  const walletAddress = 'FVen3X669xLzsi6N2V91DoiyzHzg1uAgqiT8jZ9nS96Z';
  const linked = [
    {type: 'email', address: 'someone@example.invalid', lv: 1_757_845_100},
    {type: 'wallet', address: walletAddress, chain_type: 'solana', wallet_client_type: 'privy', id: 'wallet-id-01', lv: 1_757_845_201},
    {type: 'twitter_oauth', subject: '18446744073709551615', username: 'TrimmyHQ', name: 'Trimmy', pfp: 'default_profile.png', lv: 1_757_845_200},
  ];
  function identityClaims(accounts: unknown = linked): Record<string, unknown> {
    const now = Math.floor(Date.now() / 1000);
    return {iss: 'privy.io', aud: appId, sub: subject, iat: now - 10, exp: now + 300, cr: '1757845000',
      linked_accounts: JSON.stringify(accounts)};
  }

  it('signs a user in and carries the wallet the token itself states', async () => {
    const result = await verifier.verify(jwt(identityClaims()));
    assert.deepEqual(result, identity);
    assert.deepEqual(verifiedLinksOf(result), {provider: 'privy', subject,
      twitter: {status: 'verified', subject: '18446744073709551615', usernameSnapshot: 'trimmyhq', verifiedAtUnixSeconds: 1_757_845_200},
      embeddedSolanaWallet: {status: 'candidate', address: walletAddress, walletId: 'wallet-id-01', verifiedAtUnixSeconds: 1_757_845_201}});
    // No wallet yet, or two of them, stay explicit states and never a guess.
    assert.equal(verifiedLinksOf(await verifier.verify(jwt(identityClaims([]))))?.embeddedSolanaWallet.status, 'missing');
    assert.equal(verifiedLinksOf(await verifier.verify(jwt(identityClaims([linked[1], {...linked[1]!, id: 'wallet-id-02'}]))))
      ?.embeddedSolanaWallet.status, 'ambiguous');
    // A wallet the user merely connected is not the embedded wallet.
    assert.equal(verifiedLinksOf(await verifier.verify(jwt(identityClaims([{type: 'wallet', address: walletAddress,
      chain_type: 'solana', wallet_client_type: 'phantom', lv: 1_757_845_201}]))))?.embeddedSolanaWallet.status, 'missing');
    // An access token carries no linked accounts.
    assert.equal(verifiedLinksOf(await verifier.verify(jwt(claims()))), undefined);
  });

  it('rejects forged, foreign, stale, guest and malformed identity tokens', async () => {
    const now = Math.floor(Date.now() / 1000);
    const segments = jwt(identityClaims()).split('.');
    segments[2] = `${segments[2]![0] === 'A' ? 'B' : 'A'}${segments[2]!.slice(1)}`;
    assert.equal(await verifier.verify(segments.join('.')), null);
    for (const change of [{iss: 'attacker.invalid'}, {aud: 'different-privy-app'}, {aud: [appId, 'other']}, {exp: now - 1},
      {iat: now + 600}, {sub: 'not-a-privy-did'}, {guest: 't'}, {linked_accounts: 'not json'}, {linked_accounts: '{}'},
      {linked_accounts: linked}]) {
      assert.equal(await verifier.verify(jwt({...identityClaims(), ...change})), null, JSON.stringify(change));
    }
    for (const header of [{alg: 'HS256', typ: 'JWT'}, {alg: 'none', typ: 'JWT'}, {alg: 'ES256', typ: 'at+jwt'}]) {
      assert.equal(await verifier.verify(jwt(identityClaims(), header)), null);
    }
  });

  it('can refuse access tokens altogether, and still accepts identity tokens', async () => {
    const strict = new PrivyPracticeIdentityVerifier({appId, verificationKey, acceptAccessTokens: false});
    assert.equal(await strict.verify(jwt(claims())), null);
    assert.deepEqual(await strict.verify(jwt(identityClaims())), identity);
    assert.deepEqual(await verifier.verify(jwt(claims())), identity);
    assert.throws(() => new PrivyPracticeIdentityVerifier({appId, verificationKey, acceptAccessTokens: 'no' as unknown as boolean}),
      errorCode('PRACTICE_IDENTITY_CONFIGURATION_INVALID'));
  });

  it('answers a request from its own identity token, with no provider lookup and no secret', async () => {
    const userId = '10000000-0000-4000-a000-000000000001';
    let lookups = 0;
    const lookup = {resolve: async () => { lookups++; throw new PrivyLinkedIdentityError('PRIVY_USER_UNAVAILABLE'); },
      resolveFresh: async () => { lookups++; throw new PrivyLinkedIdentityError('PRIVY_USER_UNAVAILABLE'); }};
    const authenticate = createPracticeAccountContextAuthenticator({verifier,
      accounts: {find: async found => { assert.deepEqual(found, identity); return {userId}; }, provision: async () => assert.fail('never provisions')}});
    for (const linkedIdentities of [tokenFirstLinkedIdentities(), tokenFirstLinkedIdentities(lookup)]) {
      const app = buildApp({logger: false, accountContext: {authenticate, linkedIdentities}});
      try {
        const response = await app.inject({url: ACCOUNT_CONTEXT_ROUTE, headers: {authorization: `Bearer ${jwt(identityClaims())}`}});
        assert.equal(response.statusCode, 200, response.body);
        assert.deepEqual(response.json().embeddedSolanaWallet, {status: 'candidate', address: walletAddress, verifiedAtUnixSeconds: 1_757_845_201});
        assert.ok(!response.body.includes('someone@example.invalid'));
      } finally { await app.close(); }
    }
    assert.equal(lookups, 0);
    // A request that still sends an access token needs the lookup; without one it gets no wallet.
    const app = buildApp({logger: false, accountContext: {authenticate, linkedIdentities: tokenFirstLinkedIdentities()}});
    try {
      const response = await app.inject({url: ACCOUNT_CONTEXT_ROUTE, headers: {authorization: `Bearer ${jwt(claims())}`}});
      assert.notEqual(response.statusCode, 200);
      assert.ok(!response.body.includes(walletAddress));
    } finally { await app.close(); }
    // Links never cross to another identity object or another subject.
    await assert.rejects(tokenFirstLinkedIdentities().resolve({...identity}), {code: 'PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED'});
  });

  it('asks the provider when a read must be fresh, and without one trusts only a token issued moments ago', async () => {
    const verifiedIdentity = (await verifier.verify(jwt(identityClaims())))!;
    const live = {provider: 'privy' as const, subject, twitter: {status: 'missing' as const}, embeddedSolanaWallet: {status: 'missing' as const}};
    let fresh = 0, ordinary = 0;
    const lookup = {resolve: async () => { ordinary++; return live; }, resolveFresh: async () => { fresh++; return live; }};
    const both = tokenFirstLinkedIdentities(lookup);
    // An ordinary read takes the token's word; a fresh read asks, even though the token has links.
    assert.equal((await both.resolve(verifiedIdentity)).embeddedSolanaWallet.status, 'candidate');
    assert.equal((await both.resolveFresh(verifiedIdentity)).embeddedSolanaWallet.status, 'missing');
    assert.deepEqual([ordinary, fresh], [0, 1]);
    // No lookup configured: the token itself must be fresh.
    const seconds = Math.floor(Date.now() / 1000);
    assert.equal((await tokenFirstLinkedIdentities(undefined, () => (seconds + 100) * 1000).resolveFresh(verifiedIdentity))
      .embeddedSolanaWallet.status, 'candidate');
    await assert.rejects(tokenFirstLinkedIdentities(undefined, () => (seconds + 300) * 1000).resolveFresh(verifiedIdentity),
      {code: 'PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED'});
    assert.equal((await tokenFirstLinkedIdentities(undefined, () => (seconds + 300) * 1000).resolve(verifiedIdentity))
      .embeddedSolanaWallet.status, 'candidate');
    // An ordinary read trusts a token for ten minutes, then checks again; with nothing to check against, it stops.
    const later = () => (seconds + 700) * 1000;
    assert.equal((await tokenFirstLinkedIdentities(lookup, later).resolve(verifiedIdentity)).embeddedSolanaWallet.status, 'missing');
    assert.deepEqual([ordinary, fresh], [1, 1]);
    await assert.rejects(tokenFirstLinkedIdentities(undefined, later).resolve(verifiedIdentity), {code: 'PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED'});
    // A token dated in the future is never trusted.
    await assert.rejects(tokenFirstLinkedIdentities(undefined, () => (seconds - 3_600) * 1000).resolve(verifiedIdentity),
      {code: 'PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED'});
  });
});
