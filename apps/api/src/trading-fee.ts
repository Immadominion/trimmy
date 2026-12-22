import { address, isOffCurveAddress } from '@solana/kit';

/** Trimmy's own fee on real orders, collected through Jupiter's referral
 * program. It replaces Jupiter's platform fee; Jupiter keeps 20% of it. */
export interface TradingFee {
  /** Jupiter referral account. Its USDC token account must already exist, or
   * Jupiter fills orders with its own fee and Trimmy earns nothing. */
  readonly referralAccount: string;
  readonly basisPoints: number;
}

/** Jupiter's minimum, and the most any live order may charge (see preview). */
const MIN_FEE_BPS = 50, MAX_FEE_BPS = 100;

/** Off unless TRIMMY_FEE_ACCOUNT is set. A malformed setting stops startup, so
 * a typing mistake can never send the fee to a stranger or charge a wrong rate. */
export function readTradingFee(env: NodeJS.ProcessEnv): TradingFee | undefined {
  const account = env['TRIMMY_FEE_ACCOUNT'], rate = env['TRIMMY_FEE_BPS'];
  if (!account) {
    if (rate) throw new Error('TRIMMY_FEE_BPS needs TRIMMY_FEE_ACCOUNT');
    return undefined;
  }
  let referralAccount: string;
  try { referralAccount = address(account); } catch { throw new Error('TRIMMY_FEE_ACCOUNT is not a Solana address'); }
  // A referral account is a program address. A personal wallet pasted here is a mistake.
  if (!isOffCurveAddress(address(referralAccount))) throw new Error('TRIMMY_FEE_ACCOUNT must be the Jupiter referral account, not a wallet');
  const basisPoints = Number(rate || String(MIN_FEE_BPS));
  if (!Number.isInteger(basisPoints) || basisPoints < MIN_FEE_BPS || basisPoints > MAX_FEE_BPS) {
    throw new Error(`TRIMMY_FEE_BPS must be a whole number from ${MIN_FEE_BPS} to ${MAX_FEE_BPS}`);
  }
  return Object.freeze({referralAccount, basisPoints});
}
