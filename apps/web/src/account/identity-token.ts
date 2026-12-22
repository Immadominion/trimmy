/**
 * Which Privy token may leave this device for Trimmy's API.
 *
 * A Privy access token can be exchanged for a key that signs from its user's wallet,
 * so it goes to Privy and nowhere else. The API is sent the identity token instead: it
 * says who the user is and which accounts are linked, and it cannot sign anything.
 */
/** Refreshed after this long, so what it says about linked accounts stays recent. */
const REFRESH_AFTER_SECONDS = 480;
const EXPIRY_MARGIN_SECONDS = 60;
/** A device clock that is wrong must not turn every request into a Privy request. */
const REFRESH_INTERVAL_MS = 30_000;

interface IdentityClaims {readonly subject: string; readonly issuedAt: number; readonly expiresAt: number}

/** The claims this device needs, read without trusting them: the API verifies the signature. */
export function identityTokenClaims(token: unknown): IdentityClaims | null {
  if (typeof token !== 'string' || token.length > 8185 ||
      /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.exec(token)?.[0] !== token) return null;
  try {
    const claims: unknown = JSON.parse(atob(token.split('.')[1]!.replaceAll('-', '+').replaceAll('_', '/')));
    if (typeof claims !== 'object' || claims === null || Array.isArray(claims)) return null;
    const {sub, iat, exp, linked_accounts: linked} = claims as Record<string, unknown>;
    // Only an identity token states linked accounts. An access token never passes here.
    return typeof linked === 'string' && typeof sub === 'string' && typeof iat === 'number' && Number.isSafeInteger(iat) &&
      typeof exp === 'number' && Number.isSafeInteger(exp) && exp > iat ? {subject: sub, issuedAt: iat, expiresAt: exp} : null;
  } catch {return null;}
}

/** Hands out the user's current identity token, asking Privy for a new one only when it is due. */
export class IdentityTokenSource {
  #latest: string | null = null;
  #refreshing: Promise<string | null> | null = null;
  #refreshedAt = Number.NEGATIVE_INFINITY;
  constructor(private readonly refresh: () => Promise<unknown>, private readonly now: () => number = Date.now) {}

  /** `held` is the token the SDK holds now; it may be older than one just fetched here. */
  async read(subject: string, held: unknown): Promise<string | null> {
    const current = this.#newest(subject, held);
    const claims = identityTokenClaims(current), seconds = Math.floor(this.now() / 1000);
    const usable = claims !== null && seconds < claims.expiresAt;
    if (claims !== null && seconds < claims.expiresAt - EXPIRY_MARGIN_SECONDS && seconds - claims.issuedAt < REFRESH_AFTER_SECONDS) return current;
    if (usable && this.#refreshing === null && this.now() - this.#refreshedAt < REFRESH_INTERVAL_MS) return current;
    const fresh = await this.#refreshOnce();
    if (identityTokenClaims(fresh)?.subject === subject) return fresh;
    // Privy could not be reached: a token that has not expired still says who this is.
    return usable ? current : null;
  }

  #newest(subject: string, held: unknown): string | null {
    const mine = [held, this.#latest].flatMap(token => {
      const claims = identityTokenClaims(token);
      return claims?.subject === subject ? [{token: token as string, issuedAt: claims.issuedAt}] : [];
    });
    return mine.sort((a, b) => b.issuedAt - a.issuedAt)[0]?.token ?? null;
  }
  #refreshOnce(): Promise<string | null> {
    if (this.#refreshing !== null) return this.#refreshing;
    const run = Promise.resolve().then(this.refresh).then(token => {
      if (identityTokenClaims(token) !== null) this.#latest = token as string;
      return typeof token === 'string' ? token : null;
    }, () => null).finally(() => {this.#refreshedAt = this.now(); this.#refreshing = null;});
    this.#refreshing = run;
    return run;
  }
}
