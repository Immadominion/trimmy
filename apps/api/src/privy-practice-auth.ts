import { createPublicKey } from 'node:crypto';
import { createRequire } from 'node:module';
import { PracticeIdentityError, isPracticeAccessToken, isPracticeAppId, parsePracticeIdentity } from './practice-identity.js';
import type { PracticeIdentity, PracticeIdentityVerifier } from './practice-identity.js';
import { parsePrivyLinkedIdentities } from './privy-linked-identities.js';
import { rememberVerifiedLinks } from './verified-identity-links.js';

export interface PrivyPracticeIdentityOptions {
  readonly appId: string;
  /** Dashboard ES256 SPKI public key, not an application secret/private key. */
  readonly verificationKey: string;
  /** False once every client sends identity tokens: an access token can sign from
   * its user's wallets, so this server should not be sent one at all. */
  readonly acceptAccessTokens?: boolean;
}

interface SdkVerificationInput {
  readonly access_token: string;
  readonly app_id: string;
  readonly verification_key: string;
}
type SdkVerifier = (input: SdkVerificationInput) => Promise<unknown>;
interface SdkIdentityInput {
  readonly identity_token: string;
  readonly app_id: string;
  readonly verification_key: string;
}
type SdkIdentityVerifier = (input: SdkIdentityInput) => Promise<unknown>;

/** The same pinned checks as an access token (ES256, typ, issuer, audience, signature
 * and expiry), then the token's linked accounts parsed into a user. An access token
 * has no linked accounts and fails here. */
function loadSdkIdentityVerifier(): SdkIdentityVerifier {
  const sdk: unknown = createRequire(import.meta.url)('@privy-io/node');
  if (sdk === null || (typeof sdk !== 'object' && typeof sdk !== 'function')) throw new Error('Missing verification SDK.');
  const method: unknown = (sdk as Record<string, unknown>)['verifyIdentityToken'];
  if (typeof method !== 'function') throw new Error('Missing identity-token verifier.');
  return async input => Reflect.apply(method, sdk, [input]) as unknown;
}

/** Claims of a token whose signature has already been verified. */
function verifiedClaims(token: string): Record<string, unknown> | null {
  try {
    const claims: unknown = JSON.parse(Buffer.from(token.split('.')[1] ?? '', 'base64url').toString('utf8'));
    return claims !== null && typeof claims === 'object' && !Array.isArray(claims) ? claims as Record<string, unknown> : null;
  } catch { return null; }
}

function loadSdkVerifier(): SdkVerifier {
  // 0.34.0's published declarations refer to missing NullableHeaders and
  // HPKESender definitions and leak optional wallet-only viem types. Load its
  // supported CommonJS export at this one checked runtime boundary instead of
  // disabling project-wide declaration checks or adding unused wallet packages.
  const sdk: unknown = createRequire(import.meta.url)('@privy-io/node');
  if (sdk === null || (typeof sdk !== 'object' && typeof sdk !== 'function')) throw new Error('Missing verification SDK.');
  const method: unknown = (sdk as Record<string, unknown>)['verifyAccessToken'];
  if (typeof method !== 'function') throw new Error('Missing access-token verifier.');
  return async input => Reflect.apply(method, sdk, [input]) as unknown;
}

/**
 * Verification-only use of @privy-io/node 0.34.0. The exported SDK helper pins
 * ES256, JWT typ, issuer privy.io and this app's audience, verifies the signature
 * and expiry, and requires the access-token session claim. No user/wallet API or
 * remote key fetch is invoked with this explicitly configured public key.
 * https://github.com/privy-io/node-sdk/blob/main/src/lib/auth.ts
 * https://docs.privy.io/authentication/user-authentication/tokens
 * Static verification keys must be updated when the app's key rotates.
 * Token verification alone does not perform an online session-revocation check.
 */
export class PrivyPracticeIdentityVerifier implements PracticeIdentityVerifier {
  private readonly configuration: PrivyPracticeIdentityOptions | null;
  private readonly verifyWithSdk: SdkVerifier | null;
  private readonly verifyIdentityWithSdk: SdkIdentityVerifier | null;

  constructor(options?: PrivyPracticeIdentityOptions) {
    if (options === undefined) {
      this.configuration = null;
      this.verifyWithSdk = null;
      this.verifyIdentityWithSdk = null;
      return;
    }
    try {
      const appId = options.appId;
      const verificationKey = options.verificationKey;
      if (!isPracticeAppId(appId) ||
          typeof verificationKey !== 'string' || verificationKey.length > 16_384 ||
          !/^-----BEGIN PUBLIC KEY-----\r?\n[A-Za-z0-9+/=\r\n]+-----END PUBLIC KEY-----\r?\n?$/.test(verificationKey)) {
        throw new Error('Invalid verification configuration.');
      }
      const key = createPublicKey(verificationKey);
      if (key.asymmetricKeyType !== 'ec' || key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') {
        throw new Error('Expected a P-256 public key.');
      }
      if (options.acceptAccessTokens !== undefined && typeof options.acceptAccessTokens !== 'boolean') {
        throw new Error('Invalid verification configuration.');
      }
      this.configuration = Object.freeze({appId, verificationKey, acceptAccessTokens: options.acceptAccessTokens !== false});
      this.verifyWithSdk = loadSdkVerifier();
      this.verifyIdentityWithSdk = loadSdkIdentityVerifier();
    } catch {
      throw new PracticeIdentityError('PRACTICE_IDENTITY_CONFIGURATION_INVALID', 'Practice identity verification is not configured correctly.');
    }
  }

  /**
   * An identity token: who the user is and which accounts are linked, nothing that
   * can sign. Null when the token is not a valid identity token for this app.
   */
  private async verifyIdentityToken(token: string): Promise<PracticeIdentity | null> {
    if (this.configuration === null || this.verifyIdentityWithSdk === null) return null;
    try {
      const user = await this.verifyIdentityWithSdk({
        identity_token: token,
        app_id: this.configuration.appId,
        verification_key: this.configuration.verificationKey,
      });
      if (user === null || typeof user !== 'object' || Array.isArray(user)) return null;
      // The signature is verified; check the mandatory claims independently too.
      const claims = verifiedClaims(token);
      const now = Math.floor(Date.now() / 1000);
      const issuedAt = claims?.['iat'], expiration = claims?.['exp'], subject = claims?.['sub'];
      if (claims === null || claims['aud'] !== this.configuration.appId || claims['iss'] !== 'privy.io' ||
          typeof claims['linked_accounts'] !== 'string' ||
          typeof issuedAt !== 'number' || !Number.isSafeInteger(issuedAt) || issuedAt <= 0 || issuedAt > now ||
          typeof expiration !== 'number' || !Number.isSafeInteger(expiration) || expiration <= now || expiration <= issuedAt ||
          typeof subject !== 'string' || (user as Record<string, unknown>)['id'] !== subject ||
          (user as Record<string, unknown>)['is_guest'] === true) return null;
      const identity = parsePracticeIdentity({provider: 'privy', appId: this.configuration.appId, subject});
      rememberVerifiedLinks(identity, parsePrivyLinkedIdentities(user, subject), issuedAt);
      return identity;
    } catch {
      // Not an identity token, or not a valid one. Nothing about it is returned or logged.
      return null;
    }
  }

  async verify(token: string): Promise<PracticeIdentity | null> {
    if (this.configuration === null || this.verifyWithSdk === null || !isPracticeAccessToken(token)) return null;
    const identified = await this.verifyIdentityToken(token);
    if (identified !== null) return identified;
    if (this.configuration.acceptAccessTokens === false) return null;
    try {
      const verified = await this.verifyWithSdk({
        access_token: token,
        app_id: this.configuration.appId,
        verification_key: this.configuration.verificationKey,
      });
      if (verified === null || typeof verified !== 'object' || Array.isArray(verified)) return null;
      const claims = verified as Record<string, unknown>;
      const now = Math.floor(Date.now() / 1000);
      // Check mandatory claims independently of optional JWT-library behavior.
      // The identity comes only from the SDK's verified result, never decoding
      // an unverified payload or trusting wallet/linked-account metadata.
      const issuedAt = claims['issued_at'];
      const expiration = claims['expiration'];
      const sessionId = claims['session_id'];
      if (claims['app_id'] !== this.configuration.appId || claims['issuer'] !== 'privy.io' ||
          typeof issuedAt !== 'number' || !Number.isSafeInteger(issuedAt) || issuedAt <= 0 || issuedAt > now ||
          typeof expiration !== 'number' || !Number.isSafeInteger(expiration) || expiration <= now || expiration <= issuedAt ||
          typeof sessionId !== 'string' || /^[A-Za-z0-9:_-]{1,256}$/.exec(sessionId)?.[0] !== sessionId) return null;
      return parsePracticeIdentity({provider: 'privy', appId: claims['app_id'], subject: claims['user_id']});
    } catch {
      // Invalid signatures, claims and SDK exceptions all fail closed. Do not
      // return/log raw exceptions, decoded claims, token text or key material.
      return null;
    }
  }
}
