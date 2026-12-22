import assert from 'node:assert/strict';
import test from 'node:test';
import {IdentityTokenSource, identityTokenClaims} from '../src/account/identity-token.js';

const SUBJECT = 'did:privy:accountA', OTHER = 'did:privy:accountB', START = 1_800_000_000;
const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString('base64url');
const token = (claims: Record<string, unknown> = {}) => `${encode({alg: 'ES256', typ: 'JWT'})}.${encode({sub: SUBJECT, aud: 'app', iss: 'privy.io',
  linked_accounts: '[]', iat: START, exp: START + 3600, ...claims})}.c2ln`;
/** What Privy calls an access token: a session, no linked accounts. It can sign from the user's wallet. */
const accessToken = token({linked_accounts: undefined, sid: 'session'});

test('an access token is never taken for an identity token', async () => {
  assert.equal(identityTokenClaims(accessToken), null);
  assert.deepEqual(identityTokenClaims(token()), {subject: SUBJECT, issuedAt: START, expiresAt: START + 3600});
  for (const bad of [null, undefined, '', 'a.b', `${token()}\n`, token({exp: START}), token({iat: '1'}), `${'a'.repeat(9000)}.b.c`]) assert.equal(identityTokenClaims(bad), null);
  const source = new IdentityTokenSource(async () => accessToken, () => START * 1000);
  assert.equal(await source.read(SUBJECT, accessToken), null, 'neither the held token nor the answer can be an access token');
});

test('a recent token is reused, an older one is refreshed once for every waiting request', async () => {
  let seconds = START + 10, asked = 0;
  const source = new IdentityTokenSource(async () => {asked++; return token({iat: seconds, exp: seconds + 3600});}, () => seconds * 1000);
  const held = token();
  assert.equal(await source.read(SUBJECT, held), held); assert.equal(asked, 0);
  seconds = START + 481;
  const [first, second] = await Promise.all([source.read(SUBJECT, held), source.read(SUBJECT, held)]);
  assert.equal(asked, 1); assert.equal(first, second); assert.equal(identityTokenClaims(first)?.issuedAt, seconds);
  // The SDK may still hold the older token until its next render; the newer one is used.
  assert.equal(await source.read(SUBJECT, held), first); assert.equal(asked, 1);
});

test('an unreachable Privy leaves an unexpired token usable, never an expired or another user’s one', async () => {
  let seconds = START + 1000, asked = 0;
  const source = new IdentityTokenSource(async () => {asked++; throw new Error('offline');}, () => seconds * 1000);
  assert.equal(await source.read(SUBJECT, token()), token());
  assert.equal(await source.read(SUBJECT, token()), token()); assert.equal(asked, 1, 'no request storm while offline');
  assert.equal(await source.read(OTHER, token()), null);
  seconds = START + 3600;
  assert.equal(await source.read(SUBJECT, token()), null);
  const swapped = new IdentityTokenSource(async () => token({sub: OTHER}), () => (START + 5) * 1000);
  assert.equal(await swapped.read(SUBJECT, null), null, 'a refresh that answers for another user is dropped');
});

test('a refresh that throws before it starts does not block later reads', async () => {
  let fail = true;
  const source = new IdentityTokenSource(() => {if (fail) throw new Error('not ready'); return Promise.resolve(token());}, () => (START + 5) * 1000);
  assert.equal(await source.read(SUBJECT, null), null);
  fail = false;
  assert.equal(await source.read(SUBJECT, null), token());
});
