import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {checkTradeTransaction} from '../src/product/money/trade-transaction-policy.js';
import type {TradeIntent} from '../src/product/money/trade-transaction-policy.js';

// The same cases the phone runs (tool/testing/client-trade-fixtures.mjs): both clients
// must sign exactly the same orders and refuse exactly the same transactions.
const fixtures: {name: string; accepted: boolean; nowSeconds: number; intent: Omit<TradeIntent, 'transaction'>; transaction: string}[] =
  JSON.parse(await readFile(new URL('../../../tool/testing/fixtures/client-trade-policy.json', import.meta.url), 'utf8'));
for (const fixture of fixtures) test(`offline trade policy: ${fixture.name}`, async () => {
  const check = checkTradeTransaction({...fixture.intent, transaction: fixture.transaction}, () => fixture.nowSeconds * 1000);
  if (fixture.accepted) await check;
  else await assert.rejects(check);
});
test('offline trade policy has both kinds of case', () => {
  assert.ok(fixtures.filter(fixture => fixture.accepted).length >= 10);
  assert.ok(fixtures.filter(fixture => !fixture.accepted).length >= 60);
});
