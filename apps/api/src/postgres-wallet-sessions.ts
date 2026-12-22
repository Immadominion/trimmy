import type { Pool } from 'pg';
import type { WalletSession, WalletSessionStore } from './wallet-sign-in.js';

const instant = (value: unknown): Date => {
  if (!(value instanceof Date) || !Number.isFinite(value.getTime())) throw new Error('Wallet session storage returned invalid data.');
  return value;
};

/** Wallet sign-in sessions, reached only through fixed database functions. */
export class PostgresWalletSessions implements WalletSessionStore {
  constructor(private readonly pool: Pick<Pool, 'query'>) {}

  async open(input: {credentialHash: string; appId: string; address: string; nonce: string}): Promise<Date | null> {
    const {rows} = await this.pool.query<{ends_at: unknown}>(
      'SELECT trimmy.wallet_session_open($1::text, $2::text, $3::text, $4::text) AS ends_at',
      [input.credentialHash, input.appId, input.address, input.nonce]);
    return rows[0]?.ends_at === null ? null : instant(rows[0]?.ends_at);
  }

  async find(credentialHash: string): Promise<WalletSession | null> {
    const {rows} = await this.pool.query<{app_id: string; wallet_address: string; created_at: unknown}>(
      'SELECT app_id, wallet_address, created_at FROM trimmy.wallet_session_find($1::text)', [credentialHash]);
    const row = rows[0];
    return row === undefined ? null : Object.freeze({appId: row.app_id, address: row.wallet_address, createdAt: instant(row.created_at)});
  }

  async close(credentialHash: string): Promise<boolean> {
    const {rows} = await this.pool.query<{closed: boolean}>('SELECT trimmy.wallet_session_close($1::text) AS closed', [credentialHash]);
    return rows[0]?.closed === true;
  }
}
