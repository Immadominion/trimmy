export interface RequestBudgetLimits {
  readonly perKey: number;
  readonly global: number;
  readonly maxKeys?: number;
  readonly windowMs?: number;
  readonly now?: () => number;
}

/** How often one account, and everyone together, may make a request in a window.
 * Taken before any provider work, so a refused request costs nothing upstream. */
export class RequestBudget {
  readonly #limits: Required<RequestBudgetLimits>;
  readonly #keys = new Map<string, {startedAt: number; count: number}>();
  #global = {startedAt: 0, count: 0};

  constructor(limits: RequestBudgetLimits) {
    this.#limits = {maxKeys: 2_048, windowMs: 60_000, now: Date.now, ...limits};
  }

  /** Counts the request and returns true, or returns false once a limit is reached. */
  take(key: string): boolean {
    const {perKey, global, maxKeys, windowMs} = this.#limits, now = this.#limits.now();
    for (const [other, value] of this.#keys) if (now - value.startedAt >= windowMs) this.#keys.delete(other);
    if (now - this.#global.startedAt >= windowMs) this.#global = {startedAt: now, count: 0};
    const used = this.#keys.get(key);
    if (!used && this.#keys.size >= maxKeys || (used?.count ?? 0) >= perKey || this.#global.count >= global) return false;
    if (used) used.count++; else this.#keys.set(key, {startedAt: now, count: 1});
    this.#global.count++;
    return true;
  }
}
