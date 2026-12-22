import type { PracticeIdentity } from './practice-identity.js';
import { PrivyLinkedIdentityError } from './privy-linked-identities.js';
import type { PrivyLinkedIdentityResolution } from './privy-linked-identities.js';
import { verifiedLinksIssuedAt, verifiedLinksOf } from './verified-identity-links.js';

/**
 * What a verified identity token says about its user's linked accounts.
 *
 * A Privy access token can be exchanged for a key that signs from the user's
 * wallets, so a server that receives access tokens can move its users' money.
 * An identity token cannot be exchanged: it only states who the user is and which
 * accounts are linked, so a request that carries one gives this server nothing that
 * can sign.
 */
export { carryVerifiedLinks, rememberVerifiedLinks, verifiedLinksIssuedAt, verifiedLinksOf } from './verified-identity-links.js';

export interface LinkedIdentitySource {
  resolve(identity: PracticeIdentity): Promise<PrivyLinkedIdentityResolution>;
  resolveFresh(identity: PracticeIdentity): Promise<PrivyLinkedIdentityResolution>;
}

/** A token this recent may stand in for a live lookup where none is configured. */
const FRESH_TOKEN_SECONDS = 120;
/** Ordinary reads take a token's word for this long. Linked accounts can change, and
 * some of them decide what a person may see, so an older token is checked again. */
const ORDINARY_TOKEN_SECONDS = 600;

/**
 * Ordinary reads use the request's own verified identity token while it is recent,
 * and the provider lookup after that. A read that must be fresh, before money moves
 * or a linked account is relied on as authority, always asks the provider. Where no
 * lookup is configured the token is the only source: set its lifetime in Privy to ten
 * minutes, and only one issued in the last two minutes counts as fresh.
 */
export function tokenFirstLinkedIdentities(lookup?: LinkedIdentitySource, now: () => number = Date.now): LinkedIdentitySource {
  const stated = (identity: PracticeIdentity, maxAgeSeconds: number): PrivyLinkedIdentityResolution | undefined => {
    const links = verifiedLinksOf(identity), issuedAt = verifiedLinksIssuedAt(identity);
    if (links === undefined || issuedAt === undefined || links.subject !== identity.subject) return undefined;
    const age = Math.floor(now() / 1000) - issuedAt;
    return age >= 0 && age <= maxAgeSeconds ? links : undefined;
  };
  const unavailable = (): never => { throw new PrivyLinkedIdentityError('PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED'); };
  // A wallet account has one wallet, the one that signed in, and it cannot change.
  // The provider knows nothing about it and is never asked.
  const ownWallet = (identity: PracticeIdentity): PrivyLinkedIdentityResolution => {
    const links = verifiedLinksOf(identity);
    return links?.provider === 'wallet' && links.subject === identity.subject ? links : unavailable();
  };
  return Object.freeze({
    resolve: async (identity: PracticeIdentity) => identity.provider === 'wallet' ? ownWallet(identity) : stated(identity, ORDINARY_TOKEN_SECONDS) ??
      (lookup === undefined ? unavailable() : lookup.resolve(identity)),
    resolveFresh: async (identity: PracticeIdentity) => identity.provider === 'wallet' ? ownWallet(identity) : lookup !== undefined ? lookup.resolveFresh(identity)
      : stated(identity, FRESH_TOKEN_SECONDS) ?? unavailable(),
  });
}
