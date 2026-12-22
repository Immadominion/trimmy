import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readTradingFee } from '../src/trading-fee.js';

// A public referral account (a program address) and a public wallet-style key.
const account = 'CqdZXfVAdMNKAFhMrM7noussQuyZ44ujxiior8bFmRD9';
const wallet = 'FVen3X669xLzsi6N2V91DoiyzHzg1uAgqiT8jZ9nS96Z';

test('the trading fee is off until an account is configured, then defaults to 0.5%', () => {
  assert.equal(readTradingFee({}), undefined);
  assert.equal(readTradingFee({TRIMMY_FEE_ACCOUNT: ''}), undefined);
  assert.deepEqual(readTradingFee({TRIMMY_FEE_ACCOUNT: account}), {referralAccount: account, basisPoints: 50});
  assert.deepEqual(readTradingFee({TRIMMY_FEE_ACCOUNT: account, TRIMMY_FEE_BPS: '75'}), {referralAccount: account, basisPoints: 75});
});

test('a mistaken fee setting stops startup instead of charging a wrong rate or paying a stranger', () => {
  for (const rate of ['49', '101', '0', '-50', '50.5', 'half']) {
    assert.throws(() => readTradingFee({TRIMMY_FEE_ACCOUNT: account, TRIMMY_FEE_BPS: rate}), /TRIMMY_FEE_BPS/);
  }
  assert.throws(() => readTradingFee({TRIMMY_FEE_BPS: '50'}), /needs TRIMMY_FEE_ACCOUNT/);
  assert.throws(() => readTradingFee({TRIMMY_FEE_ACCOUNT: 'nope'}), /not a Solana address/);
  assert.throws(() => readTradingFee({TRIMMY_FEE_ACCOUNT: wallet}), /not a wallet/);
});
