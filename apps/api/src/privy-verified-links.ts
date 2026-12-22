import type { PracticeIdentity } from './practice-identity.js';
import { PrivyLinkedIdentityError } from './privy-linked-identities.js';
import type { PrivyLinkedIdentityResolution } from './privy-linked-identities.js';
import { verifiedLinksOf } from './verified-identity-links.js';

/**
 * What a verified identity token says about its user's linked accounts.
 *
 * A Privy access token can be exchanged for a key that signs from the user's
 * wallets, so a server that receives access tokens can move its users' money.
 * An identity token cannot be exchanged: it only states who the user is and which
 * accounts are linked. When a request carries one, the wallet is read from the
 * token itself, and this server needs neither a wallet-capable token nor a Privy
 * lookup with its secret.
 */
export { carryVerifiedLinks, rememberVerifiedLinks, verifiedLinksOf } from './verified-identity-links.js';

export interface LinkedIdentitySource {
  resolve(identity: PracticeIdentity): Promise<PrivyLinkedIdentityResolution>;
  resolveFresh(identity: PracticeIdentity): Promise<PrivyLinkedIdentityResolution>;
}

/** The request's own verified identity token first; the provider lookup only for a
 * request that came without one, and only when a lookup is configured. */
export function tokenFirstLinkedIdentities(lookup?: LinkedIdentitySource): LinkedIdentitySource {
  const read = (fresh: boolean) => async (identity: PracticeIdentity): Promise<PrivyLinkedIdentityResolution> => {
    const links = verifiedLinksOf(identity);
    if (links !== undefined && links.subject === identity.subject) return links;
    if (lookup === undefined) throw new PrivyLinkedIdentityError('PRIVY_LINKED_IDENTITIES_NOT_CONFIGURED');
    return fresh ? lookup.resolveFresh(identity) : lookup.resolve(identity);
  };
  return Object.freeze({resolve: read(false), resolveFresh: read(true)});
}
