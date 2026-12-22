import { createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { GuestSourceError } from './guest-creation-source.js';
import type { GuestCreationSource } from './guest-creation-source.js';
import { isWalletSessionCredential, parsePracticeIdentity } from './practice-identity.js';
import type { PracticeIdentity, PracticeIdentityVerifier } from './practice-identity.js';
import { requestPracticeBearerToken } from './practice-session-routes.js';
import { RequestBudget } from './request-budget.js';
import { rememberVerifiedLinks } from './verified-identity-links.js';
import { verifyWalletMessageSignature } from './wallet-possession.js';

/**
 * Signing in with a Solana wallet, without the sign-in provider. It keeps Trimmy
 * open to new people when that provider is down or refuses new users.
 *
 * The wallet signs one standard "Sign In With Solana" message that names Trimmy,
 * the wallet and a one-time number. This server checks the signature and opens a
 * session. The session says which wallet signed and nothing more: this server never
 * holds a key, and every order or transfer still needs the wallet's own signature.
 */
export const WALLET_SIGN_IN_CHALLENGE_ROUTE = '/v1/auth/wallet/challenge';
export const WALLET_SIGN_IN_SESSION_ROUTE = '/v1/auth/wallet/session';
export const WALLET_SIGN_IN_CLOSE_ROUTE = '/v1/auth/wallet/sign-out';
export const WALLET_SIGN_IN_ROUTES: readonly string[] =
  [WALLET_SIGN_IN_CHALLENGE_ROUTE, WALLET_SIGN_IN_SESSION_ROUTE, WALLET_SIGN_IN_CLOSE_ROUTE];

const DOMAIN = 'trimmy.xyz';
const URI = 'https://trimmy.xyz';
const STATEMENT = 'Sign in to Trimmy. This is free and cannot move your money.';
const CHAIN_ID = 'solana:mainnet';
const CHALLENGE_TTL_MS = 10 * 60_000;
const NONCE = /^[0-9a-f]{32}$/;
const TIME = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/;
const PROOF = /^[A-Za-z0-9_-]{43}$/;
const ADDRESS = /^[1-9A-HJ-NP-Za-km-z]{32,44}$/;

/** What the wallet is asked to sign. The proof lets this server recognise its own
 * challenge later, so nothing has to be stored for people who never finish. */
export interface WalletSignInChallenge {
  readonly nonce: string;
  readonly issuedAt: string;
  readonly expirationTime: string;
  readonly proof: string;
}

export interface WalletSession { readonly appId: string; readonly address: string; readonly createdAt: Date }

export interface WalletSessionStore {
  /** When the session ends, or null when this one-time number was used before. */
  open(input: {credentialHash: string; appId: string; address: string; nonce: string}): Promise<Date | null>;
  find(credentialHash: string): Promise<WalletSession | null>;
  close(credentialHash: string): Promise<boolean>;
}

/** The exact text a wallet signs, in the Sign In With Solana layout every wallet shows. */
export function composeWalletSignInMessage(address: string,
  challenge: Pick<WalletSignInChallenge, 'nonce' | 'issuedAt' | 'expirationTime'>): string {
  return [
    `${DOMAIN} wants you to sign in with your Solana account:`, address, '', STATEMENT, '',
    `URI: ${URI}`, 'Version: 1', `Chain ID: ${CHAIN_ID}`, `Nonce: ${challenge.nonce}`,
    `Issued At: ${challenge.issuedAt}`, `Expiration Time: ${challenge.expirationTime}`,
  ].join('\n');
}

export const hashWalletSessionCredential = (credential: string): string =>
  createHash('sha256').update('trimmy.wallet.session.v1\0').update(credential).digest('hex');

export interface WalletSignInOptions {
  readonly appId: string;
  readonly store: WalletSessionStore;
  /** Any server secret of 32 bytes. Only a key derived from it is used here. */
  readonly secret: Buffer;
  readonly now?: () => number;
}

export class WalletSignIn implements PracticeIdentityVerifier {
  readonly #options: WalletSignInOptions;
  readonly #key: Buffer;
  readonly #now: () => number;

  constructor(options: WalletSignInOptions) {
    if (!Buffer.isBuffer(options.secret) || options.secret.length !== 32) throw new Error('Wallet sign-in is not configured correctly.');
    this.#options = options;
    this.#key = createHmac('sha256', options.secret).update('trimmy.wallet.sign-in.challenge.v1').digest();
    this.#now = options.now ?? Date.now;
  }

  #proof(nonce: string, issuedAt: string, expirationTime: string): Buffer {
    return createHmac('sha256', this.#key).update([nonce, issuedAt, expirationTime].join('\n')).digest();
  }

  challenge(): WalletSignInChallenge {
    const now = this.#now(), nonce = randomBytes(16).toString('hex');
    const issuedAt = new Date(now).toISOString(), expirationTime = new Date(now + CHALLENGE_TTL_MS).toISOString();
    return Object.freeze({nonce, issuedAt, expirationTime,
      proof: this.#proof(nonce, issuedAt, expirationTime).toString('base64url')});
  }

  /** Null for a challenge that is not ours, too old or used before, and for a wrong signature. */
  async open(input: WalletSignInChallenge & {address: string; signature: string}): Promise<{credential: string; expiresAt: Date} | null> {
    const {nonce, issuedAt, expirationTime, proof, address, signature} = input, now = this.#now();
    if (!NONCE.test(nonce) || !TIME.test(issuedAt) || !TIME.test(expirationTime) || !PROOF.test(proof) || !ADDRESS.test(address) ||
        !timingSafeEqual(Buffer.from(proof, 'base64url'), this.#proof(nonce, issuedAt, expirationTime)) ||
        !(now < Date.parse(expirationTime)) ||
        !verifyWalletMessageSignature({walletAddress: address, message: composeWalletSignInMessage(address, input), signature})) return null;
    const credential = `tw1_${randomBytes(32).toString('base64url')}`;
    const expiresAt = await this.#options.store.open({
      credentialHash: hashWalletSessionCredential(credential), appId: this.#options.appId, address, nonce});
    return expiresAt === null ? null : Object.freeze({credential, expiresAt});
  }

  async close(credential: string): Promise<boolean> {
    return isWalletSessionCredential(credential) && await this.#options.store.close(hashWalletSessionCredential(credential));
  }

  /** The account identity behind a session, with its one wallet. */
  async verify(credential: string): Promise<PracticeIdentity | null> {
    if (!isWalletSessionCredential(credential)) return null;
    const session = await this.#options.store.find(hashWalletSessionCredential(credential));
    if (session === null || session.appId !== this.#options.appId) return null;
    const identity = parsePracticeIdentity({provider: 'wallet', appId: session.appId, subject: `solana:${session.address}`});
    rememberVerifiedLinks(identity, Object.freeze({
      provider: 'wallet' as const, subject: identity.subject, twitter: Object.freeze({status: 'missing' as const}),
      embeddedSolanaWallet: Object.freeze({status: 'candidate' as const, address: session.address,
        verifiedAtUnixSeconds: Math.floor(session.createdAt.getTime() / 1000)}),
    }), Math.floor(this.#now() / 1000));
    return identity;
  }
}

/** Reads a request's credential with whichever verifier its shape belongs to. */
export function eitherIdentityVerifier(provider: PracticeIdentityVerifier, wallet?: PracticeIdentityVerifier): PracticeIdentityVerifier {
  return Object.freeze({
    verify: async (token: string) => isWalletSessionCredential(token) ? await wallet?.verify(token) ?? null : provider.verify(token),
  });
}

export interface WalletSignInAdapters { readonly service: WalletSignIn; readonly source: GuestCreationSource }

export function registerWalletSignInRoutes(app: FastifyInstance, adapters?: WalletSignInAdapters): void {
  // Per network address and for everyone together, taken before any other work.
  const budgets = {challenge: new RequestBudget({perKey: 20, global: 1_200}), session: new RequestBudget({perKey: 10, global: 600})};
  const problem = (request: FastifyRequest, reply: FastifyReply, status: number, code: string, message: string) =>
    reply.code(status).send({error: {code, message, requestId: request.id}});
  const unavailable = (request: FastifyRequest, reply: FastifyReply) =>
    problem(request, reply, 503, 'WALLET_SIGN_IN_UNAVAILABLE', 'Wallet sign-in is unavailable. Try again.');
  const admit = async (request: FastifyRequest, reply: FastifyReply, budget: RequestBudget) => {
    if (!adapters) return unavailable(request, reply);
    try {
      if (budget.take(adapters.source.hash(request))) return undefined;
    } catch (error) {
      if (error instanceof GuestSourceError) return unavailable(request, reply);
      throw error;
    }
    reply.header('retry-after', '60');
    return problem(request, reply, 429, 'WALLET_SIGN_IN_BUSY', 'Too many attempts. Try again in a minute.');
  };
  const failed = (request: FastifyRequest, reply: FastifyReply) => {
    request.log.error({errorCode: 'WALLET_SIGN_IN_FAILED'}, 'wallet sign-in failed');
    return unavailable(request, reply);
  };
  const noQuery = {type: 'object', additionalProperties: false, properties: {}} as const;
  const text = (pattern: RegExp, maxLength: number) => ({type: 'string', maxLength, pattern: pattern.source}) as const;

  app.post(WALLET_SIGN_IN_CHALLENGE_ROUTE, {
    bodyLimit: 64, schema: {querystring: noQuery, body: noQuery},
    onRequest: (request, reply) => admit(request, reply, budgets.challenge),
  }, async () => ({schemaVersion: 1, domain: DOMAIN, uri: URI, statement: STATEMENT, version: '1', chainId: CHAIN_ID,
    ...adapters!.service.challenge()}));

  app.post<{Body: WalletSignInChallenge & {address: string; signature: string}}>(WALLET_SIGN_IN_SESSION_ROUTE, {
    bodyLimit: 1024,
    schema: {querystring: noQuery, body: {type: 'object', additionalProperties: false,
      required: ['nonce', 'issuedAt', 'expirationTime', 'proof', 'address', 'signature'],
      properties: {nonce: text(NONCE, 32), issuedAt: text(TIME, 24), expirationTime: text(TIME, 24), proof: text(PROOF, 43),
        address: text(ADDRESS, 44), signature: text(/^[1-9A-HJ-NP-Za-km-z]{64,88}$/, 88)}}},
    onRequest: (request, reply) => admit(request, reply, budgets.session),
  }, async (request, reply) => {
    try {
      const session = await adapters!.service.open(request.body);
      if (!session) return problem(request, reply, 401, 'WALLET_SIGN_IN_REFUSED', 'That sign-in did not check out. Start again.');
      return {schemaVersion: 1, credential: session.credential, address: request.body.address, expiresAt: session.expiresAt.toISOString()};
    } catch { return failed(request, reply); }
  });

  app.post(WALLET_SIGN_IN_CLOSE_ROUTE, {
    bodyLimit: 64, schema: {querystring: noQuery, body: noQuery},
    onRequest: (request, reply) => admit(request, reply, budgets.session),
  }, async (request, reply) => {
    const credential = requestPracticeBearerToken(request);
    if (!isWalletSessionCredential(credential)) return problem(request, reply, 401, 'PRACTICE_UNAUTHENTICATED', 'A verified account is required.');
    try {
      // The same answer whether or not it was still open: it is closed now.
      await adapters!.service.close(credential);
      return {schemaVersion: 1};
    } catch { return failed(request, reply); }
  });
}
