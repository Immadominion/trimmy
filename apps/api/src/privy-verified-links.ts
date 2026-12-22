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

/**
 * Ordinary reads use the request's own verified identity token when it has one. A
 * read that must be fresh, before money moves or a linked account is relied on as
 * authority, still asks the provider: a token can be hours old. Where no lookup is
 * configured, only a token issued in the last two minutes counts as fresh.
 */
export function tokenFirstLinkedIdentities(lookup?: LinkedIdentitySource, now: () => number = Date.now): LinkedIdentitySource {
  const stated = (identity: PracticeIdentity): PrivyLinkedIdentityResolution | undefined => {
    const links = verifiedLinksOf(identity);
    return links !== undefined && links.subject === identity.subject ? links : undefined;
  };
  const unavailable = (): never => { throw new PrivyLinkedIdentityError('PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED'); };
  return Object.freeze({
    resolve: async (identity: PracticeIdentity) => stated(identity) ?? (lookup === undefined ? unavailable() : lookup.resolve(identity)),
    resolveFresh: async (identity: PracticeIdentity) => {
      if (lookup !== undefined) return lookup.resolveFresh(identity);
      const links = stated(identity), issuedAt = verifiedLinksIssuedAt(identity);
      const age = issuedAt === undefined ? Infinity : Math.floor(now() / 1000) - issuedAt;
      return links !== undefined && age >= 0 && age <= FRESH_TOKEN_SECONDS ? links : unavailable();
    },
  });
}
