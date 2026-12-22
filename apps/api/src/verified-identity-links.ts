import type { PracticeIdentity } from './practice-identity.js';
import type { PrivyLinkedIdentityResolution } from './privy-linked-identities.js';

/**
 * What a verified identity token says about its user's linked accounts, kept beside
 * the identity it verified. Only the token verifier adds an entry; copying an
 * identity by hand yields one without links, which then needs the provider lookup.
 */
const verified = new WeakMap<object, PrivyLinkedIdentityResolution>();

export function rememberVerifiedLinks(identity: PracticeIdentity, links: PrivyLinkedIdentityResolution): void {
  if (links.subject === identity.subject) verified.set(identity, links);
}

export function verifiedLinksOf(identity: unknown): PrivyLinkedIdentityResolution | undefined {
  return identity !== null && typeof identity === 'object' ? verified.get(identity) : undefined;
}

/** Hands the links on when a verified identity is validated into a fresh object. */
export function carryVerifiedLinks(from: unknown, to: PracticeIdentity): PracticeIdentity {
  const links = verifiedLinksOf(from);
  if (links !== undefined) rememberVerifiedLinks(to, links);
  return to;
}
