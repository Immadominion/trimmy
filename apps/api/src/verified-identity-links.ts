import type { PracticeIdentity } from './practice-identity.js';
import type { PrivyLinkedIdentityResolution } from './privy-linked-identities.js';

/**
 * What a verified identity token says about its user's linked accounts, and when the
 * token was issued, kept beside the identity it verified. Only the token verifier adds
 * an entry; copying an identity by hand yields one without links.
 */
interface VerifiedLinks { readonly links: PrivyLinkedIdentityResolution; readonly issuedAtSeconds: number }
const verified = new WeakMap<object, VerifiedLinks>();

export function rememberVerifiedLinks(identity: PracticeIdentity, links: PrivyLinkedIdentityResolution, issuedAtSeconds: number): void {
  if (links.subject === identity.subject && Number.isSafeInteger(issuedAtSeconds) && issuedAtSeconds > 0) {
    verified.set(identity, Object.freeze({links, issuedAtSeconds}));
  }
}

export function verifiedLinksOf(identity: unknown): PrivyLinkedIdentityResolution | undefined {
  return identity !== null && typeof identity === 'object' ? verified.get(identity)?.links : undefined;
}

/** When the token that stated these links was issued, in Unix seconds. */
export function verifiedLinksIssuedAt(identity: unknown): number | undefined {
  return identity !== null && typeof identity === 'object' ? verified.get(identity)?.issuedAtSeconds : undefined;
}

/** Hands the links on when a verified identity is validated into a fresh object. */
export function carryVerifiedLinks(from: unknown, to: PracticeIdentity): PracticeIdentity {
  const entry = from !== null && typeof from === 'object' ? verified.get(from) : undefined;
  if (entry !== undefined) rememberVerifiedLinks(to, entry.links, entry.issuedAtSeconds);
  return to;
}
